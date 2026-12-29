defmodule Atlas.Browser.EgressProxy do
  @moduledoc """
  Loopback HTTP proxy that every request from Atlas's headless Chrome goes
  through, so the browser only connects to public addresses.

  Chrome resolves names itself, so checking a URL before navigating says
  nothing about where its redirects, subresources, scripts, or a rebinding DNS
  answer connect. The proxy resolves each request's host, requires every
  address to be public (`SafeHTTP.public_address?/1`), and connects to the
  address it checked. It serves CONNECT tunnels (https and wss) and
  absolute-form plain http requests, to ports 80 and 443 only. A plain http
  connection carries exactly one request and its `Content-Length` body;
  anything Chrome sends after that closes it, so a connection the upstream
  keeps open cannot carry a request for another host to that upstream.
  """

  use ThousandIsland.Handler

  alias Atlas.Moodboard.Resolver
  alias Atlas.Moodboard.SafeHTTP
  alias Plug.Conn.Status
  alias ThousandIsland.Socket

  @max_head_bytes 16_384
  @head_timeout 10_000
  @connect_timeout 10_000
  @hop_by_hop ~w(connection proxy-connection keep-alive proxy-authorization)

  @doc """
  Child spec for a proxy on a random loopback port. Options: `:name` and
  `:ports`, the destination ports it allows (default 80 and 443).
  """
  def server_child_spec(opts) do
    handler_options = %{ports: Keyword.get(opts, :ports, [80, 443])}

    ThousandIsland.child_spec(
      port: 0,
      transport_options: [ip: :loopback],
      handler_module: __MODULE__,
      handler_options: handler_options,
      supervisor_options: Keyword.take(opts, [:name])
    )
  end

  @doc "The loopback port the proxy listens on."
  def port(server) do
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    port
  end

  @impl ThousandIsland.Handler
  def handle_connection(socket, config) do
    deadline = System.monotonic_time(:millisecond) + @head_timeout

    with {:ok, head, rest} <- read_head(socket, "", deadline),
         {:ok, request} <- parse(head),
         {:ok, upstream} <- connect(request, config) do
      case request do
        %{tunnel: true} ->
          Socket.send(socket, "HTTP/1.1 200 Connection Established\r\n\r\n")
          relay(rest, %{upstream: upstream, body: :infinity})

        %{head: upstream_head, body: body} ->
          :gen_tcp.send(upstream, upstream_head)
          relay(rest, %{upstream: upstream, body: body})
      end
    else
      {:error, status} ->
        refuse(socket, status)
        {:close, config}
    end
  end

  @impl ThousandIsland.Handler
  def handle_data(data, _socket, state), do: relay(data, state)

  defp relay(data, %{body: :infinity} = state), do: send_upstream(data, state)

  defp relay(data, %{body: body} = state) when byte_size(data) <= body,
    do: send_upstream(data, %{state | body: body - byte_size(data)})

  # More bytes than the request's body: Chrome is reusing the connection.
  defp relay(_data, state), do: {:close, state}

  defp send_upstream(data, %{upstream: upstream} = state) do
    case :gen_tcp.send(upstream, data) do
      :ok -> {:continue, state}
      {:error, _reason} -> {:close, state}
    end
  end

  # Relays the upstream's bytes to Chrome one chunk at a time, so a fast
  # upstream waits for Chrome instead of filling this process's mailbox.
  @impl GenServer
  def handle_info({:tcp, upstream, data}, {socket, %{upstream: upstream} = state}) do
    case Socket.send(socket, data) do
      :ok ->
        :ok = :inet.setopts(upstream, active: :once)
        {:noreply, {socket, state}}

      {:error, _reason} ->
        {:stop, {:shutdown, :local_closed}, {socket, state}}
    end
  end

  def handle_info({:tcp_closed, upstream}, {socket, %{upstream: upstream} = state}),
    do: {:stop, {:shutdown, :local_closed}, {socket, state}}

  def handle_info({:tcp_error, upstream, _reason}, {socket, %{upstream: upstream} = state}),
    do: {:stop, {:shutdown, :local_closed}, {socket, state}}

  # ThousandIsland traps exits, so the resolver's finished task reports here.
  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}

  defp read_head(socket, buffer, deadline) do
    case :binary.split(buffer, "\r\n\r\n") do
      [head, rest] ->
        {:ok, head, rest}

      [_incomplete] when byte_size(buffer) >= @max_head_bytes ->
        {:error, 431}

      [_incomplete] ->
        case Socket.recv(socket, 0, max(deadline - System.monotonic_time(:millisecond), 1)) do
          {:ok, data} -> read_head(socket, buffer <> data, deadline)
          {:error, _reason} -> {:error, 400}
        end
    end
  end

  defp parse(head) do
    [request_line | header_lines] = String.split(head, "\r\n")

    case String.split(request_line, " ") do
      ["CONNECT", authority, "HTTP/1." <> _] -> parse_connect(authority)
      [method, target, "HTTP/1." <> _ = version] -> parse_forward(method, target, version, header_lines)
      _ -> {:error, 400}
    end
  end

  defp parse_connect(authority) do
    case URI.parse("//" <> authority) do
      %URI{host: host, port: port, userinfo: nil, path: nil} when host not in [nil, ""] and is_integer(port) ->
        {:ok, %{tunnel: true, host: host, port: port}}

      _ ->
        {:error, 400}
    end
  end

  # Chrome sends plain http through a proxy in absolute form. The upstream
  # gets the origin form, without the proxy's hop-by-hop headers, and is asked
  # to close the connection after its response.
  defp parse_forward(method, target, version, header_lines) do
    case URI.parse(target) do
      %URI{scheme: "http", host: host, port: port, userinfo: nil} = uri when host not in [nil, ""] ->
        with {:ok, body} <- body_length(header_lines) do
          path = URI.to_string(%URI{path: uri.path || "/", query: uri.query})
          headers = Enum.reject(header_lines, &hop_by_hop?/1)
          upstream_head = Enum.join(["#{method} #{path} #{version}" | headers] ++ ["Connection: close", "", ""], "\r\n")
          {:ok, %{head: upstream_head, body: body, host: host, port: port}}
        end

      _ ->
        {:error, 400}
    end
  end

  # Chrome sends request bodies with Content-Length, never chunked, so a body
  # of unknown length is refused rather than parsed.
  defp body_length(header_lines) do
    headers =
      for line <- header_lines,
          [name, value] <- [String.split(line, ":", parts: 2)],
          do: {String.downcase(String.trim(name)), String.trim(value)}

    case {List.keymember?(headers, "transfer-encoding", 0),
          for({"content-length", value} <- headers, uniq: true, do: value)} do
      {false, []} ->
        {:ok, 0}

      {false, [value]} ->
        case Integer.parse(value) do
          {length, ""} when length >= 0 -> {:ok, length}
          _ -> {:error, 400}
        end

      _ ->
        {:error, 400}
    end
  end

  defp hop_by_hop?(line) do
    case String.split(line, ":", parts: 2) do
      [name, _value] -> String.downcase(String.trim(name)) in @hop_by_hop
      _ -> false
    end
  end

  defp connect(%{host: host, port: port}, %{ports: ports}) do
    with true <- port in ports || {:error, 403},
         {:ok, addresses} <- resolve(host),
         true <- Enum.all?(addresses, &SafeHTTP.public_address?/1) || {:error, 403} do
      Enum.reduce_while(addresses, {:error, 502}, fn address, error ->
        family = if tuple_size(address) == 8, do: :inet6, else: :inet

        case :gen_tcp.connect(address, port, [family, :binary, active: :once, nodelay: true], @connect_timeout) do
          {:ok, upstream} -> {:halt, {:ok, upstream}}
          {:error, _reason} -> {:cont, error}
        end
      end)
    end
  end

  defp resolve(host) do
    case Resolver.resolve(host) do
      {:ok, addresses} -> {:ok, addresses}
      {:error, _reason} -> {:error, 502}
    end
  end

  defp refuse(socket, status) do
    body = "Atlas's browser does not connect to this address."
    reason = Status.reason_phrase(status)

    Socket.send(
      socket,
      "HTTP/1.1 #{status} #{reason}\r\ncontent-type: text/plain\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
    )
  end
end
