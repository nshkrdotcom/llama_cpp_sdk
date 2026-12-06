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
      {:ok, decoded} when is_map(decoded) ->
        classify_decoded_map(decoded, event_name)

      {:ok, other} when event_name == "error" ->
        {:error, Error.exception(type: :stream, body: other, reason: other)}

      {:ok, other} ->
        {:data, %{"data" => other}}

      {:error, _reason} when event_name == "error" ->
        {:error, Error.exception(type: :stream, body: payload, reason: payload)}

      {:error, reason} ->
        {:error, Error.decode(reason, payload)}
    end
  end

  defp classify_decoded_map(%{"error" => error_reason} = decoded, _event_name) do
    {:error, Error.exception(type: :stream, body: decoded, reason: error_reason)}
  end

  defp classify_decoded_map(decoded, "error") do
    {:error, Error.exception(type: :stream, body: decoded, reason: decoded)}
  end

  defp classify_decoded_map(%{"type" => "error"} = decoded, _event_name) do
    {:error, Error.exception(type: :stream, body: decoded, reason: decoded)}
  end

  defp classify_decoded_map(decoded, "response.failed") do
    reason = extract_response_error(decoded)
    {:error, Error.exception(type: :stream, body: decoded, reason: reason)}
  end

  defp classify_decoded_map(%{"type" => "response.failed"} = decoded, _event_name) do
    reason = extract_response_error(decoded)
    {:error, Error.exception(type: :stream, body: decoded, reason: reason)}
  end

  defp classify_decoded_map(decoded, event_name) do
    enriched =
      if is_binary(event_name) and event_name != "" and not Map.has_key?(decoded, "event") do
        Map.put(decoded, "event", event_name)
      else
        decoded
      end

    {:data, enriched}
  end

  defp extract_response_error(%{"response" => %{"error" => error}}) when not is_nil(error),
    do: error

  defp extract_response_error(decoded), do: decoded
end
