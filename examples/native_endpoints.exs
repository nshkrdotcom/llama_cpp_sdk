# Real Live Native llama-server Endpoints Example
#
# Exercises /props, /slots, /tokenize, /detokenize, /apply-template, and /completion.
# Requires a running llama-server (see examples/preflight.exs).
# Run with:
#   mix run examples/native_endpoints.exs

alias LlamaCppSdk.Client

url = System.get_env("LLAMA_SERVER_URL") || "http://127.0.0.1:8080"
api_key = System.get_env("LLAMA_API_KEY")
client = Client.new(base_url: url, api_key: api_key)

IO.puts("== Tokenize & Detokenize ==")
{:ok, %{"tokens" => tokens}} = Client.tokenize(client, %{content: "Hello BEAM world!"})
IO.puts("Tokens      : #{inspect(tokens)}")

{:ok, %{"content" => roundtrip}} = Client.detokenize(client, %{tokens: tokens})
IO.puts("Roundtrip   : #{inspect(roundtrip)}")

IO.puts("\n== Apply Chat Template ==")

{:ok, %{"prompt" => rendered}} =
  Client.apply_template(client, %{
    messages: [%{role: "user", content: "Hello!"}]
  })

IO.puts("Rendered    : #{inspect(String.slice(rendered, 0, 120))}")

IO.puts("\n== Native /completion with GBNF Grammar ==")

{:ok, completion} =
  Client.completion(client, %{
    prompt: "Answer with a single color (red, green, or blue): ",
    grammar: ~s(root ::= "red" | "green" | "blue"),
    n_predict: 8,
    temperature: 0.0
  })

IO.puts("Completion  : #{inspect(String.trim(Map.get(completion, "content", "")))}")

IO.puts("\n== Active Slots ==")
{:ok, slots} = Client.slots(client)
IO.puts("Slots count : #{length(slots)}")
