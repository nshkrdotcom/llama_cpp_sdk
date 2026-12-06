defmodule LlamaCppSdk.SSETest do
  use ExUnit.Case, async: true

  alias LlamaCppSdk.{Error, SSE}

  test "parses complete and partial SSE frames across chunks" do
    chunk1 = "data: {\"choices\":[{\"delta\":{\"content\":\"Hel"
    chunk2 = "lo\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\" world\"}}]}\r\n\r\n"

    assert {[], buffer} = SSE.parse_chunk("", chunk1)
    assert {[event1, event2], ""} = SSE.parse_chunk(buffer, chunk2)

    assert {:data, %{"choices" => [%{"delta" => %{"content" => "Hello"}}]}} = event1
    assert {:data, %{"choices" => [%{"delta" => %{"content" => " world"}}]}} = event2
  end

  test "recognizes [DONE] sentinel, comments, and event names" do
    payload =
      ": keep-alive\n\n" <>
        "event: content_block_delta\n" <>
        ~s(data: {"delta":{"text":"hi"}}\n\n) <>
        "data: [DONE]\n\n"

    assert {[event, :done], ""} = SSE.parse_chunk("", payload)

    assert {:data, %{"event" => "content_block_delta", "delta" => %{"text" => "hi"}}} = event
  end

  test "surfaces inline error frames, Anthropic/Responses failure events, and malformed JSON" do
    assert {[{:error, %Error{type: :stream} = oai_err}], ""} =
             SSE.parse_chunk("", "data: {\"error\":{\"message\":\"context exceeded\"}}\n\n")

    assert Exception.message(oai_err) =~ "context exceeded"

    anthropic_err_sse =
      "event: error\n" <>
        ~s(data: {"code":500,"message":"slot failed","type":"server_error"}\n\n)

    assert {[{:error, %Error{type: :stream} = anthropic_err}], ""} =
             SSE.parse_chunk("", anthropic_err_sse)

    assert Exception.message(anthropic_err) =~ "slot failed"

    responses_failed_sse =
      "event: response.failed\n" <>
        ~s(data: {"type":"response.failed","response":{"error":{"message":"generation failed"}}}\n\n)

    assert {[{:error, %Error{type: :stream} = resp_err}], ""} =
             SSE.parse_chunk("", responses_failed_sse)

    assert Exception.message(resp_err) =~ "generation failed"

    assert {[{:error, %Error{type: :decode}}], ""} =
             SSE.parse_chunk("", "data: {not-json\n\n")
  end

  test "flushes trailing frame without double newline" do
    assert [{:data, %{"ok" => true}}] = SSE.flush("data: {\"ok\":true}")
    assert [] = SSE.flush("")
  end
end
