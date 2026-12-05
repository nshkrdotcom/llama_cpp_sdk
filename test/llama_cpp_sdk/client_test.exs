defmodule LlamaCppSdk.ClientTest do
  use ExUnit.Case, async: true

  alias LlamaCppSdk.{BootSpec, Client, Error}
  alias SelfHostedInferenceCore.EndpointDescriptor

  describe "base_url/1, local?/1, and locality/1" do
    test "normalizes root URLs, strips trailing /v1, and preserves proxy prefixes" do
      assert LlamaCppSdk.base_url(LlamaCppSdk.client("http://127.0.0.1:8080")) ==
               "http://127.0.0.1:8080"

      assert LlamaCppSdk.base_url(LlamaCppSdk.client("http://127.0.0.1:8080/v1")) ==
               "http://127.0.0.1:8080"

      assert LlamaCppSdk.base_url(LlamaCppSdk.client("http://127.0.0.1:8080/llama/v1/")) ==
               "http://127.0.0.1:8080/llama"

      spec = BootSpec.new!(model: "/models/demo.gguf", port: 8090, api_prefix: "/proxy")
      assert LlamaCppSdk.base_url(spec) == "http://127.0.0.1:8090/proxy"
      assert LlamaCppSdk.base_url(Client.new(spec)) == "http://127.0.0.1:8090/proxy"

      endpoint =
        EndpointDescriptor.new!(
          runtime_kind: :service,
          management_mode: :jido_managed,
          target_class: :self_hosted_endpoint,
          protocol: :openai_chat_completions,
          base_url: "http://127.0.0.1:8080/v1",
          headers: %{"authorization" => "Bearer tok"},
          provider_identity: :llama_cpp_sdk,
          model_identity: "demo",
          source_runtime: :llama_cpp_sdk
        )

      client = Client.new(endpoint)
      assert Client.base_url(client) == "http://127.0.0.1:8080"
      assert client.headers["authorization"] == "Bearer tok"
      assert LlamaCppSdk.local?(endpoint)
    end

    test "classifies loopback addresses as local and non-loopback or invalid URLs as remote" do
      for url <- [
            "http://127.0.0.1:8080",
            "http://127.0.0.2:8080/v1",
            "http://localhost:8080",
            "http://LOCALHOST.:8080",
            "http://[::1]:8080"
          ] do
        client = LlamaCppSdk.client(url)
        assert LlamaCppSdk.local?(client)
        assert LlamaCppSdk.locality(client) == :local
        assert LlamaCppSdk.local?(url)
        assert LlamaCppSdk.local?(URI.parse(url))
      end

      for url <- [
            "http://192.168.1.10:8080",
            "https://llama.example.com/v1",
            "http://0.0.0.0:8080",
            "http://[::]:8080",
            "http://localhost.example.com:8080"
          ] do
        client = LlamaCppSdk.client(url)
        refute LlamaCppSdk.local?(client)
        assert LlamaCppSdk.locality(client) == :remote
        refute LlamaCppSdk.local?(url)
      end

      refute LlamaCppSdk.local?("ftp://127.0.0.1:8080")
      refute LlamaCppSdk.local?("not-a-url")
      assert LlamaCppSdk.locality("not-a-url") == :remote
      assert LlamaCppSdk.base_url("ftp://127.0.0.1:8080") == nil
    end
  end

  describe "health, props, slots, and models" do
    test "calls /health, /props, /slots, /v1/models, and router model load/unload" do
      plug = fn conn ->
        case {conn.method, conn.request_path} do
          {"GET", "/llama/health"} ->
            json_resp(conn, 200, %{"status" => "ok"})

          {"GET", "/llama/props"} ->
            json_resp(conn, 200, %{
              "total_slots" => 2,
              "model_path" => "/models/qwen.gguf",
              "build_info" => "b13023-abcdef"
            })

          {"POST", "/llama/props"} ->
            json_resp(conn, 200, %{"status" => "updated"})

          {"GET", "/llama/slots"} ->
            json_resp(conn, 200, [%{"id" => 0, "is_processing" => false}])

          {"GET", "/llama/v1/models"} ->
            json_resp(conn, 200, %{"object" => "list", "data" => [%{"id" => "qwen"}]})

          {"POST", "/llama/models/load"} ->
            json_resp(conn, 200, %{"success" => true})

          {"POST", "/llama/models/unload"} ->
            json_resp(conn, 200, %{"success" => true})
        end
      end

      client =
        Client.new(
          base_url: "http://127.0.0.1:8080/llama/v1",
          api_key: "secret-key",
          plug: plug
        )

      assert {:ok, %{"status" => "ok"}} = Client.health(client)
      assert Client.ready?(client)
      assert {:ok, %{"total_slots" => 2, "build_info" => "b13023-abcdef"}} = Client.props(client)
      assert {:ok, %{"status" => "updated"}} = Client.update_props(client, %{})
      assert {:ok, [%{"id" => 0}]} = Client.slots(client)
      assert {:ok, %{"data" => [%{"id" => "qwen"}]}} = Client.models(client)
      assert {:ok, %{"data" => [%{"id" => "qwen"}]}} = Client.list_models(client)
      assert {:ok, %{"success" => true}} = Client.load_model(client, %{model: "qwen"})
      assert {:ok, %{"success" => true}} = Client.unload_model(client, %{model: "qwen"})
    end

    test "returns structured HTTP 503 error and ready?=false while loading model" do
      plug = fn conn ->
        json_resp(conn, 503, %{
          "error" => %{"code" => 503, "message" => "Loading model", "type" => "unavailable_error"}
        })
      end

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: plug)

      assert {:error, %Error{type: :http, status: 503} = error} = Client.health(client)
      assert Exception.message(error) =~ "Loading model"
      refute Client.ready?(client)
    end
  end

  describe "OpenAI, Anthropic, and native inference routes" do
    test "sends structured JSON schema, tool calls, GBNF grammar, and auth header on chat/2" do
      parent = self()

      plug = fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        decoded = Jason.decode!(body)

        send(
          parent,
          {:req, conn.request_path, Plug.Conn.get_req_header(conn, "authorization"), decoded}
        )

        json_resp(conn, 200, %{
          "id" => "chatcmpl-1",
          "object" => "chat.completion",
          "choices" => [
            %{
              "index" => 0,
              "finish_reason" => "stop",
              "message" => %{"role" => "assistant", "content" => ~s({"answer":"yes"})}
            }
          ]
        })
      end

      client = Client.new(base_url: "http://127.0.0.1:8080", api_key: "tok-123", plug: plug)

      schema = %{
        "type" => "object",
        "properties" => %{"answer" => %{"type" => "string"}},
        "required" => ["answer"]
      }

      assert {:ok, %{"id" => "chatcmpl-1"}} =
               Client.chat(client,
                 model: "qwen",
                 messages: [%{role: "user", content: "Answer yes"}],
                 response_format: Client.json_schema_format("yes_no", schema),
                 grammar: ~s(root ::= "yes" | "no"),
                 reasoning_effort: "low"
               )

      assert_receive {:req, "/v1/chat/completions", ["Bearer tok-123"], sent}
      assert sent["model"] == "qwen"
      assert sent["grammar"] == ~s(root ::= "yes" | "no")
      assert sent["reasoning_effort"] == "low"
      assert sent["response_format"]["type"] == "json_schema"
      assert sent["response_format"]["json_schema"]["name"] == "yes_no"
      assert sent["response_format"]["json_schema"]["strict"] == true
    end

    test "streams SSE chunks from /v1/chat/completions when stream: true" do
      plug = fn conn ->
        sse =
          ~s(data: {"id":"c1","choices":[{"delta":{"content":"Hello"}}]}\n\n) <>
            ~s(data: {"id":"c1","choices":[{"delta":{"content":" llama"}}]}\n\n) <>
            "data: [DONE]\n\n"

        conn
        |> Plug.Conn.put_resp_content_type("text/event-stream")
        |> Plug.Conn.send_resp(200, sse)
      end

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: plug)

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      events = Enum.to_list(stream)
      assert length(events) == 2

      text =
        Enum.map_join(events, &get_in(&1, ["choices", Access.at(0), "delta", "content"]))

      assert text == "Hello llama"
    end

    test "returns {:error, %Error{type: :http}} when streaming endpoint fails with 4xx/5xx" do
      plug = fn conn ->
        json_resp(conn, 400, %{"error" => %{"message" => "invalid grammar"}})
      end

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: plug)

      assert {:error, %Error{type: :http, status: 400} = error} =
               Client.chat(client, %{model: "qwen", messages: [], stream: true})

      assert Exception.message(error) =~ "invalid grammar"
    end

    test "supports completions, embeddings, responses, messages, and native endpoints" do
      plug = fn conn ->
        case conn.request_path do
          "/v1/completions" ->
            json_resp(conn, 200, %{"choices" => [%{"text" => "ok"}]})

          "/v1/embeddings" ->
            json_resp(conn, 200, %{"data" => [%{"embedding" => [0.1, 0.2]}]})

          "/v1/responses" ->
            json_resp(conn, 200, %{"id" => "resp_1", "status" => "completed"})

          "/v1/messages" ->
            json_resp(conn, 200, %{"id" => "msg_1", "type" => "message"})

          "/v1/messages/count_tokens" ->
            json_resp(conn, 200, %{"input_tokens" => 12})

          "/completion" ->
            json_resp(conn, 200, %{"content" => "yes", "stop" => true})

          "/infill" ->
            json_resp(conn, 200, %{"content" => "def ok, do: :ok"})

          "/tokenize" ->
            json_resp(conn, 200, %{"tokens" => [1, 2, 3]})

          "/detokenize" ->
            json_resp(conn, 200, %{"content" => "hello"})

          "/apply-template" ->
            json_resp(conn, 200, %{"prompt" => "<|user|>hi"})

          "/reranking" ->
            json_resp(conn, 200, %{"results" => [%{"index" => 0, "relevance_score" => 0.9}]})
        end
      end

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: plug)

      assert {:ok, %{"choices" => [%{"text" => "ok"}]}} =
               Client.completions(client, %{model: "qwen", prompt: "hi"})

      assert {:ok, %{"data" => [%{"embedding" => [0.1, 0.2]}]}} =
               Client.embeddings(client, %{model: "embed", input: "hello"})

      assert {:ok, %{"id" => "resp_1"}} =
               Client.responses(client, %{model: "qwen", input: "hello"})

      assert {:ok, %{"id" => "msg_1"}} =
               Client.messages(client, %{model: "qwen", max_tokens: 16, messages: []})

      assert {:ok, %{"input_tokens" => 12}} =
               Client.count_tokens(client, %{model: "qwen", messages: []})

      assert {:ok, %{"content" => "yes"}} =
               Client.completion(client, %{
                 prompt: "Yes or no?",
                 grammar: ~s(root ::= "yes" | "no")
               })

      assert {:ok, %{"content" => "def ok, do: :ok"}} =
               Client.infill(client, %{input_prefix: "def ", input_suffix: "\nend"})

      assert {:ok, %{"tokens" => [1, 2, 3]}} = Client.tokenize(client, %{content: "hello"})
      assert {:ok, %{"content" => "hello"}} = Client.detokenize(client, %{tokens: [1, 2, 3]})
      assert {:ok, %{"prompt" => "<|user|>hi"}} = Client.apply_template(client, %{messages: []})

      assert {:ok, %{"results" => [%{"index" => 0}]}} =
               Client.rerank(client, %{query: "elixir", documents: ["elixir beam"]})
    end
  end

  defp json_resp(conn, status, payload) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(payload))
  end
end
