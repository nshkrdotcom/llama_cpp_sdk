# Cross-platform Preflight Check for a live llama-server (Linux, macOS, Windows)
#
# Run with:
#   mix run examples/preflight.exs
#
# Optional environment variables:
#   LLAMA_SERVER_URL - Server URL (default: http://127.0.0.1:8080)
#   LLAMA_API_KEY    - Optional bearer token

alias LlamaCppSdk.Client

url = System.get_env("LLAMA_SERVER_URL") || "http://127.0.0.1:8080"
api_key = System.get_env("LLAMA_API_KEY")
client = Client.new(base_url: url, api_key: api_key)

IO.puts("== LlamaCppSdk Preflight ==")
IO.puts("Base URL : #{Client.base_url(client)}")
IO.puts("Locality : #{Client.locality(client)} (local?: #{Client.local?(client)})")

case Client.health(client) do
  {:ok, health} ->
    IO.puts("Health   : #{inspect(health)}")

  {:error, error} ->
    IO.puts(:stderr, """
    Could not reach llama-server at #{url}: #{Exception.message(error)}

    Start a real local llama-server first:
      Linux / WSL:
        llama-server -m /path/to/model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja

      Windows (PowerShell):
        winget install ggml.llamacpp
        llama-server.exe -m C:\\models\\model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
    """)

    System.halt(1)
end

case Client.props(client) do
  {:ok, props} ->
    IO.puts("Build    : #{Map.get(props, "build_info", "unknown")}")
    IO.puts("Model    : #{Map.get(props, "model_path", "unknown")}")
    IO.puts("Slots    : #{Map.get(props, "total_slots", "unknown")}")

  {:error, error} ->
    IO.puts("Props    : unavailable (#{Exception.message(error)})")
end

case Client.models(client) do
  {:ok, %{"data" => models}} when is_list(models) ->
    ids = Enum.map(models, &Map.get(&1, "id", "unknown"))
    IO.puts("Models   : #{Enum.join(ids, ", ")}")

  {:ok, other} ->
    IO.puts("Models   : #{inspect(other)}")

  {:error, error} ->
    IO.puts(:stderr, "Failed to query /v1/models: #{Exception.message(error)}")
    System.halt(1)
end

IO.puts("\nPreflight passed.")
