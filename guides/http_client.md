# HTTP Client & Server Setup

`LlamaCppSdk.Client` connects directly to an already-running `llama-server`
instance over HTTP/SSE without spawning or supervising OS subprocesses. This
client-only mode works identically on Linux, macOS, and Windows (including
standalone Mix releases targeting `llama-server.exe`).

`LlamaCppSdk.Client` targets the `llama.cpp` `b13023` server HTTP contract.

## Quick Start

```elixir
client = LlamaCppSdk.client("http://127.0.0.1:8080")

# Locality & readiness checks
true = LlamaCppSdk.local?(client)
:local = LlamaCppSdk.locality(client)
true = LlamaCppSdk.Client.ready?(client)
{:ok, props} = LlamaCppSdk.Client.props(client)
{:ok, models} = LlamaCppSdk.Client.models(client)

# Chat completion
{:ok, response} =
  LlamaCppSdk.Client.chat(client, %{
    model: "qwen3-14b",
    messages: [
      %{role: "system", content: "Be concise."},
      %{role: "user", content: "Summarize BEAM supervision trees in one sentence."}
    ]
  })
```

You can also initialize a client with explicit options, a `%LlamaCppSdk.BootSpec{}`,
or a published `%SelfHostedInferenceCore.EndpointDescriptor{}`:

```elixir
client =
  LlamaCppSdk.Client.new(
    base_url: "http://127.0.0.1:8080/llama/v1",
    api_key: "local-secret",
    receive_timeout: 120_000
  )
```

Trailing `/v1` segments are normalized automatically while preserving proxy
mount prefixes (such as `/llama`), so both `/v1/*` compatibility routes and
native `/health`, `/props`, `/slots`, and `/completion` routes resolve cleanly.

## Streaming (SSE)

Pass `stream: true` to receive a lazy `Enumerable` of decoded JSON event maps:

```elixir
{:ok, stream} =
  LlamaCppSdk.Client.chat(client, %{
    model: "qwen3-14b",
    messages: [%{role: "user", content: "Count from 1 to 5."}],
    stream: true
  })

Enum.each(stream, fn chunk ->
  if delta = get_in(chunk, ["choices", Access.at(0), "delta", "content"]) do
    IO.write(delta)
  end
end)
```

Streaming works on `chat/2` (`chat_completions/2`), `completions/2`,
`responses/2`, `messages/2`, `completion/2`, and `infill/2`. Non-2xx responses
return `{:error, %LlamaCppSdk.Error{type: :http, status: status}}` before the
stream starts. Streams are demand-driven, can be enumerated in another process
within `:stream_attach_timeout` (default 30s), drain cleanly on early consumer
exit, and enforce each route's terminal SSE completion marker (`[DONE]`,
`message_stop`, `response.completed`/`response.incomplete`, or native
`stop: true`), raising `%LlamaCppSdk.Error{type: :stream}` if the stream ends
early or emits a provider failure frame.

> Note on locality: `LlamaCppSdk.local?/1` and `LlamaCppSdk.locality/1` inspect
> the configured HTTP destination (`localhost`, `127.0.0.0/8`, or `::1`). They
> do not verify whether a local reverse proxy or tunnel forwards traffic to a
> remote server.

## Structured Output (JSON Schema & GBNF Grammar)

`llama-server` enforces deterministic structured output at sampling time using
either OpenAI-style `response_format` JSON schemas or native GBNF grammars:

```elixir
schema = %{
  "type" => "object",
  "properties" => %{
    "summary" => %{"type" => "string"},
    "confidence" => %{"type" => "number"}
  },
  "required" => ["summary", "confidence"],
  "additionalProperties" => false
}

{:ok, response} =
  LlamaCppSdk.Client.chat(client, %{
    model: "qwen3-14b",
    messages: [%{role: "user", content: "Classify this ticket."}],
    response_format: LlamaCppSdk.Client.json_schema_format("classification", schema)
  })
```

Or pass a raw GBNF grammar to `chat/2` or native `completion/2`:

```elixir
{:ok, response} =
  LlamaCppSdk.Client.chat(client, %{
    model: "qwen3-14b",
    messages: [%{role: "user", content: "Reply yes or no."}],
    grammar: ~s(root ::= "yes" | "no")
  })
```

## Endpoint Coverage (`llama.cpp` `b13023`)

| Function | Route | Purpose |
| --- | --- | --- |
| `health/1`, `ready?/1` | `GET /health` | Server & model load readiness (`503` while loading) |
| `props/1`, `update_props/2` | `GET/POST /props` | Server properties, modalities, chat template caps, build info |
| `slots/1` | `GET /slots` | Active inference slot status |
| `models/1` (`list_models/1`) | `GET /v1/models` | Loaded/available model list |
| `load_model/2`, `unload_model/2` | `POST /models/load`, `/models/unload` | Multi-model router control |
| `chat/2` (`chat_completions/2`) | `POST /v1/chat/completions` | Chat completions, tool calls, JSON schema, GBNF, reasoning, SSE |
| `completions/2` | `POST /v1/completions` | OpenAI-compatible text completions (JSON or SSE) |
| `embeddings/2` | `POST /v1/embeddings` | OpenAI-compatible embeddings |
| `responses/2` | `POST /v1/responses` | OpenAI Responses API (JSON or SSE) |
| `messages/2`, `count_tokens/2` | `POST /v1/messages`, `/v1/messages/count_tokens` | Anthropic Messages API & token counting |
| `completion/2`, `infill/2` | `POST /completion`, `/infill` | Native completion & FIM code infilling |
| `tokenize/2`, `detokenize/2` | `POST /tokenize`, `/detokenize` | Tokenizer inspection |
| `apply_template/2` | `POST /apply-template` | Render model chat templates |
| `rerank/2` | `POST /reranking` | Document reranking |

## Endpoint Locality Inspection

Use `LlamaCppSdk.local?/1` and `LlamaCppSdk.locality/1` to enforce local-only
privacy policies before sending requests:

```elixir
LlamaCppSdk.local?("http://127.0.0.1:8080") #=> true
LlamaCppSdk.local?("http://[::1]:8080")     #=> true
LlamaCppSdk.local?("http://localhost:8080") #=> true
LlamaCppSdk.local?("http://10.0.0.5:8080")  #=> false
LlamaCppSdk.locality(client)                #=> :local | :remote
```

Wildcard bind addresses (`0.0.0.0`, `::`), remote hosts, and malformed or
non-HTTP(S) URLs fail closed (`false` / `:remote`).

## Running `llama-server` (Windows & Linux)

For desktop and production apps, keep `llama-server` decoupled from the BEAM:
start it independently and let your Elixir app probe `Client.health/1` /
`Client.ready?/1` instead of coupling server lifetimes to the BEAM VM.

### Windows 11 x64 (CUDA / 16 GB VRAM)

1. Install via `winget` or download a CUDA release zip from the official
   [ggml-org/llama.cpp releases](https://github.com/ggml-org/llama.cpp/releases):

   ```powershell
   winget install ggml.llamacpp
   ```

2. Start `llama-server.exe` bound strictly to loopback with KV-cache
   quantization and Jinja tool/template support enabled:

   ```powershell
   llama-server.exe `
     -m C:\models\Qwen3-14B-Q4_K_M.gguf `
     --alias qwen3-14b `
     -ngl 99 `
     -c 8192 `
     -ctk q8_0 -ctv q8_0 `
     --flash-attn on `
     --jinja `
     --host 127.0.0.1 `
     --port 8080
   ```

3. Verify readiness from PowerShell or Elixir:

   ```powershell
   curl http://127.0.0.1:8080/health
   ```

### Linux / WSL2

```bash
llama-server \
  -m ~/models/Qwen3-14B-Q4_K_M.gguf \
  --alias qwen3-14b \
  -ngl 99 \
  -c 8192 \
  -ctk q8_0 -ctv q8_0 \
  --flash-attn on \
  --jinja \
  --host 127.0.0.1 \
  --port 8080
```
