# Real Live Structured Output Example (JSON Schema & GBNF Grammar)
#
# Requires a running llama-server (see examples/preflight.exs).
# Run with:
#   mix run examples/structured_output.exs

alias LlamaCppSdk.Client

url = System.get_env("LLAMA_SERVER_URL") || "http://127.0.0.1:8080"
api_key = System.get_env("LLAMA_API_KEY")
model = System.get_env("LLAMA_MODEL") || "local"
client = Client.new(base_url: url, api_key: api_key)

IO.puts("== 1. JSON Schema Constrained Output ==")

schema = %{
  "type" => "object",
  "properties" => %{
    "language" => %{"type" => "string"},
    "vm" => %{"type" => "string"}
  },
  "required" => ["language", "vm"],
  "additionalProperties" => false
}

{:ok, schema_resp} =
  Client.chat(client, %{
    model: model,
    messages: [
      %{role: "user", content: "Return JSON describing Elixir and its BEAM VM."}
    ],
    response_format: Client.json_schema_format("runtime_info", schema),
    max_tokens: 128,
    temperature: 0.0,
    reasoning_effort: "none"
  })

raw_json = get_in(schema_resp, ["choices", Access.at(0), "message", "content"]) || ""
decoded = Jason.decode!(raw_json)
IO.puts("Decoded JSON: #{inspect(decoded)}")

IO.puts("\n== 2. Deterministic GBNF Grammar Output ==")

{:ok, grammar_resp} =
  Client.chat(client, %{
    model: model,
    messages: [
      %{role: "user", content: "Is Elixir a functional language? Answer yes or no."}
    ],
    grammar: ~s(root ::= "yes" | "no"),
    max_tokens: 16,
    temperature: 0.0,
    reasoning_effort: "none"
  })

answer = get_in(grammar_resp, ["choices", Access.at(0), "message", "content"]) || ""
IO.puts("GBNF Answer : #{inspect(String.trim(answer))}")
