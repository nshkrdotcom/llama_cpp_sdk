# Changelog

All notable changes to this project will be documented in this file.

The format is based on Keep a Changelog, and this project adheres to Semantic
Versioning.

## [0.2.0] - 2026-12-05

### Added

- Standalone cross-platform HTTP/SSE client (`LlamaCppSdk.Client`, `LlamaCppSdk.SSE`,
  `LlamaCppSdk.Error`, and top-level `LlamaCppSdk.client/1`) targeting `llama.cpp`
  `b13023` in client-only mode (Linux, macOS, and Windows `llama-server.exe`
  without subprocess spawning).
- Demand-driven SSE streams support one consumer, including a consumer in a
  different process from the opener. Streams expire if no consumer attaches.
  Streaming routes enforce their terminal markers and surface premature EOF
  and provider failures as stream errors.
- HTTP endpoint coverage: `/v1/chat/completions` (non-streaming + SSE
  streaming, tool calls, `response_format` JSON schema via `json_schema_format/3`,
  GBNF `grammar`, reasoning controls), `/v1/completions`, `/v1/embeddings`,
  `/v1/models`, `/v1/responses`, `/v1/messages`, `/v1/messages/count_tokens`,
  `/health`, `/props`, `/slots`, `/models/load`, `/models/unload`, `/completion`,
  `/infill`, `/tokenize`, `/detokenize`, `/apply-template`, and `/reranking`.
- Endpoint inspection and locality helpers (`LlamaCppSdk.base_url/1`,
  `LlamaCppSdk.local?/1`, `LlamaCppSdk.locality/1`) recognizing loopback
  `localhost`, `127.0.0.0/8`, and `::1` and failing closed for invalid URLs.
- Modern `llama.cpp` `b13023` CLI boot-spec fields and command rendering:
  `cache_type_k`, `cache_type_v`, `jinja`, `fit`, `reasoning`, `reasoning_format`,
  `reasoning_effort`, `reasoning_budget`, `context_shift`, `metrics`, `props`,
  and `slots`.
- Governed local-service authority materialization for endpoint auth, model
  config, process env, and attach refs, with backend log redaction for
  materialized token and env values.
- Client-only and Windows/Linux `llama-server` setup guide
  (`guides/http_client.md`).

### Changed

- Updated all Hex dependencies to the latest releases (`execution_plane ~> 0.3.2`,
  `execution_plane_process ~> 0.3.3`, `req ~> 0.7.5`, `jason ~> 1.4.5`,
  `ex_doc ~> 0.40.5`, `credo ~> 1.7.19`, `dialyxir ~> 1.4.9`).
- Verified cleanly on Elixir 1.20 / OTP 29 (removing redundant boolean clause in
  `LlamaCppSdk.BootSpec` and handling both `ExecutionPlane.ProcessExit` and
  `ExternalRuntimeTransport.ProcessExit` in the backend runtime).
- Clarified that locality describes the configured HTTP endpoint, including
  when a loopback endpoint is a forwarding proxy.
- Classified `"loading"` health bodies in readiness/health probes as `:degraded`.

## [0.1.0] - 2026-04-06

- Initial Release

[0.2.0]: https://github.com/nshkrdotcom/llama_cpp_sdk/releases/tag/v0.2.0
