defmodule LlamaCppSdk.SSE do
  @moduledoc """
  Incremental Server-Sent Events (SSE) parser for `llama-server` streaming routes.
  """

  alias LlamaCppSdk.Error

  @type parsed_event :: {:data, map()} | :done | {:error, Error.t()}

  @doc """
  Consumes an incoming binary chunk together with any trailing buffered bytes,
  returning `{events, remaining_buffer}`.
  """
  @spec parse_chunk(binary(), binary()) :: {[parsed_event()], binary()}
  def parse_chunk(buffer, chunk) when is_binary(buffer) and is_binary(chunk) do
    normalized = String.replace(buffer <> chunk, "\r\n", "\n")
    extract_frames(normalized, [])
  end

  @doc """
  Flushes any remaining buffered SSE frame at end-of-stream.
  """
  @spec flush(binary()) :: [parsed_event()]
  def flush(""), do: []

  def flush(buffer) when is_binary(buffer) do
    case decode_frame(String.trim(buffer)) do
      nil -> []
      event -> [event]
    end
  end

  defp extract_frames(data, acc) do
    case :binary.split(data, "\n\n") do
      [frame, rest] ->
        next_acc =
          case decode_frame(frame) do
            nil -> acc
            event -> [event | acc]
          end

        extract_frames(rest, next_acc)

      [remaining] ->
        {Enum.reverse(acc), remaining}
    end
  end

  defp decode_frame(""), do: nil

  defp decode_frame(frame) do
    {event_name, data_lines} =
      frame
      |> String.split("\n")
      |> Enum.reduce({nil, []}, fn line, {ev, lines} ->
        parse_line(line, ev, lines)
      end)

    case Enum.reverse(data_lines) do
      [] ->
        nil

      lines ->
        payload = Enum.join(lines, "\n") |> String.trim()
        decode_payload(payload, event_name)
    end
  end

  defp parse_line("", ev, lines), do: {ev, lines}
  defp parse_line(":" <> _comment, ev, lines), do: {ev, lines}
  defp parse_line("event:" <> rest, _ev, lines), do: {String.trim(rest), lines}
  defp parse_line("data: " <> rest, ev, lines), do: {ev, [rest | lines]}
  defp parse_line("data:" <> rest, ev, lines), do: {ev, [rest | lines]}
  defp parse_line(_other, ev, lines), do: {ev, lines}

  defp decode_payload("", _event_name), do: nil
  defp decode_payload("[DONE]", _event_name), do: :done

  defp decode_payload(payload, event_name) do
    case Jason.decode(payload) do
      {:ok, %{"error" => _} = error_body} ->
        {:error, Error.exception(type: :stream, body: error_body, reason: error_body["error"])}

      {:ok, decoded} when is_map(decoded) ->
        decoded =
          if is_binary(event_name) and event_name != "" and not Map.has_key?(decoded, "event") do
            Map.put(decoded, "event", event_name)
          else
            decoded
          end

        {:data, decoded}

      {:ok, other} ->
        {:data, %{"data" => other}}

      {:error, reason} ->
        {:error, Error.decode(reason, payload)}
    end
  end
end
