defmodule LlamaCppSdk.Client do
  @moduledoc """
  Cross-platform HTTP and SSE client for a running `llama-server` instance.

  `LlamaCppSdk.Client` works in **client-only mode** against any reachable
  `llama-server` (or `llama-server.exe` on Windows) without spawning or managing
  OS subprocesses. It targets the `llama.cpp` `b13023` server HTTP contract,
  covering:

  - Health, capabilities, and discovery: `health/1`, `ready?/1`, `props/1`,
    `update_props/2`, `slots/1`, `models/1`, `load_model/2`, `unload_model/2`
  - OpenAI-compatible routes: `chat_completions/2` (`chat/2`), `completions/2`,
    `embeddings/2`, `responses/2`
  - Anthropic-compatible routes: `messages/2`, `count_tokens/2`
  - Native `llama-server` routes: `completion/2`, `infill/2`, `tokenize/2`,
    `detokenize/2`, `apply_template/2`, `rerank/2`
  - Endpoint locality inspection: `base_url/1`, `local?/1`, `locality/1`

  ## Quick Start

      client = LlamaCppSdk.Client.new("http://127.0.0.1:8080")
      true = LlamaCppSdk.Client.local?(client)
      {:ok, %{"status" => "ok"}} = LlamaCppSdk.Client.health(client)

      {:ok, response} =
        LlamaCppSdk.Client.chat(client, %{
          model: "local-model",
          messages: [%{role: "user", content: "Hello!"}]
        })

  ## Structured Output (JSON Schema & GBNF Grammar)

      schema = %{
        "type" => "object",
        "properties" => %{"answer" => %{"type" => "string"}},
        "required" => ["answer"]
      }

      {:ok, response} =
        LlamaCppSdk.Client.chat(client, %{
          model: "local-model",
          messages: [%{role: "user", content: "Return JSON."}],
          response_format: LlamaCppSdk.Client.json_schema_format("reply", schema)
        })

      # Or deterministic GBNF grammar constraints on /v1/chat/completions or /completion:
      {:ok, response} =
        LlamaCppSdk.Client.chat(client, %{
          model: "local-model",
          messages: [%{role: "user", content: "Yes or no?"}],
          grammar: ~s(root ::= "yes" | "no")
        })

  ## Streaming

  Pass `stream: true` (or `"stream" => true`) to `chat/2`, `chat_completions/2`,
  `completions/2`, `completion/2`, `infill/2`, `responses/2`, or `messages/2`
  to receive `{:ok, stream}` where `stream` is a lazy `Enumerable` yielding
  decoded SSE event maps.
  """

  alias LlamaCppSdk.{BootSpec, Error, SSE}
  alias SelfHostedInferenceCore.EndpointDescriptor

  @default_base_url "http://127.0.0.1:8080"
  @default_receive_timeout 120_000

  defstruct [:req, :base_url, :headers]

  @type t :: %__MODULE__{
          req: Req.Request.t(),
          base_url: String.t(),
          headers: %{optional(String.t()) => String.t()}
        }

  @type init_target ::
          String.t()
          | URI.t()
          | BootSpec.t()
          | EndpointDescriptor.t()
          | Req.Request.t()
          | keyword()

  @type params :: map() | keyword()
  @type json_result :: {:ok, map() | list()} | {:error, Error.t()}
  @type stream_or_json_result :: {:ok, map() | Enumerable.t()} | {:error, Error.t()}

  @doc """
  Creates a new `LlamaCppSdk.Client`.

  Accepts a URL string, `%URI{}`, `%LlamaCppSdk.BootSpec{}`,
  `%SelfHostedInferenceCore.EndpointDescriptor{}`, `%Req.Request{}`, or a keyword
  list of options:

  - `:base_url` - Server root or `/v1` URL (default: `"http://127.0.0.1:8080"`).
    Any trailing `/v1` segment is normalized so both `/v1/*` and native `/health`,
    `/props`, `/completion`, etc. routes resolve cleanly while preserving proxy
    prefixes such as `/llama`.
  - `:api_key` - Optional bearer token sent via `Authorization: Bearer <token>`.
  - `:headers` - Extra request headers as a map or keyword/tuple list.
  - `:receive_timeout` - Receive timeout in milliseconds (default: `120_000`).
  - `:plug` - Optional Plug / `Req.Test` adapter for tests.
  - `:req_options` - Additional options forwarded to `Req.new/1`.
  """
  @spec new(init_target()) :: t()
  def new(target \\ [])

  def new(url) when is_binary(url), do: new(base_url: url)

  def new(%URI{} = uri), do: new(base_url: URI.to_string(uri))

  def new(%BootSpec{} = spec) do
    new(base_url: spec.root_url <> spec.api_prefix, headers: spec.headers)
  end

  def new(%EndpointDescriptor{} = endpoint) do
    new(base_url: endpoint.base_url, headers: endpoint.headers || %{})
  end

  def new(%Req.Request{} = req) do
    base = extract_req_base_url(req) || @default_base_url
    normalized = normalize_root_url(base)
    %__MODULE__{req: req, base_url: normalized, headers: %{}}
  end

  def new(opts) when is_list(opts) do
    raw_base_url = Keyword.get(opts, :base_url, @default_base_url)
    base_url = normalize_root_url(raw_base_url)
    api_key = Keyword.get(opts, :api_key)
    user_headers = normalize_headers(Keyword.get(opts, :headers, %{}))
    headers = maybe_put_bearer(user_headers, api_key)
    receive_timeout = Keyword.get(opts, :receive_timeout, @default_receive_timeout)
    req_options = Keyword.get(opts, :req_options, [])

    req_opts =
      req_options
      |> Keyword.merge(
        base_url: base_url,
        headers: Map.to_list(headers),
        receive_timeout: receive_timeout,
        redirect: false,
        retry: false
      )
      |> maybe_put_opt(:plug, Keyword.get(opts, :plug))

    %__MODULE__{
      req: Req.new(req_opts),
      base_url: base_url,
      headers: headers
    }
  end

  @doc """
  Returns the normalized server root URL (preserving any API prefix, without `/v1`),
  or `nil` if the input is not a valid HTTP(S) URL.
  """
  @spec base_url(t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) ::
          String.t() | nil
  def base_url(%__MODULE__{base_url: url}) when is_binary(url) do
    case parse_http_url(url) do
      {:ok, uri} -> URI.to_string(uri)
      {:error, _} -> nil
    end
  end

  def base_url(%BootSpec{root_url: root_url, api_prefix: prefix}) do
    base_url(root_url <> (prefix || ""))
  end

  def base_url(%EndpointDescriptor{base_url: url}), do: base_url(url)

  def base_url(url) when is_binary(url) or is_struct(url, URI) do
    case parse_http_url(url) do
      {:ok, uri} -> URI.to_string(strip_v1_suffix(uri))
      {:error, _} -> nil
    end
  end

  def base_url(_), do: nil

  @doc """
  Returns `true` if the client, boot spec, endpoint descriptor, or URL targets a
  loopback address (`localhost`, `127.0.0.0/8`, or `::1`), and `false` otherwise.

  Fails closed (`false`) for invalid or non-HTTP(S) URLs.
  """
  @spec local?(t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) :: boolean()
  def local?(%__MODULE__{base_url: url}), do: local?(url)
  def local?(%BootSpec{host: host}), do: loopback_host?(host)
  def local?(%EndpointDescriptor{base_url: url}), do: local?(url)

  def local?(url) when is_binary(url) or is_struct(url, URI) do
    case parse_http_url(url) do
      {:ok, %URI{host: host}} -> loopback_host?(host)
      {:error, _} -> false
    end
  end

  def local?(_), do: false

  @doc """
  Returns `:local` if the target is a loopback address, or `:remote` otherwise.
  """
  @spec locality(t() | BootSpec.t() | EndpointDescriptor.t() | String.t() | URI.t()) ::
          :local | :remote
  def locality(target) do
    if local?(target), do: :local, else: :remote
  end

  @doc """
  Builds an OpenAI / `llama-server` JSON Schema `response_format` payload.

  ## Options

  - `:strict` - Whether to enforce strict schema adherence (default: `true`)
  - `:description` - Optional schema description
  """
  @spec json_schema_format(String.t(), map(), keyword()) :: %{
          required(String.t()) => String.t() | %{required(String.t()) => term()}
        }
  def json_schema_format(name, schema, opts \\ []) when is_binary(name) and is_map(schema) do
    json_schema =
      %{
        "name" => name,
        "strict" => Keyword.get(opts, :strict, true),
        "schema" => schema
      }
      |> maybe_put_map("description", Keyword.get(opts, :description))

    %{
      "type" => "json_schema",
      "json_schema" => json_schema
    }
  end

  # ============================================================================
  # Health, Capabilities, and Model Management
  # ============================================================================

  @doc """
  Queries `GET /health`.

  Returns `{:ok, %{"status" => "ok"}}` when the server is ready, or
  `{:error, %LlamaCppSdk.Error{type: :http, status: 503}}` while loading a model.
  """
  @spec health(t()) :: json_result()
  def health(%__MODULE__{} = client), do: get_json(client, "/health")

  @doc """
  Returns `true` if `GET /health` responds with HTTP 200 and a healthy status.
  """
  @spec ready?(t()) :: boolean()
  def ready?(%__MODULE__{} = client) do
    case health(client) do
      {:ok, %{"status" => status}} when is_binary(status) ->
        down = String.downcase(status)
        not String.contains?(down, "loading") and not String.contains?(down, "unavailable")

      {:ok, _other} ->
        true

      {:error, _} ->
        false
    end
  end

  @doc """
  Queries `GET /props` for server global properties, capabilities, modalities,
  chat template capabilities, and build info.
  """
  @spec props(t()) :: json_result()
  def props(%__MODULE__{} = client), do: get_json(client, "/props")

  @doc """
  Updates global server properties via `POST /props` (requires server started with `--props`).
  """
  @spec update_props(t(), params()) :: json_result()
  def update_props(%__MODULE__{} = client, params), do: post_json(client, "/props", params)

  @doc """
  Queries `GET /slots` for active inference slot status.
  """
  @spec slots(t()) :: json_result()
  def slots(%__MODULE__{} = client), do: get_json(client, "/slots")

  @doc """
  Lists loaded or available models via `GET /v1/models`.
  """
  @spec models(t()) :: json_result()
  def models(%__MODULE__{} = client), do: get_json(client, "/v1/models")

  @doc """
  Alias for `models/1`.
  """
  @spec list_models(t()) :: json_result()
  def list_models(%__MODULE__{} = client), do: models(client)

  @doc """
  Loads a model in router / multi-model mode via `POST /models/load`.
  """
  @spec load_model(t(), params()) :: json_result()
  def load_model(%__MODULE__{} = client, params), do: post_json(client, "/models/load", params)

  @doc """
  Unloads a model in router / multi-model mode via `POST /models/unload`.
  """
  @spec unload_model(t(), params()) :: json_result()
  def unload_model(%__MODULE__{} = client, params),
    do: post_json(client, "/models/unload", params)

  # ============================================================================
  # OpenAI- and Anthropic-Compatible Inference Routes
  # ============================================================================

  @doc """
  Creates an OpenAI-compatible chat completion via `POST /v1/chat/completions`.

  Supports non-streaming (`stream: false` / omitted) and SSE streaming
  (`stream: true`), tool calls (`tools`, `tool_choice`, `parallel_tool_calls`),
  structured JSON output (`response_format`, `json_schema`), GBNF `grammar`,
  and reasoning controls (`reasoning_format`, `reasoning_effort`,
  `chat_template_kwargs`).
  """
  @spec chat_completions(t(), params()) :: stream_or_json_result()
  def chat_completions(%__MODULE__{} = client, params) do
    post_streamable(client, "/v1/chat/completions", params)
  end

  @doc """
  Alias for `chat_completions/2`.
  """
  @spec chat(t(), params()) :: stream_or_json_result()
  def chat(%__MODULE__{} = client, params), do: chat_completions(client, params)

  @doc """
  Creates an OpenAI-compatible text completion via `POST /v1/completions`.
  """
  @spec completions(t(), params()) :: stream_or_json_result()
  def completions(%__MODULE__{} = client, params) do
    post_streamable(client, "/v1/completions", params)
  end

  @doc """
  Generates OpenAI-compatible embeddings via `POST /v1/embeddings`.
  """
  @spec embeddings(t(), params()) :: json_result()
  def embeddings(%__MODULE__{} = client, params),
    do: post_json(client, "/v1/embeddings", params)

  @doc """
  Calls the OpenAI Responses API via `POST /v1/responses` (supports `stream: true`).
  """
  @spec responses(t(), params()) :: stream_or_json_result()
  def responses(%__MODULE__{} = client, params) do
    post_streamable(client, "/v1/responses", params)
  end

  @doc """
  Calls the Anthropic-compatible Messages API via `POST /v1/messages` (supports `stream: true`).
  """
  @spec messages(t(), params()) :: stream_or_json_result()
  def messages(%__MODULE__{} = client, params) do
    post_streamable(client, "/v1/messages", params)
  end

  @doc """
  Counts tokens via the Anthropic-compatible `POST /v1/messages/count_tokens` route.
  """
  @spec count_tokens(t(), params()) :: json_result()
  def count_tokens(%__MODULE__{} = client, params) do
    post_json(client, "/v1/messages/count_tokens", params)
  end

  # ============================================================================
  # Native llama-server Endpoints
  # ============================================================================

  @doc """
  Runs a native completion via `POST /completion` (supports GBNF `grammar`,
  `json_schema`, `cache_prompt`, and `stream: true`).
  """
  @spec completion(t(), params()) :: stream_or_json_result()
  def completion(%__MODULE__{} = client, params) do
    post_streamable(client, "/completion", params)
  end

  @doc """
  Runs fill-in-the-middle code infilling via `POST /infill` (supports `stream: true`).
  """
  @spec infill(t(), params()) :: stream_or_json_result()
  def infill(%__MODULE__{} = client, params) do
    post_streamable(client, "/infill", params)
  end

  @doc """
  Tokenizes text via `POST /tokenize`.
  """
  @spec tokenize(t(), params()) :: json_result()
  def tokenize(%__MODULE__{} = client, params), do: post_json(client, "/tokenize", params)

  @doc """
  Detokenizes token IDs via `POST /detokenize`.
  """
  @spec detokenize(t(), params()) :: json_result()
  def detokenize(%__MODULE__{} = client, params), do: post_json(client, "/detokenize", params)

  @doc """
  Applies the loaded model's chat template via `POST /apply-template`.
  """
  @spec apply_template(t(), params()) :: json_result()
  def apply_template(%__MODULE__{} = client, params) do
    post_json(client, "/apply-template", params)
  end

  @doc """
  Reranks documents against a query via `POST /reranking`.
  """
  @spec rerank(t(), params()) :: json_result()
  def rerank(%__MODULE__{} = client, params), do: post_json(client, "/reranking", params)

  # ============================================================================
  # Transport Helpers
  # ============================================================================

  defp get_json(%__MODULE__{req: req, base_url: base_url}, path) do
    with {:ok, url} <- build_url(base_url, path) do
      req
      |> execute_request(method: :get, url: url, decode_body: false)
      |> handle_json_response()
    end
  end

  defp post_json(%__MODULE__{req: req, base_url: base_url}, path, params) do
    with {:ok, payload} <- normalize_params(params),
         {:ok, url} <- build_url(base_url, path),
         {:ok, body} <- encode_json(payload) do
      req
      |> execute_request(
        method: :post,
        url: url,
        body: body,
        headers: [{"content-type", "application/json"}],
        decode_body: false
      )
      |> handle_json_response()
    end
  end

  defp post_streamable(%__MODULE__{} = client, path, params) do
    with {:ok, payload} <- normalize_params(params) do
      if stream_requested?(payload) do
        post_sse_stream(client, path, payload)
      else
        post_json(client, path, payload)
      end
    end
  end

  defp post_sse_stream(%__MODULE__{req: req, base_url: base_url}, path, payload) do
    with {:ok, url} <- build_url(base_url, path),
         {:ok, body} <- encode_json(payload) do
      parent = self()
      ref = make_ref()

      {:ok, pid} =
        Task.start(fn ->
          run_sse_worker(req, url, body, parent, ref)
        end)

      monitor_ref = Process.monitor(pid)

      receive do
        {^ref, :ready} ->
          stream = build_sse_stream(pid, ref, monitor_ref)
          {:ok, stream}

        {^ref, {:error, %Error{} = error}} ->
          Process.demonitor(monitor_ref, [:flush])
          {:error, error}

        {:DOWN, ^monitor_ref, :process, ^pid, reason} ->
          {:error, Error.connection(reason)}
      end
    end
  end

  defp run_sse_worker(req, url, body, parent, ref) do
    state_agent = :erlang.put(:sse_state, %{notified?: false, buffer: "", error_body: ""})
    _ = state_agent

    result =
      execute_request(req,
        method: :post,
        url: url,
        body: body,
        headers: [
          {"content-type", "application/json"},
          {"accept", "text/event-stream"}
        ],
        decode_body: false,
        into: fn {:data, chunk}, {req_acc, resp_acc} ->
          handle_sse_chunk(chunk, resp_acc.status, parent, ref)
          {:cont, {req_acc, resp_acc}}
        end
      )

    finalize_sse_worker(result, parent, ref)
  end

  defp handle_sse_chunk(chunk, status, parent, ref) when status in 200..299 do
    state = :erlang.get(:sse_state)

    if not state.notified? do
      send(parent, {ref, :ready})
    end

    {events, remaining} = SSE.parse_chunk(state.buffer, chunk)
    Enum.each(events, &send(parent, {ref, {:event, &1}}))
    :erlang.put(:sse_state, %{state | notified?: true, buffer: remaining})
  end

  defp handle_sse_chunk(chunk, _status, _parent, _ref) do
    state = :erlang.get(:sse_state)
    :erlang.put(:sse_state, %{state | error_body: state.error_body <> chunk})
  end

  defp finalize_sse_worker({:ok, %{status: status}}, parent, ref) when status in 200..299 do
    state = :erlang.get(:sse_state)

    if not state.notified? do
      send(parent, {ref, :ready})
    end

    state.buffer
    |> SSE.flush()
    |> Enum.each(&send(parent, {ref, {:event, &1}}))

    send(parent, {ref, :eof})
  end

  defp finalize_sse_worker({:ok, %{status: status, body: body}}, parent, ref) do
    state = :erlang.get(:sse_state)
    raw_body = if(state.error_body != "", do: state.error_body, else: body)
    error = Error.http(status, decode_maybe_json(raw_body))
    send(parent, {ref, {:error, error}})
  end

  defp finalize_sse_worker({:error, %Error{} = error}, parent, ref) do
    send(parent, {ref, {:error, error}})
  end

  defp build_sse_stream(pid, ref, monitor_ref) do
    Stream.resource(
      fn -> {pid, ref, monitor_ref, :open} end,
      fn
        {_pid, _ref, _mon, :closed} = state ->
          {:halt, state}

        {worker_pid, stream_ref, mon_ref, :open} = state ->
          receive do
            {^stream_ref, {:event, {:data, event}}} ->
              {[event], state}

            {^stream_ref, {:event, :done}} ->
              {:halt, {worker_pid, stream_ref, mon_ref, :closed}}

            {^stream_ref, {:event, {:error, %Error{} = error}}} ->
              raise error

            {^stream_ref, {:error, %Error{} = error}} ->
              raise error

            {^stream_ref, :eof} ->
              {:halt, {worker_pid, stream_ref, mon_ref, :closed}}

            {:DOWN, ^mon_ref, :process, ^worker_pid, :normal} ->
              {:halt, {worker_pid, stream_ref, mon_ref, :closed}}

            {:DOWN, ^mon_ref, :process, ^worker_pid, reason} ->
              raise Error.connection(reason)
          end
      end,
      fn {worker_pid, _stream_ref, mon_ref, _status} ->
        Process.demonitor(mon_ref, [:flush])
        if Process.alive?(worker_pid), do: Process.exit(worker_pid, :shutdown)
      end
    )
  end

  defp execute_request(req, opts) do
    case Req.request(req, opts) do
      {:ok, %Req.Response{} = response} ->
        {:ok, response}

      {:error, reason} ->
        {:error, Error.connection(reason)}
    end
  rescue
    exception ->
      {:error, Error.connection(exception)}
  end

  defp handle_json_response({:ok, %Req.Response{status: status, body: body}})
       when status in 200..299 do
    decode_success_body(body)
  end

  defp handle_json_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, Error.http(status, decode_maybe_json(body))}
  end

  defp handle_json_response({:error, %Error{} = error}), do: {:error, error}

  defp decode_success_body(body) when is_map(body) or is_list(body), do: {:ok, body}
  defp decode_success_body(""), do: {:ok, %{}}

  defp decode_success_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) ->
        {:ok, decoded}

      {:ok, scalar} ->
        {:ok, %{"value" => scalar}}

      {:error, reason} ->
        trimmed = String.trim(body)

        if trimmed in ["ok", "healthy"] do
          {:ok, %{"status" => trimmed}}
        else
          {:error, Error.decode(reason, body)}
        end
    end
  end

  defp decode_maybe_json(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _} -> body
    end
  end

  defp decode_maybe_json(body), do: body

  defp encode_json(payload) do
    case Jason.encode(payload) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, reason} -> {:error, Error.request("Failed to encode JSON payload", reason)}
    end
  end

  defp normalize_params(params) when is_map(params), do: {:ok, params}

  defp normalize_params(params) when is_list(params) do
    if Keyword.keyword?(params) do
      {:ok, Map.new(params)}
    else
      {:error, Error.request("Expected request parameters as a map or keyword list", params)}
    end
  end

  defp normalize_params(other) do
    {:error, Error.request("Expected request parameters as a map or keyword list", other)}
  end

  defp stream_requested?(payload) when is_map(payload) do
    Map.get(payload, :stream) == true or Map.get(payload, "stream") == true
  end

  defp build_url(base_url, path) do
    with {:ok, uri} <- parse_http_url(base_url) do
      prefix = String.trim_trailing(uri.path || "", "/")
      {:ok, URI.to_string(%{uri | path: prefix <> path, query: nil, fragment: nil})}
    end
  end

  defp normalize_root_url(%URI{} = uri), do: normalize_root_url(URI.to_string(uri))

  defp normalize_root_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    case parse_http_url(trimmed) do
      {:ok, uri} ->
        uri
        |> strip_v1_suffix()
        |> Map.put(:query, nil)
        |> Map.put(:fragment, nil)
        |> URI.to_string()

      {:error, _} ->
        trimmed
    end
  end

  defp normalize_root_url(_other), do: ""

  defp strip_v1_suffix(%URI{path: path} = uri) do
    trimmed = String.trim_trailing(path || "", "/")

    cleaned =
      if String.ends_with?(trimmed, "/v1") do
        String.slice(trimmed, 0, byte_size(trimmed) - 3)
      else
        trimmed
      end

    %{uri | path: if(cleaned == "", do: nil, else: cleaned)}
  end

  defp parse_http_url(%URI{} = uri), do: parse_http_url(URI.to_string(uri))

  defp parse_http_url(url) when is_binary(url) do
    with {:ok, %URI{scheme: scheme, host: host, port: port, userinfo: nil} = uri} <-
           URI.new(String.trim(url)),
         true <- scheme in ["http", "https"] and is_binary(host) and host != "",
         true <- is_integer(port) and port in 1..65_535 do
      {:ok, uri}
    else
      _ ->
        {:error, Error.request("Expected an absolute HTTP(S) URL without credentials", url)}
    end
  end

  defp parse_http_url(other) do
    {:error, Error.request("Expected an absolute HTTP(S) URL without credentials", other)}
  end

  defp extract_req_base_url(%Req.Request{options: options, url: url}) do
    cond do
      is_binary(options[:base_url]) -> options[:base_url]
      is_struct(options[:base_url], URI) -> URI.to_string(options[:base_url])
      is_struct(url, URI) and is_binary(url.host) -> URI.to_string(url)
      true -> nil
    end
  end

  defp loopback_host?(host) when is_binary(host) do
    normalized =
      host
      |> String.trim()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")
      |> String.downcase()

    if normalized == "localhost" do
      true
    else
      case :inet.parse_address(String.to_charlist(normalized)) do
        {:ok, {127, _, _, _}} -> true
        {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
        _ -> false
      end
    end
  end

  defp loopback_host?(_), do: false

  defp normalize_headers(headers) when is_map(headers) do
    Map.new(headers, fn {k, v} -> {k |> to_string() |> String.downcase(), to_string(v)} end)
  end

  defp normalize_headers(headers) when is_list(headers) do
    Map.new(headers, fn {k, v} -> {k |> to_string() |> String.downcase(), to_string(v)} end)
  end

  defp normalize_headers(_), do: %{}

  defp maybe_put_bearer(headers, api_key) when is_binary(api_key) and api_key != "" do
    Map.put_new(headers, "authorization", "Bearer " <> api_key)
  end

  defp maybe_put_bearer(headers, _api_key), do: headers

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)
end
