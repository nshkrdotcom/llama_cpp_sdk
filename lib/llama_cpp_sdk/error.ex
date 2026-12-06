defmodule LlamaCppSdk.Error do
  @moduledoc """
  Structured error returned by `LlamaCppSdk.Client` operations.
  """

  @type error_type :: :http | :connection | :request | :decode | :stream

  @type t :: %__MODULE__{
          type: error_type(),
          status: non_neg_integer() | nil,
          message: String.t(),
          body: term(),
          reason: term()
        }

  defexception [:type, :status, :message, :body, :reason]

  @impl Exception
  def exception(opts) when is_list(opts) do
    type = Keyword.get(opts, :type, :request)
    status = Keyword.get(opts, :status)
    body = Keyword.get(opts, :body)
    reason = Keyword.get(opts, :reason)
    message = Keyword.get(opts, :message) || default_message(type, status, body, reason)

    %__MODULE__{
      type: type,
      status: status,
      message: message,
      body: body,
      reason: reason
    }
  end

  @doc """
  Builds an HTTP status error from a non-2xx `llama-server` response.
  """
  @spec http(non_neg_integer(), term()) :: t()
  def http(status, body) when is_integer(status) do
    exception(type: :http, status: status, body: body)
  end

  @doc """
  Builds a connection/transport error.
  """
  @spec connection(term()) :: t()
  def connection(reason) do
    exception(type: :connection, reason: reason)
  end

  @doc """
  Builds a request validation or encoding error.
  """
  @spec request(String.t(), term()) :: t()
  def request(message, reason \\ nil) when is_binary(message) do
    exception(type: :request, message: message, reason: reason)
  end

  @doc """
  Builds a JSON or SSE decode error.
  """
  @spec decode(term(), term()) :: t()
  def decode(reason, body \\ nil) do
    exception(type: :decode, reason: reason, body: body)
  end

  defp default_message(:http, status, %{"error" => %{"message" => msg}}, _reason)
       when is_binary(msg) and msg != "" do
    "llama-server HTTP #{status}: #{msg}"
  end

  defp default_message(:http, status, %{"error" => msg}, _reason)
       when is_binary(msg) and msg != "" do
    "llama-server HTTP #{status}: #{msg}"
  end

  defp default_message(:http, status, body, _reason) when is_binary(body) and body != "" do
    "llama-server HTTP #{status}: #{String.trim(body)}"
  end

  defp default_message(:http, status, _body, _reason) do
    "llama-server HTTP #{status}"
  end

  defp default_message(:connection, _status, _body, reason) do
    "llama-server connection error: #{format_reason(reason)}"
  end

  defp default_message(:decode, _status, _body, reason) do
    "llama-server response decode error: #{format_reason(reason)}"
  end

  defp default_message(:stream, _status, _body, %{"message" => msg})
       when is_binary(msg) and msg != "" do
    "llama-server stream error: #{msg}"
  end

  defp default_message(:stream, _status, _body, reason) do
    "llama-server stream error: #{format_reason(reason)}"
  end

  defp default_message(_type, _status, _body, reason) do
    "llama-server request error: #{format_reason(reason)}"
  end

  defp format_reason(%{__exception__: true} = exception), do: Exception.message(exception)
  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason), do: inspect(reason)
end
