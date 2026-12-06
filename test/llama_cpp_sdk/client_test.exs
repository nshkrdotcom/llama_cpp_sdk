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

  describe "SSE stream ownership, cleanup, and route completion contracts" do
    test "supports opening in one process and enumerating in another without leaking to opener" do
      sse =
        ~s(data: {"id":"c1","choices":[{"delta":{"content":"cross"}}]}\n\n) <>
          ~s(data: {"id":"c1","choices":[{"delta":{"content":"-process"}}]}\n\n) <>
          "data: [DONE]\n\n"

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(sse))

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      events =
        Task.async(fn -> Enum.to_list(stream) end)
        |> Task.await(5_000)

      assert Enum.map_join(events, &get_in(&1, ["choices", Access.at(0), "delta", "content"])) ==
               "cross-process"

      assert {:messages, []} = Process.info(self(), :messages)
    end

    test "early halt shuts down worker and flushes consumer mailbox cleanly" do
      frames =
        Enum.map_join(1..20, fn idx ->
          ~s(data: {"id":"c1","choices":[{"delta":{"content":"chunk-#{idx}"}}]}\n\n)
        end) <> "data: [DONE]\n\n"

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(frames))

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      taken = Enum.take(stream, 2)
      assert length(taken) == 2

      assert {:messages, []} = Process.info(self(), :messages)

      # Second enumeration fails cleanly instead of hanging because worker shut down
      assert_raise Error, fn ->
        Enum.to_list(stream)
      end
    end

    test "expires unconsumed stream after stream_attach_timeout so worker is not stranded" do
      sse =
        ~s(data: {"id":"c1","choices":[{"delta":{"content":"hi"}}]}\n\n) <>
          "data: [DONE]\n\n"

      client =
        Client.new(
          base_url: "http://127.0.0.1:8080",
          stream_attach_timeout: 40,
          plug: sse_plug(sse)
        )

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      Process.sleep(100)

      error =
        assert_raise Error, fn ->
          Enum.to_list(stream)
        end

      assert error.type == :stream
      assert error.reason in [:attach_timeout, :stream_closed]
    end

    test "rejects concurrent second consumer when stream is already attached" do
      sse =
        ~s(data: {"id":"c1","choices":[{"delta":{"content":"one"}}]}\n\n) <>
          ~s(data: {"id":"c1","choices":[{"delta":{"content":"two"}}]}\n\n) <>
          "data: [DONE]\n\n"

      client = Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(sse))

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      parent = self()

      first =
        Task.async(fn ->
          Enum.map(stream, fn event ->
            send(parent, :first_attached)

            receive do
              :release_first -> event
            end
          end)
        end)

      assert_receive :first_attached, 2_000

      error =
        assert_raise Error, fn ->
          Enum.to_list(stream)
        end

      assert error.type == :stream
      assert error.reason == :already_attached

      send(first.pid, :release_first)
      send(first.pid, :release_first)
      assert length(Task.await(first, 2_000)) == 2
    end

    test "completes cleanly for every route family when its terminal marker is present" do
      completions_sse =
        ~s(data: {"choices":[{"text":"ok"}]}\n\n) <>
          "data: [DONE]\n\n"

      anthropic_sse =
        "event: content_block_delta\n" <>
          ~s(data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}\n\n) <>
          "event: message_stop\n" <>
          ~s(data: {"type":"message_stop"}\n\n)

      responses_completed_sse =
        "event: response.output_text.delta\n" <>
          ~s(data: {"type":"response.output_text.delta","delta":"hi"}\n\n) <>
          "event: response.completed\n" <>
          ~s(data: {"type":"response.completed","response":{"id":"resp_1","status":"completed"}}\n\n)

      responses_incomplete_sse =
        "event: response.incomplete\n" <>
          ~s(data: {"type":"response.incomplete","response":{"id":"resp_2","status":"incomplete"}}\n\n)

      native_sse =
        ~s(data: {"content":"hel","stop":false}\n\n) <>
          ~s(data: {"content":"lo","stop":true}\n\n)

      {:ok, stream} =
        Client.completions(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(completions_sse)),
          %{model: "qwen", prompt: "hi", stream: true}
        )

      assert [%{"choices" => [%{"text" => "ok"}]}] = Enum.to_list(stream)

      {:ok, stream} =
        Client.messages(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(anthropic_sse)),
          %{model: "qwen", max_tokens: 16, messages: [], stream: true}
        )

      events = Enum.to_list(stream)
      assert List.last(events)["type"] == "message_stop"

      {:ok, stream} =
        Client.responses(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(responses_completed_sse)),
          %{model: "qwen", input: "hi", stream: true}
        )

      events = Enum.to_list(stream)
      assert List.last(events)["type"] == "response.completed"

      {:ok, stream} =
        Client.responses(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(responses_incomplete_sse)),
          %{model: "qwen", input: "hi", stream: true}
        )

      assert [%{"type" => "response.incomplete"}] = Enum.to_list(stream)

      {:ok, stream} =
        Client.completion(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(native_sse)),
          %{prompt: "hi", stream: true}
        )

      assert [%{"stop" => false}, %{"stop" => true}] = Enum.to_list(stream)

      {:ok, stream} =
        Client.infill(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(native_sse)),
          %{input_prefix: "def ", input_suffix: "\nend", stream: true}
        )

      assert [%{"stop" => false}, %{"stop" => true}] = Enum.to_list(stream)
    end

    test "raises stream error on truncated EOF without terminal marker across all route families" do
      truncated_cases = [
        {:chat, %{model: "qwen", messages: [%{role: "user", content: "hi"}], stream: true},
         ~s(data: {"choices":[{"delta":{"content":"partial"}}]}\n\n)},
        {:completions, %{model: "qwen", prompt: "hi", stream: true},
         ~s(data: {"choices":[{"text":"partial"}]}\n\n)},
        {:messages, %{model: "qwen", max_tokens: 16, messages: [], stream: true},
         "event: content_block_delta\n" <>
           ~s(data: {"type":"content_block_delta","delta":{"text":"partial"}}\n\n)},
        {:responses, %{model: "qwen", input: "hi", stream: true},
         "event: response.output_text.delta\n" <>
           ~s(data: {"type":"response.output_text.delta","delta":"partial"}\n\n)},
        {:completion, %{prompt: "hi", stream: true},
         ~s(data: {"content":"partial","stop":false}\n\n)},
        {:infill, %{input_prefix: "a", input_suffix: "b", stream: true},
         ~s(data: {"content":"partial","stop":false}\n\n)},
        {:chat, %{model: "qwen", messages: [%{role: "user", content: "hi"}], stream: true}, ""}
      ]

      for {fun, params, sse} <- truncated_cases do
        client = Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(sse))
        assert {:ok, stream} = apply(Client, fun, [client, params])

        error =
          assert_raise Error, fn ->
            Enum.to_list(stream)
          end

        assert error.type == :stream
        assert error.reason == :incomplete_stream
      end
    end

    test "surfaces terminal provider failure events as stream errors" do
      oai_err_sse =
        ~s(data: {"choices":[{"delta":{"content":"hi"}}]}\n\n) <>
          ~s(data: {"error":{"code":500,"message":"slot crashed","type":"server_error"}}\n\n)

      anthropic_err_sse =
        "event: error\n" <>
          ~s(data: {"code":500,"message":"anthropic oom","type":"server_error"}\n\n)

      responses_err_sse =
        "event: response.failed\n" <>
          ~s(data: {"type":"response.failed","response":{"error":{"message":"resp failed"}}}\n\n)

      {:ok, stream} =
        Client.chat(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(oai_err_sse)),
          %{model: "qwen", messages: [], stream: true}
        )

      err = assert_raise Error, fn -> Enum.to_list(stream) end
      assert err.type == :stream
      assert Exception.message(err) =~ "slot crashed"

      {:ok, stream} =
        Client.messages(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(anthropic_err_sse)),
          %{model: "qwen", max_tokens: 16, messages: [], stream: true}
        )

      err = assert_raise Error, fn -> Enum.to_list(stream) end
      assert err.type == :stream
      assert Exception.message(err) =~ "anthropic oom"

      {:ok, stream} =
        Client.responses(
          Client.new(base_url: "http://127.0.0.1:8080", plug: sse_plug(responses_err_sse)),
          %{model: "qwen", input: "hi", stream: true}
        )

      err = assert_raise Error, fn -> Enum.to_list(stream) end
      assert err.type == :stream
      assert Exception.message(err) =~ "resp failed"
    end

    test "second consumer cannot terminate an active stream while server pauses between frames" do
      parent = self()

      {port, server_pid} =
        start_chunked_sse_server(fn sock ->
          send_chunk(sock, ~s(data: {"choices":[{"delta":{"content":"part-1"}}]}\n\n))
          send(parent, :chunk_1_sent)

          receive do
            :send_chunk_2 ->
              send_chunk(
                sock,
                ~s(data: {"choices":[{"delta":{"content":"part-2"}}]}\n\ndata: [DONE]\n\n)
              )

              send_chunk_eof(sock)
          after
            5_000 -> :ok
          end
        end)

      on_exit(fn -> Process.exit(server_pid, :kill) end)

      client = Client.new(base_url: "http://127.0.0.1:#{port}", receive_timeout: 2_000)

      assert {:ok, stream} =
               Client.chat(client, %{
                 model: "qwen",
                 messages: [%{role: "user", content: "hi"}],
                 stream: true
               })

      assert_receive :chunk_1_sent, 2_000

      consumer_a =
        Task.async(fn ->
          Enum.map(stream, fn event ->
            content = get_in(event, ["choices", Access.at(0), "delta", "content"])
            if content == "part-1", do: send(parent, :consumer_a_got_part_1)
            content
          end)
        end)

      assert_receive :consumer_a_got_part_1, 2_000

      # Worker is now blocked in HTTP read waiting for chunk 2.
      # A second consumer trying to attach must fail immediately without affecting consumer A.
      err = assert_raise Error, fn -> Enum.to_list(stream) end
      assert err.type == :stream
      assert err.reason == :already_attached

      send(server_pid, :send_chunk_2)
      assert ["part-1", "part-2"] = Task.await(consumer_a, 2_000)
    end

    test "terminal frame routes finish immediately even when server holds response body open" do
      cases = [
        {:messages, %{model: "qwen", max_tokens: 16, messages: [], stream: true},
         "event: content_block_delta\n" <>
           ~s(data: {"type":"content_block_delta","delta":{"text":"hi"}}\n\n) <>
           "event: message_stop\n" <>
           ~s(data: {"type":"message_stop"}\n\n), "message_stop"},
        {:responses, %{model: "qwen", input: "hi", stream: true},
         "event: response.completed\n" <>
           ~s(data: {"type":"response.completed","response":{"id":"r1","status":"completed"}}\n\n),
         "response.completed"},
        {:responses, %{model: "qwen", input: "hi", stream: true},
         "event: response.incomplete\n" <>
           ~s(data: {"type":"response.incomplete","response":{"id":"r2","status":"incomplete"}}\n\n),
         "response.incomplete"},
        {:completion, %{prompt: "hi", stream: true},
         ~s(data: {"content":"hel","stop":false}\n\n) <>
           ~s(data: {"content":"lo","stop":true}\n\n), true},
        {:infill, %{input_prefix: "a", input_suffix: "b", stream: true},
         ~s(data: {"content":"ok","stop":true}\n\n), true}
      ]

      for {fun, params, payload, expected_terminal} <- cases do
        {port, server_pid} =
          start_chunked_sse_server(fn sock ->
            send_chunk(sock, payload)

            # Deliberately keep the HTTP response body open with no EOF chunk.
            receive do
              :close -> :ok
            after
              5_000 -> :ok
            end
          end)

        try do
          client = Client.new(base_url: "http://127.0.0.1:#{port}", receive_timeout: 500)
          assert {:ok, stream} = apply(Client, fun, [client, params])

          events = Enum.to_list(stream)
          last = List.last(events)

          if is_boolean(expected_terminal) do
            assert last["stop"] == expected_terminal
          else
            assert last["type"] == expected_terminal
          end
        after
          send(server_pid, :close)
        end
      end
    end
  end

  defp start_chunked_sse_server(handler) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)

    pid =
      spawn(fn ->
        case :gen_tcp.accept(listen, 5_000) do
          {:ok, sock} ->
            drain_http_request(sock, "")

            :ok =
              :gen_tcp.send(
                sock,
                "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n"
              )

            handler.(sock)
            :gen_tcp.close(sock)

          _ ->
            :ok
        end

        :gen_tcp.close(listen)
      end)

    {port, pid}
  end

  defp drain_http_request(sock, buffer) do
    if String.contains?(buffer, "\r\n\r\n") do
      :ok
    else
      case :gen_tcp.recv(sock, 0, 2_000) do
        {:ok, data} -> drain_http_request(sock, buffer <> data)
        _ -> :ok
      end
    end
  end

  defp send_chunk(sock, data) do
    hex = Integer.to_string(byte_size(data), 16)
    :ok = :gen_tcp.send(sock, hex <> "\r\n" <> data <> "\r\n")
  end

  defp send_chunk_eof(sock) do
    :ok = :gen_tcp.send(sock, "0\r\n\r\n")
  end

  defp sse_plug(sse) do
    fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/event-stream")
      |> Plug.Conn.send_resp(200, sse)
    end
  end

  defp json_resp(conn, status, payload) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(payload))
  end
end
