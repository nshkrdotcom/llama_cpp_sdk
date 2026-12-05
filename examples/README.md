# Examples

All examples in this directory run against a **real** `llama-server` binary and
a real GGUF model (no mocks or fake servers).

## Prerequisites (Linux / WSL & Windows)

1. Install `llama.cpp` (`llama-server`):
   - **Linux / WSL**: install or build `llama-server` on your `PATH` (see [ggml-org/llama.cpp releases](https://github.com/ggml-org/llama.cpp/releases)).
   - **Windows 11**: `winget install ggml.llamacpp` or download the CUDA release zip from GitHub.
2. Start `llama-server` locally for client-only examples:

   ```bash
   # Linux / WSL
   llama-server -m /path/to/model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
   ```

   ```powershell
   # Windows PowerShell
   llama-server.exe -m C:\models\model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
   ```

3. Verify your server with the cross-platform preflight script:

   ```bash
   mix run examples/preflight.exs
   ```

## Example Map

### Client-Only Mode (connect to an already-running `llama-server`)

- `preflight.exs` — Verifies loopback locality, `/health`, `/props`, and `/v1/models`, printing Linux and Windows startup instructions if unreachable.
- `chat_and_streaming.exs` — Non-streaming and SSE streaming `/v1/chat/completions`.
- `structured_output.exs` — Deterministic JSON Schema (`response_format`) and GBNF (`grammar`) constrained output.
- `native_endpoints.exs` — Native `/tokenize`, `/detokenize`, `/apply-template`, `/completion` (with GBNF grammar), and `/slots`.

```bash
mix run examples/preflight.exs
mix run examples/chat_and_streaming.exs
mix run examples/structured_output.exs
mix run examples/native_endpoints.exs
```

Optional overrides: `LLAMA_SERVER_URL` (default `http://127.0.0.1:8080`),
`LLAMA_API_KEY`, and `LLAMA_MODEL`.

### Managed `:spawned` Endpoint Publication Demo

`spawned_endpoint_demo.exs` launches a real `llama-server` subprocess via
`LlamaCppSdk.resolve_endpoint/3`, prints the published
`SelfHostedInferenceCore.EndpointDescriptor` (endpoint publication), executes a
live chat completion through `LlamaCppSdk.Client.new(resolution.endpoint)`, and
cleanly stops the server:

```bash
LLAMA_MODEL_PATH=/path/to/model.gguf mix run examples/spawned_endpoint_demo.exs
```
