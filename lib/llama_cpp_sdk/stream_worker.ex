defmodule LlamaCppSdk.StreamWorker do
  @moduledoc false

  alias LlamaCppSdk.{Error, SSE}

  @type completion_contract ::
          :done_sentinel
          | :anthropic_message_stop
          | :openai_responses
          | :native_stop

  @type open_opts :: [
          contract: completion_contract(),
          receive_timeout: pos_integer(),
          attach_timeout: pos_integer(),
          decode_error_body: (term() -> term()),
          execute_request: (Req.Request.t(), keyword() ->
                              {:ok, Req.Response.t()} | {:error, Error.t()})
        ]

  @state_key :llama_cpp_sdk_stream_worker_state
  @shutdown_grace_ms 500

  @spec open(Req.Request.t(), String.t(), binary(), open_opts()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def open(%Req.Request{} = req, url, body, opts) when is_binary(url) and is_binary(body) do
    opener = self()
    stream_ref = make_ref()
    contract = Keyword.fetch!(opts, :contract)
    receive_timeout = Keyword.fetch!(opts, :receive_timeout)
    attach_timeout = Keyword.fetch!(opts, :attach_timeout)
    decode_error_body = Keyword.fetch!(opts, :decode_error_body)
    execute_request = Keyword.fetch!(opts, :execute_request)

    {worker_pid, opener_mon} =
      spawn_monitor(fn ->
        run_worker(%{
          req: req,
          url: url,
          body: body,
          opener: opener,
          stream_ref: stream_ref,
          contract: contract,
          attach_timeout: attach_timeout,
          decode_error_body: decode_error_body,
          execute_request: execute_request
        })
      end)

    await_handshake(worker_pid, opener_mon, stream_ref, receive_timeout)
  end

  defp await_handshake(worker_pid, opener_mon, stream_ref, receive_timeout) do
    handshake_timeout = receive_timeout + 5_000

    receive do
      {^stream_ref, :ready} ->
        Process.demonitor(opener_mon, [:flush])
        {:ok, build_stream(worker_pid, stream_ref, receive_timeout)}

      {^stream_ref, {:error, %Error{} = error}} ->
        Process.demonitor(opener_mon, [:flush])
        {:error, error}

      {:DOWN, ^opener_mon, :process, ^worker_pid, reason} ->
        {:error, Error.connection(reason)}
    after
      handshake_timeout ->
        stop_worker(worker_pid, opener_mon)
        flush_messages(stream_ref)
        {:error, Error.connection(:timeout)}
    end
  end

  defp build_stream(worker_pid, stream_ref, receive_timeout) do
    claimed = :atomics.new(1, signed: false)

    Stream.resource(
      fn -> attach_consumer(worker_pid, stream_ref, receive_timeout, claimed) end,
      fn state -> next_event(state, receive_timeout) end,
      fn state -> close_consumer(state) end
    )
  end

  defp attach_consumer(worker_pid, stream_ref, receive_timeout, claimed) do
    case :atomics.compare_exchange(claimed, 1, 0, 1) do
      :ok ->
        do_attach_consumer(worker_pid, stream_ref, receive_timeout)

      _already_claimed ->
        raise stream_attach_error(:already_attached)
    end
  end

  defp do_attach_consumer(worker_pid, stream_ref, receive_timeout) do
    mon_ref = Process.monitor(worker_pid)
    attach_ref = make_ref()
    send(worker_pid, {stream_ref, {:attach, self(), attach_ref}})

    receive do
      {^attach_ref, :attached} ->
        {worker_pid, stream_ref, mon_ref, :open}

      {^attach_ref, {:error, reason}} ->
        Process.demonitor(mon_ref, [:flush])
        raise stream_attach_error(reason)

      {:DOWN, ^mon_ref, :process, ^worker_pid, reason} ->
        raise stream_attach_error(reason)
    after
      receive_timeout ->
        Process.demonitor(mon_ref, [:flush])

        raise Error.exception(
                type: :stream,
                reason: :timeout,
                message: "Timed out attaching to llama-server stream"
              )
    end
  end

  defp next_event({_worker_pid, _stream_ref, _mon_ref, :closed} = state, _receive_timeout) do
    {:halt, state}
  end

  defp next_event({worker_pid, stream_ref, mon_ref, :open} = state, receive_timeout) do
    send(worker_pid, {stream_ref, :demand})

    receive do
      {^stream_ref, {:event, event}} ->
        {[event], state}

      {^stream_ref, {:terminal_event, event}} ->
        {[event], {worker_pid, stream_ref, mon_ref, :closed}}

      {^stream_ref, :eof} ->
        {:halt, {worker_pid, stream_ref, mon_ref, :closed}}

      {^stream_ref, {:error, %Error{} = error}} ->
        raise error

      {:DOWN, ^mon_ref, :process, ^worker_pid, :normal} ->
        raise Error.exception(
                type: :stream,
                reason: :incomplete_stream,
                message: "llama-server stream worker exited before completing stream"
              )

      {:DOWN, ^mon_ref, :process, ^worker_pid, reason} ->
        raise Error.connection(reason)
    after
      receive_timeout ->
        raise Error.exception(
                type: :stream,
                reason: :timeout,
                message: "Timed out waiting for llama-server stream frame"
              )
    end
  end

  defp close_consumer({worker_pid, stream_ref, mon_ref, _status}) do
    stop_worker(worker_pid, mon_ref)
    flush_messages(stream_ref)
    :ok
  end

  defp stop_worker(worker_pid, existing_mon) do
    cleanup_mon = Process.monitor(worker_pid)
    Process.exit(worker_pid, :shutdown)

    receive do
      {:DOWN, ^cleanup_mon, :process, ^worker_pid, _reason} ->
        :ok
    after
      @shutdown_grace_ms ->
        Process.exit(worker_pid, :kill)

        receive do
          {:DOWN, ^cleanup_mon, :process, ^worker_pid, _reason} -> :ok
        end
    end

    Process.demonitor(existing_mon, [:flush])
  end

  defp flush_messages(stream_ref) do
    receive do
      {^stream_ref, _msg} -> flush_messages(stream_ref)
    after
      0 -> :ok
    end
  end

  defp stream_attach_error(:attach_timeout) do
    Error.exception(
      type: :stream,
      reason: :attach_timeout,
      message: "llama-server stream attach deadline expired before enumeration began"
    )
  end

  defp stream_attach_error(:already_attached) do
    Error.exception(
      type: :stream,
      reason: :already_attached,
      message: "llama-server stream is already attached to another consumer"
    )
  end

  defp stream_attach_error(reason) when reason in [:noproc, :normal, :shutdown] do
    Error.exception(
      type: :stream,
      reason: :stream_closed,
      message: "llama-server stream is already closed or expired"
    )
  end

  defp stream_attach_error(reason) do
    Error.connection(reason)
  end

  # ============================================================================
  # Worker Process Implementation
  # ============================================================================

  defp run_worker(config) do
    put_state(%{
      config: config,
      notified?: false,
      consumer_pid: nil,
      consumer_mon: nil,
      buffer: "",
      error_body: "",
      completed?: false,
      halted?: false
    })

    result =
      config.execute_request.(config.req,
        method: :post,
        url: config.url,
        body: config.body,
        headers: [
          {"content-type", "application/json"},
          {"accept", "text/event-stream"}
        ],
        decode_body: false,
        into: fn {:data, chunk}, {req_acc, resp_acc} ->
          handle_chunk(chunk, resp_acc.status, req_acc, resp_acc)
        end
      )

    finalize_worker(result)
  end

  defp handle_chunk(chunk, status, req_acc, resp_acc) when status in 200..299 do
    ensure_ready_and_attached!()
    state = get_state()

    if state.halted? do
      {:halt, {req_acc, resp_acc}}
    else
      {events, remaining} = SSE.parse_chunk(state.buffer, chunk)
      put_state(%{state | buffer: remaining})
      process_parsed_events(events)

      if get_state().halted? do
        {:halt, {req_acc, resp_acc}}
      else
        {:cont, {req_acc, resp_acc}}
      end
    end
  end

  defp handle_chunk(chunk, _status, req_acc, resp_acc) do
    state = get_state()
    put_state(%{state | error_body: state.error_body <> chunk})
    {:cont, {req_acc, resp_acc}}
  end

  defp finalize_worker({:ok, %{status: status}}) when status in 200..299 do
    state = get_state()

    if state.halted? do
      :ok
    else
      ensure_ready_and_attached!()
      flush_and_complete!()
    end
  end

  defp finalize_worker({:ok, %{status: status, body: body}}) do
    state = get_state()
    raw_body = if(state.error_body != "", do: state.error_body, else: body)
    error = Error.http(status, state.config.decode_error_body.(raw_body))
    send_terminal_error(error)
  end

  defp finalize_worker({:error, %Error{} = error}) do
    send_terminal_error(error)
  end

  defp send_terminal_error(%Error{} = error) do
    state = get_state()

    cond do
      state.halted? ->
        :ok

      not state.notified? ->
        send(state.config.opener, {state.config.stream_ref, {:error, error}})
        put_state(%{state | notified?: true, halted?: true})

      true ->
        ensure_attached!()
        deliver({:error, error})
        put_state(%{get_state() | halted?: true})
    end
  end

  defp flush_and_complete! do
    state = get_state()
    flushed = SSE.flush(state.buffer)
    put_state(%{state | buffer: ""})
    process_parsed_events(flushed)

    final_state = get_state()

    cond do
      final_state.halted? ->
        :ok

      final_state.completed? ->
        deliver(:eof)
        put_state(%{get_state() | halted?: true})

      true ->
        error = incomplete_stream_error(final_state.config.contract)
        deliver({:error, error})
        put_state(%{get_state() | halted?: true})
    end
  end

  defp process_parsed_events([]), do: :ok

  defp process_parsed_events([event | rest]) do
    if get_state().halted? do
      :ok
    else
      handle_parsed_event(event)
      process_parsed_events(rest)
    end
  end

  defp handle_parsed_event({:data, payload}) do
    state = get_state()

    if terminal_event?(state.config.contract, payload) do
      deliver({:terminal_event, payload})
      put_state(%{get_state() | completed?: true, halted?: true})
    else
      deliver({:event, payload})
    end
  end

  defp handle_parsed_event(:done) do
    state = get_state()

    cond do
      state.config.contract == :done_sentinel ->
        deliver(:eof)
        put_state(%{get_state() | completed?: true, halted?: true})

      state.completed? ->
        deliver(:eof)
        put_state(%{get_state() | halted?: true})

      true ->
        :ok
    end
  end

  defp handle_parsed_event({:error, %Error{} = error}) do
    deliver({:error, error})
    put_state(%{get_state() | halted?: true})
  end

  defp terminal_event?(:anthropic_message_stop, %{"event" => "message_stop"}), do: true
  defp terminal_event?(:anthropic_message_stop, %{"type" => "message_stop"}), do: true

  defp terminal_event?(:openai_responses, %{"event" => event})
       when event in ["response.completed", "response.incomplete"],
       do: true

  defp terminal_event?(:openai_responses, %{"type" => type})
       when type in ["response.completed", "response.incomplete"],
       do: true

  defp terminal_event?(:native_stop, %{"stop" => true}), do: true
  defp terminal_event?(_contract, _payload), do: false

  defp incomplete_stream_error(contract) do
    Error.exception(
      type: :stream,
      reason: :incomplete_stream,
      message: "llama-server stream ended before terminal marker (#{contract_marker(contract)})"
    )
  end

  defp contract_marker(:done_sentinel), do: "data: [DONE]"
  defp contract_marker(:anthropic_message_stop), do: "message_stop"
  defp contract_marker(:openai_responses), do: "response.completed or response.incomplete"
  defp contract_marker(:native_stop), do: "stop: true"

  defp ensure_ready_and_attached! do
    state = get_state()

    if not state.notified? do
      send(state.config.opener, {state.config.stream_ref, :ready})
      put_state(%{state | notified?: true})
    end

    ensure_attached!()
  end

  defp ensure_attached! do
    state = get_state()

    if is_pid(state.consumer_pid) do
      :ok
    else
      opener = state.config.opener
      stream_ref = state.config.stream_ref
      attach_timeout = state.config.attach_timeout
      opener_mon = Process.monitor(opener)

      receive do
        {^stream_ref, {:attach, consumer_pid, attach_ref}} ->
          Process.demonitor(opener_mon, [:flush])
          consumer_mon = Process.monitor(consumer_pid)
          send(consumer_pid, {attach_ref, :attached})
          put_state(%{state | consumer_pid: consumer_pid, consumer_mon: consumer_mon})

        {:DOWN, ^opener_mon, :process, ^opener, _reason} ->
          exit(:normal)
      after
        attach_timeout ->
          Process.demonitor(opener_mon, [:flush])
          exit(:attach_timeout)
      end
    end
  end

  defp deliver(message) do
    %{
      config: %{stream_ref: stream_ref},
      consumer_pid: consumer_pid,
      consumer_mon: consumer_mon
    } = get_state()

    receive do
      {^stream_ref, :demand} ->
        send(consumer_pid, {stream_ref, message})
        :ok

      {^stream_ref, {:attach, other_pid, attach_ref}} ->
        send(other_pid, {attach_ref, {:error, :already_attached}})
        deliver(message)

      {:DOWN, ^consumer_mon, :process, ^consumer_pid, _reason} ->
        exit(:normal)
    end
  end

  defp get_state, do: Process.get(@state_key)
  defp put_state(state), do: Process.put(@state_key, state)
end
