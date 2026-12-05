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

  test "surfaces inline error frames and malformed JSON" do
    assert {[{:error, %Error{type: :stream}}], ""} =
             SSE.parse_chunk("", "data: {\"error\":{\"message\":\"context exceeded\"}}\n\n")

    assert {[{:error, %Error{type: :decode}}], ""} =
             SSE.parse_chunk("", "data: {not-json\n\n")
  end

  test "flushes trailing frame without double newline" do
    assert [{:data, %{"ok" => true}}] = SSE.flush("data: {\"ok\":true}")
    assert [] = SSE.flush("")
  end
end
