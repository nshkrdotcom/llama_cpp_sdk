<p align="center">
  <img src="assets/llama_cpp_sdk.svg" alt="llama_cpp_sdk logo" width="200" height="200" />
</p>

<p align="center">
  <a href="https://hex.pm/packages/llama_cpp_sdk">
    <img src="https://img.shields.io/hexpm/v/llama_cpp_sdk.svg" alt="Hex version" />
  </a>
  <a href="https://hexdocs.pm/llama_cpp_sdk">
    <img src="https://img.shields.io/badge/hexdocs-llama__cpp__sdk-blue.svg" alt="HexDocs" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT License" />
  </a>
</p>

# LlamaCppSdk

`llama_cpp_sdk` is the Elixir SDK and concrete backend package for `llama.cpp`
(`llama-server` `b13023`) inside the self-hosted inference stack:

```text
execution_plane
  -> self_hosted_inference_core
  -> llama_cpp_sdk
  -> req_llm / LlamaCppSdk.Client through published EndpointDescriptor values
```

It supports two complementary workflows:

1. **Client-only HTTP / SSE mode (`LlamaCppSdk.Client`)** — Connect directly to
   an already-running `llama-server` (Linux, macOS, or Windows `llama-server.exe`)
   without spawning OS subprocesses. Covers `/v1/chat/completions` (streaming
   and non-streaming, tool calls, JSON schema `response_format`, GBNF `grammar`,
   reasoning controls), `/v1/completions`, `/v1/embeddings`, `/v1/models`,
   `/v1/responses`, `/v1/messages`, `/health`, `/props`, `/slots`, `/completion`,
   `/infill`, `/tokenize`, `/detokenize`, `/apply-template`, `/reranking`, and
   loopback locality inspection (`LlamaCppSdk.local?/1`, `LlamaCppSdk.locality/1`).
2. **Managed backend mode (`self_hosted_inference_core`)** — Owns the
   `llama-server` specifics that do not belong in the shared kernel:
   - boot-spec normalization (including KV-cache quant, `--jinja`, `--fit`, and reasoning flags)
   - `llama-server` flag rendering
   - readiness and health probes
   - stop semantics for a spawned service
   - backend manifest publication
   - OpenAI-compatible endpoint descriptor production

The managed kernel backend itself does not parse OpenAI payloads, token streams,
or inference responses — those stay cleanly separated in `LlamaCppSdk.Client` or
northbound in `req_llm` and the calling control plane.

The phase-1 proof fixture also serves `/v1/chat/completions` with both standard
JSON and SSE streaming responses so the published endpoint contract can be
exercised honestly by northbound clients.

## Current Release Boundary

The first backend release is intentionally narrow and truthful:

- supported startup kind: `:spawned`
- supported execution surface: `:local_subprocess`
- non-local execution surfaces: rejected during boot-spec normalization
- published protocol: `:openai_chat_completions`
- northbound integration: `self_hosted_inference_core`
- `:ssh_exec` story: documented as a future additive path once remote model-path
  semantics, readiness reachability, and shutdown guarantees are verified

## Installation

Add the package to your dependency list:

```elixir
def deps do
  [
    {:llama_cpp_sdk, "~> 0.2.0"}
  ]
end
```

`llama_cpp_sdk` depends on `self_hosted_inference_core` and the shared
`execution_plane` substrate beneath it.

## Quick Start

### Client-Only Mode (Connect to a Running `llama-server` / `llama-server.exe`)

```elixir
client = LlamaCppSdk.client("http://127.0.0.1:8080")
true = LlamaCppSdk.local?(client)
true = LlamaCppSdk.Client.ready?(client)

{:ok, response} =
  LlamaCppSdk.Client.chat(client, %{
    model: "qwen3-14b",
    messages: [%{role: "user", content: "Hello from Elixir!"}]
  })
```

See [`guides/http_client.md`](guides/http_client.md) for streaming SSE, JSON
Schema `response_format`, GBNF `grammar`, native endpoints, and Windows/Linux
`llama-server` setup.

### Managed Backend Mode (`self_hosted_inference_core`)

Resolve a spawned endpoint through the shared kernel:

```elixir
alias LlamaCppSdk
alias SelfHostedInferenceCore.ConsumerManifest

consumer =
  ConsumerManifest.new!(
    consumer: :jido_integration_req_llm,
    accepted_runtime_kinds: [:service],
    accepted_management_modes: [:jido_managed],
    accepted_protocols: [:openai_chat_completions],
    required_capabilities: %{streaming?: true},
    optional_capabilities: %{tool_calling?: :unknown},
    constraints: %{startup_kind: :spawned},
    metadata: %{}
  )

{:ok, resolution} =
  LlamaCppSdk.resolve_endpoint(
    %{
      model: "/models/qwen3-14b-instruct.gguf",
      alias: "qwen3-14b-instruct",
      host: "127.0.0.1",
      port: 8080,
      ctx_size: 8_192,
      gpu_layers: :all,
      threads: 8,
      parallel: 2,
      flash_attn: :auto
    },
    consumer,
    owner_ref: "run-123",
    ttl_ms: 30_000
  )

resolution.endpoint.base_url
resolution.lease.lease_ref
```

The backend normalizes the boot spec, registers itself with
`self_hosted_inference_core`, and publishes an endpoint descriptor once the
service is actually ready.

That published descriptor is the northbound contract used by
`jido_integration`. The caller should execute requests against:

- `endpoint.base_url <> "/chat/completions"` for chat completions
- `endpoint.headers` for bearer auth or other published headers

## Supported Boot Fields

The first release supports normalized fields for the installed
`llama-server` CLI surface:

- `binary_path`
- `launcher_args`
- `model`
- `alias`
- `host`
- `port`
- `ctx_size`
- `gpu_layers`
- `threads`
- `threads_batch`
- `parallel`
- `flash_attn`
- `cache_type_k`
- `cache_type_v`
- `jinja`
- `fit`
- `reasoning`
- `reasoning_format`
- `reasoning_effort`
- `reasoning_budget`
- `context_shift`
- `metrics`
- `props`
- `slots`
- `embeddings`
- `api_key`
- `api_key_file`
- `api_prefix`
- `timeout_seconds`
- `threads_http`
- `pooling`
- `environment`
- `extra_args`
- `governed_authority`

See [`guides/boot_spec.md`](guides/boot_spec.md) for the full contract.
When `api_key_file` is provided, `llama_cpp_sdk` reads it to derive the
published authorization header for northbound clients.

## Governed Mode

Standalone boot specs still accept direct local endpoint config, endpoint auth,
and process env. Governed runs are selected by passing
`governed_authority: %LlamaCppSdk.GovernedAuthority{}` or equivalent attrs.

In governed mode, these authority-bearing values are materialized only from the
authority packet:

- local service endpoint identity
- model path, alias, and model identity
- endpoint bearer token or materialized token file
- subprocess environment
- target, surface, and attach refs
- redaction and operation policy refs

Direct `api_key`, `api_key_file`, `model`, `environment`,
`execution_surface`, endpoint, model-config, process-argument, or metadata
fields are rejected when `governed_authority` is present. Backend stdout,
stderr, data, and exit logs redact the materialized endpoint token and process
env values before storing recent events or error stderr.

## Readiness And Health

Readiness is owned here, above the transport seam:

1. launch the spawned process via `execution_plane`
2. probe TCP reachability on the requested host and port
3. probe HTTP availability on `/health` or `/v1/models`
4. publish the endpoint only after readiness succeeds

Health continues to poll after publication so the shared kernel can expose
`healthy`, `degraded`, or `unavailable` runtime truth.

This package stays a backend layer above the family kit. It does not turn
Execution Plane details into its public API and it does not absorb
service-runtime lease or attachability semantics that belong in
`self_hosted_inference_core`.

## Examples And Guides

- [`guides/http_client.md`](guides/http_client.md)
- [`guides/architecture.md`](guides/architecture.md)
- [`guides/boot_spec.md`](guides/boot_spec.md)
- [`guides/readiness_and_health.md`](guides/readiness_and_health.md)
- [`guides/integration_with_self_hosted_inference_core.md`](guides/integration_with_self_hosted_inference_core.md)
- [`examples/README.md`](examples/README.md)

## Development

Run the normal quality checks from the repo root when your environment allows
Mix to create its local coordination socket:

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
MIX_ENV=test mix credo --strict
MIX_ENV=dev mix dialyzer
mix docs
```

## License

This repository is released under the MIT License. See `LICENSE` for the
canonical license text and `CHANGELOG.md` for release history.
