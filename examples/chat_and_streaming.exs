# Real Live Chat & SSE Streaming Example
#
# Requires a running llama-server (see examples/preflight.exs).
# Run with:
#   mix run examples/chat_and_streaming.exs

alias LlamaCppSdk.Client

url = System.get_env("LLAMA_SERVER_URL") || "http://127.0.0.1:8080"
api_key = System.get_env("LLAMA_API_KEY")
model = System.get_env("LLAMA_MODEL") || "local"
client = Client.new(base_url: url, api_key: api_key)

IO.puts("== Non-Streaming Chat (#{Client.base_url(client)}) ==")

{:ok, response} =
  Client.chat(client, %{
    model: model,
    messages: [
      %{role: "system", content: "Answer briefly."},
      %{role: "user", content: "Reply with a short greeting."}
    ],
    max_tokens: 128,
    temperature: 0.2,
    reasoning_effort: "none"
  })

content = get_in(response, ["choices", Access.at(0), "message", "content"]) || ""
IO.puts("Reply   : #{String.trim(content)}")
IO.puts("Usage   : #{inspect(Map.get(response, "usage"))}")

IO.puts("\n== SSE Streaming Chat ==")

{:ok, stream} =
  Client.chat(client, %{
    model: model,
    messages: [%{role: "user", content: "Count from 1 to 5 separated by commas."}],
    max_tokens: 128,
    temperature: 0.0,
    reasoning_effort: "none",
    stream: true
  })

streamed =
  Enum.map_join(stream, fn chunk ->
    delta = get_in(chunk, ["choices", Access.at(0), "delta", "content"]) || ""
    IO.write(delta)
    delta
  end)

IO.puts("\n\nStreamed #{byte_size(streamed)} bytes.")
