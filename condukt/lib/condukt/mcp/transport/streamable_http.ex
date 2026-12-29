defmodule Condukt.MCP.Transport.StreamableHttp do
  @moduledoc false

  use GenServer

  alias Condukt.MCP.{Auth, HttpHeaders, JSONRPC, SSE}

  @max_body 16 * 1024 * 1024
  @max_error_body 8 * 1024
  @reserved ~w(accept content-type mcp-session-id last-event-id mcp-protocol-version mcp-method mcp-name)

  defstruct [
    :owner,
    :url,
    :static_headers,
    :http_request,
    :session_id,
    :request_timeout,
    stateless: false,
    requests: %{}
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, timeout: opts[:server].init_timeout)
  def send_message(pid, envelope, headers \\ []), do: GenServer.call(pid, {:send, envelope, headers})
  def cancel_request(pid, id), do: GenServer.cast(pid, {:cancel, id})
  def close(pid), do: GenServer.cast(pid, :stop)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    server = Keyword.fetch!(opts, :server)
    {:streamable_http, transport_opts} = server.transport

    case Auth.resolve(server.auth, Keyword.take(opts, [:fetch_env, :token_request])) do
      {:ok, auth_headers, _} ->
        static = transport_opts |> Keyword.get(:headers, %{}) |> normalize_headers()
        static = if auth_headers == [], do: static, else: Enum.reject(static, &(elem(&1, 0) == "authorization"))

        {:ok,
         %__MODULE__{
           owner: Keyword.fetch!(opts, :owner),
           url: Keyword.fetch!(transport_opts, :url),
           static_headers: static ++ auth_headers,
           request_timeout: server.request_timeout,
           http_request: Keyword.get(opts, :http_request)
         }}

      {:error, _reason} ->
        {:stop, :auth_failed}
    end
  end

  @impl true
  def handle_call({:send, envelope, extra}, _from, state) do
    stateless = get_in(envelope, ["params", "_meta", "io.modelcontextprotocol/protocolVersion"]) == "2026-07-28"
    state = %{state | stateless: stateless, session_id: if(!stateless, do: state.session_id)}

    case request_headers(state, envelope, extra) do
      {:ok, headers} ->
        parent = self()
        ref = make_ref()
        {:ok, pid} = Task.start_link(fn -> request(parent, ref, state, envelope, headers) end)
        # Requests are governed by the client's init/call deadline. Notifications
        # have no pending caller, so give their worker a finite lifetime here.
        timer = if is_nil(envelope["id"]), do: Process.send_after(self(), {:http_expired, ref}, state.request_timeout)
        entry = %{pid: pid, id: envelope["id"], stateless: stateless, timer: timer}
        {:reply, :ok, %{state | requests: Map.put(state.requests, ref, entry)}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_cast({:cancel, id}, state) do
    requests =
      Enum.reduce(state.requests, state.requests, fn
        {ref, %{id: ^id, pid: pid, timer: timer}}, requests ->
          if timer, do: Process.cancel_timer(timer)
          Process.exit(pid, :kill)
          Map.delete(requests, ref)

        _, requests ->
          requests
      end)

    {:noreply, %{state | requests: requests}}
  end

  def handle_cast(:stop, state), do: {:stop, :normal, state}

  @impl true
  def handle_info({:http_expired, ref}, state) do
    case state.requests[ref] do
      nil ->
        {:noreply, state}

      %{pid: pid} ->
        Process.exit(pid, :kill)
        handle_info({:http_done, ref, {:error, :request_timeout}}, state)
    end
  end

  def handle_info({:http_headers, ref, headers}, state) do
    case state.requests[ref] do
      %{stateless: false} when not state.stateless ->
        {:noreply, %{state | session_id: header_value(headers, "mcp-session-id") || state.session_id}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:http_message, ref, message}, state) do
    if Map.has_key?(state.requests, ref), do: send(state.owner, {:mcp_message, message})
    {:noreply, state}
  end

  def handle_info({:http_done, ref, result}, state) do
    case Map.pop(state.requests, ref) do
      {nil, _} ->
        {:noreply, state}

      {entry, requests} ->
        if entry.timer, do: Process.cancel_timer(entry.timer)

        if match?({:error, _}, result) and entry.id do
          {:error, reason} = result
          send(state.owner, {:mcp_request_error, entry.id, reason})
        end

        {:noreply, %{state | requests: requests}}
    end
  end

  def handle_info({:EXIT, pid, _}, %{owner: pid} = state), do: {:stop, :normal, state}

  def handle_info({:EXIT, pid, reason}, state) when reason != :normal do
    case Enum.find(state.requests, fn {_, entry} -> entry.pid == pid end) do
      {ref, _} -> handle_info({:http_done, ref, {:error, :http_worker_exited}}, state)
      nil -> {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    status
    |> Map.replace(:state, %{stateless: status.state.stateless})
    |> Map.replace(:message, :redacted)
    |> Map.replace(:log, [])
    |> Map.replace(:reason, :redacted)
  end

  @impl true
  def terminate(_, state) do
    Enum.each(state.requests, fn {_, entry} ->
      if entry.timer, do: Process.cancel_timer(entry.timer)
      Process.exit(entry.pid, :kill)
    end)
  end

  defp request_headers(state, envelope, extra) do
    base =
      if state.stateless do
        Enum.reject(state.static_headers, fn {key, _} -> key in @reserved or String.starts_with?(key, "mcp-param-") end)
      else
        state.static_headers
      end

    base = [{"accept", "application/json, text/event-stream"}, {"content-type", "application/json"} | base]

    if state.stateless do
      with {:ok, standard} <- HttpHeaders.standard(envelope["method"], envelope["params"]) do
        HttpHeaders.bounded(base ++ standard ++ extra)
      end
    else
      {:ok, if(state.session_id, do: [{"mcp-session-id", state.session_id} | base], else: base)}
    end
  end

  defp request(parent, ref, state, envelope, headers) do
    result =
      if state.http_request do
        case state.http_request.(state.url, envelope, headers) do
          {:ok, status, headers, body} -> buffered(parent, ref, envelope, status, normalize_headers(headers), body)
          {:error, _} -> {:error, :http_request_failed}
        end
      else
        stream(parent, ref, state.url, envelope, headers)
      end

    send(parent, {:http_done, ref, result})
  end

  defp stream(parent, ref, url, envelope, headers) do
    case Req.post(url,
           headers: headers,
           body: JSONRPC.encode!(envelope),
           retry: false,
           redirect: false,
           decode_body: false,
           into: :self,
           receive_timeout: :infinity
         ) do
      {:ok, response} ->
        headers = normalize_headers(response.headers)
        send(parent, {:http_headers, ref, headers})
        limit = response_limit(response.status)

        try do
          consume(%{
            response: response,
            parent: parent,
            ref: ref,
            envelope: envelope,
            headers: headers,
            limit: limit,
            body: "",
            sse: SSE.new(),
            bytes: 0,
            streaming: response.status in 200..299 and sse?(headers)
          })
        after
          Req.cancel_async_response(response)
        end

      {:error, _} ->
        {:error, :http_request_failed}
    end
  end

  defp consume(context) do
    receive do
      message ->
        case Req.parse_message(context.response, message) do
          {:ok, chunks} ->
            consume_chunks(chunks, context)

          {:error, _} ->
            {:error, :http_request_failed}

          :unknown ->
            consume(context)
        end
    end
  end

  defp consume_chunks([], context), do: consume(context)

  defp consume_chunks([{:data, chunk} | rest], context) do
    context = %{context | bytes: context.bytes + byte_size(chunk)}

    cond do
      context.bytes > context.limit ->
        {:error, :response_too_large}

      context.streaming ->
        {events, sse} = SSE.feed(context.sse, chunk)

        if forward_events(events, context.parent, context.ref, context.envelope["id"]) do
          :ok
        else
          consume_chunks(rest, %{context | sse: sse})
        end

      true ->
        consume_chunks(rest, %{context | body: context.body <> chunk})
    end
  end

  defp consume_chunks([:done | _], context) do
    if context.streaming do
      {events, _} = SSE.flush(context.sse)

      if forward_events(events, context.parent, context.ref, context.envelope["id"]),
        do: :ok,
        else: {:error, :response_stream_closed}
    else
      buffered(context.parent, context.ref, context.envelope, context.response.status, context.headers, context.body)
    end
  end

  defp consume_chunks([_ | rest], context), do: consume_chunks(rest, context)

  defp buffered(parent, ref, envelope, status, headers, body) do
    send(parent, {:http_headers, ref, headers})
    stateless = get_in(envelope, ["params", "_meta", "io.modelcontextprotocol/protocolVersion"]) == "2026-07-28"
    limit = response_limit(status)

    cond do
      is_binary(body) and byte_size(body) > limit ->
        {:error, :response_too_large}

      status == 202 and is_nil(envelope["id"]) ->
        :ok

      status in 200..299 and sse?(headers) ->
        {events, sse} = SSE.feed(SSE.new(), body)
        {tail, _} = SSE.flush(sse)
        if forward_events(events ++ tail, parent, ref, envelope["id"]), do: :ok, else: {:error, :response_stream_closed}

      true ->
        json_response(parent, ref, envelope, status, body, stateless)
    end
  end

  defp json_response(parent, ref, envelope, status, body, _) when status in 200..299,
    do: forward_json(body, parent, ref, envelope["id"], false)

  defp json_response(parent, ref, %{"method" => "initialize"} = envelope, 400, body, _),
    do: forward_json(body, parent, ref, envelope["id"], true)

  defp json_response(parent, ref, %{"method" => "server/discover"} = envelope, 400, body, true) do
    case forward_json(body, parent, ref, envelope["id"], true) do
      :ok ->
        :ok

      {:error, :invalid_http_response} ->
        if jsonrpc_object?(body), do: {:error, :invalid_http_response}, else: {:error, {:http_status, 400}}
    end
  end

  defp json_response(parent, ref, envelope, status, body, true) when status in 400..499 and status not in [401, 403],
    do: forward_json(body, parent, ref, envelope["id"], true)

  defp json_response(_, _, _, status, _, _), do: {:error, {:http_status, status}}

  defp response_limit(status) when status >= 400, do: @max_error_body
  defp response_limit(_), do: @max_body

  defp forward_json(body, parent, ref, id, error_only) do
    decoded = if is_binary(body), do: JSON.decode(body), else: {:ok, body}

    with {:ok, value} <- decoded,
         {:response, ^id, result} = classified <- JSONRPC.classify(value),
         true <- not error_only or valid_error?(result) do
      send(parent, {:http_message, ref, classified})
      :ok
    else
      _ -> {:error, :invalid_http_response}
    end
  end

  defp jsonrpc_object?(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{"jsonrpc" => _}} -> true
      _ -> false
    end
  end

  defp jsonrpc_object?(%{"jsonrpc" => _}), do: true
  defp jsonrpc_object?(_), do: false

  defp valid_error?({:error, %{"code" => code, "message" => message}}), do: is_integer(code) and is_binary(message)
  defp valid_error?(_), do: false

  defp forward_events(events, parent, ref, id) do
    Enum.reduce(events, false, fn event, answered ->
      forward_event(event, parent, ref, id) or answered
    end)
  end

  defp forward_event(%{event: event, data: data}, parent, ref, id) when event in [nil, "", "message"] do
    case JSONRPC.decode_and_classify(data) do
      {:response, ^id, _} = message ->
        send(parent, {:http_message, ref, message})
        true

      {:notification, _, _} = message ->
        send(parent, {:http_message, ref, message})
        false

      {:request, _, _, _} = message ->
        send(parent, {:http_message, ref, message})
        false

      _ ->
        false
    end
  end

  defp forward_event(_, _, _, _), do: false

  defp normalize_headers(headers) do
    Enum.flat_map(headers, fn {key, value} ->
      Enum.map(List.wrap(value), &{String.downcase(to_string(key)), to_string(&1)})
    end)
  end

  defp header_value(headers, key),
    do:
      Enum.find_value(headers, fn {name, value} -> if String.downcase(to_string(name)) == key, do: to_string(value) end)

  defp sse?(headers), do: String.starts_with?(header_value(headers, "content-type") || "", "text/event-stream")
end
