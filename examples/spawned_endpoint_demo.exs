# Real `:spawned` Endpoint Publication Demo
#
# Launches a real `llama-server` process via `LlamaCppSdk.resolve_endpoint/3`,
# prints the published `EndpointDescriptor`, executes a live chat completion
# through `LlamaCppSdk.Client.new(resolution.endpoint)`, and shuts down cleanly.
#
# Required environment variable:
#   LLAMA_MODEL_PATH - Path to a local .gguf model file
#
# Optional environment variables:
#   LLAMA_SERVER_BIN - Path to llama-server executable (default: "llama-server")
#   LLAMA_PORT       - TCP port to bind (default: ephemeral free loopback port)

alias LlamaCppSdk.Client
alias SelfHostedInferenceCore.ConsumerManifest

model_path = System.get_env("LLAMA_MODEL_PATH")

if is_nil(model_path) or not File.exists?(model_path) do
  IO.puts(:stderr, """
  Set LLAMA_MODEL_PATH to an existing local .gguf model file to run this example:

    LLAMA_MODEL_PATH=/path/to/model.gguf mix run examples/spawned_endpoint_demo.exs
  """)

  System.halt(1)
end

binary_path =
  System.get_env("LLAMA_SERVER_BIN") ||
    System.find_executable("llama-server") ||
    "llama-server"

port =
  case System.get_env("LLAMA_PORT") do
    nil ->
      {:ok, socket} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
      {:ok, p} = :inet.port(socket)
      :ok = :gen_tcp.close(socket)
      p

    raw ->
      String.to_integer(raw)
  end

consumer =
  ConsumerManifest.new!(
    consumer: :jido_integration_req_llm,
    accepted_runtime_kinds: [:service],
    accepted_management_modes: [:jido_managed],
    accepted_protocols: [:openai_chat_completions],
    required_capabilities: %{streaming?: true},
    optional_capabilities: %{tool_calling?: :unknown},
    constraints: %{startup_kind: :spawned},
    metadata: %{example: true}
  )

{:ok, resolution} =
  LlamaCppSdk.resolve_endpoint(
    %{
      binary_path: binary_path,
      model: model_path,
      alias: "spawned-demo",
      host: "127.0.0.1",
      port: port,
      ctx_size: 2_048,
      gpu_layers: :all,
      ready_timeout_ms: 60_000
    },
    consumer,
    owner_ref: "example-owner",
    ttl_ms: 60_000
  )

try do
  IO.puts("Instance:         #{resolution.instance.instance_id}")
  IO.puts("Endpoint:         #{resolution.endpoint.base_url}")
  IO.puts("Chat URL:         #{resolution.endpoint.base_url}/chat/completions")
  IO.puts("Management mode:  #{inspect(resolution.endpoint.management_mode)}")
  IO.puts("Locality:         #{LlamaCppSdk.locality(resolution.endpoint)}")
  IO.puts("Lease ref:        #{resolution.lease.lease_ref}")

  client = Client.new(resolution.endpoint)

  {:ok, reply} =
    Client.chat(client, %{
      model: "spawned-demo",
      messages: [%{role: "user", content: "Reply with the word OK."}],
      max_tokens: 64,
      temperature: 0.0,
      reasoning_effort: "none"
    })

  text = get_in(reply, ["choices", Access.at(0), "message", "content"]) || ""
  IO.puts("Live reply:       #{String.trim(text)}")
after
  _ =
    SelfHostedInferenceCore.release_lease(
      resolution.instance.instance_id,
      resolution.lease.lease_ref
    )

  _ = SelfHostedInferenceCore.stop_instance(resolution.instance.instance_id)
end
