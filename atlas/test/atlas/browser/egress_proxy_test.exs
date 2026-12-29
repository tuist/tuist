defmodule Atlas.Browser.EgressProxyTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Browser.EgressProxy
  alias Atlas.Moodboard.Resolver
  alias Atlas.Moodboard.SafeHTTP

  setup :verify_on_exit!

  # Each proxy connection runs in its own process, outside this test's
  # callers, so allow this test's stubs there as the connection starts.
  setup do
    test = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:thousand_island, :connection, :start],
      fn
        _event, _measurements, %{handler: EgressProxy}, _config ->
          Mimic.allow(Resolver, test, self())
          Mimic.allow(SafeHTTP, test, self())

        _event, _measurements, _metadata, _config ->
          :ok
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)

    {:ok, upstream} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}, reuseaddr: true])
    {:ok, upstream_port} = :inet.port(upstream)

    proxy = start_supervised!(EgressProxy.server_child_spec(ports: [upstream_port]))

    %{upstream: upstream, upstream_port: upstream_port, proxy_port: EgressProxy.port(proxy)}
  end

  test "refuses a name whose address is private, without connecting to it", context do
    # A rebinding name: public when Atlas checked the URL, loopback when the
    # browser's request arrives.
    stub(Resolver, :resolve, fn "rebind.example" -> {:ok, [{127, 0, 0, 1}]} end)

    response =
      proxy_request(
        context,
        "GET http://rebind.example:#{context.upstream_port}/secret HTTP/1.1\r\nHost: rebind.example\r\n\r\n"
      )

    assert response =~ "HTTP/1.1 403 Forbidden"
    assert {:error, :timeout} = :gen_tcp.accept(context.upstream, 200)
  end

  test "refuses a CONNECT tunnel to a private address literal", context do
    response = proxy_request(context, "CONNECT 127.0.0.1:#{context.upstream_port} HTTP/1.1\r\n\r\n")

    assert response =~ "HTTP/1.1 403 Forbidden"
    assert {:error, :timeout} = :gen_tcp.accept(context.upstream, 200)
  end

  test "refuses when any resolved address is private", context do
    stub(Resolver, :resolve, fn "mixed.example" -> {:ok, [{93, 184, 215, 14}, {10, 0, 0, 1}]} end)

    response = proxy_request(context, "CONNECT mixed.example:#{context.upstream_port} HTTP/1.1\r\n\r\n")

    assert response =~ "HTTP/1.1 403 Forbidden"
  end

  test "refuses CONNECT tunnels to IPv6 loopback literals", context do
    for authority <- ["[::1]", "[::ffff:127.0.0.1]"] do
      response = proxy_request(context, "CONNECT #{authority}:#{context.upstream_port} HTTP/1.1\r\n\r\n")
      assert response =~ "HTTP/1.1 403 Forbidden", authority
    end
  end

  test "refuses chunked request bodies", context do
    reject(&Resolver.resolve/1)

    response =
      proxy_request(
        context,
        "POST http://example.com/ HTTP/1.1\r\nHost: example.com\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
      )

    assert response =~ "HTTP/1.1 400 Bad Request"
  end

  test "refuses ports other than the allowed ones", context do
    reject(&Resolver.resolve/1)

    response = proxy_request(context, "CONNECT example.com:22 HTTP/1.1\r\n\r\n")

    assert response =~ "HTTP/1.1 403 Forbidden"
  end

  test "refuses requests that are not proxy requests", context do
    response = proxy_request(context, "GET /secret HTTP/1.1\r\nHost: example.com\r\n\r\n")

    assert response =~ "HTTP/1.1 400 Bad Request"
  end

  describe "with an allowed destination" do
    # The upstream listens on loopback, so treat that one address as public.
    setup do
      stub(Resolver, :resolve, fn "public.example" -> {:ok, [{127, 0, 0, 1}]} end)

      stub(SafeHTTP, :public_address?, fn
        {127, 0, 0, 1} -> true
        address -> call_original(SafeHTTP, :public_address?, [address])
      end)

      :ok
    end

    test "forwards plain http to the checked address in origin form, one request per connection", context do
      {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, context.proxy_port, [:binary, active: false])

      :ok =
        :gen_tcp.send(
          client,
          "GET http://public.example:#{context.upstream_port}/page?q=1 HTTP/1.1\r\n" <>
            "Host: public.example\r\nProxy-Connection: keep-alive\r\nProxy-Authorization: Basic eA==\r\nAccept: */*\r\n\r\n"
        )

      {:ok, server} = :gen_tcp.accept(context.upstream, 2_000)
      request = recv_until(server, "\r\n\r\n")

      assert request =~ ~r/\AGET \/page\?q=1 HTTP\/1.1\r\n/
      assert request =~ "Host: public.example\r\n"
      assert request =~ "Accept: */*\r\n"
      assert request =~ "Connection: close\r\n"
      refute request =~ ~r/proxy-/i

      :ok = :gen_tcp.send(server, "HTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\nhello")
      :gen_tcp.close(server)

      assert recv_all(client) == "HTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\nhello"
    end

    test "forwards one request body and closes when Chrome reuses the connection", context do
      {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, context.proxy_port, [:binary, active: false])

      :ok =
        :gen_tcp.send(
          client,
          "POST http://public.example:#{context.upstream_port}/form HTTP/1.1\r\nHost: public.example\r\nContent-Length: 5\r\n\r\nab"
        )

      :ok = :gen_tcp.send(client, "cde")
      {:ok, server} = :gen_tcp.accept(context.upstream, 2_000)
      assert recv_until(server, "abcde") =~ ~r/\r\n\r\nabcde\z/

      # The upstream answers without closing, so Chrome may send its next
      # request, for any host, on the same proxy connection.
      :ok = :gen_tcp.send(server, "HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok")
      assert recv_until(client, "ok") =~ "200 OK"
      :ok = :gen_tcp.send(client, "GET http://internal.example/ HTTP/1.1\r\nHost: internal.example\r\n\r\n")

      assert {:error, :closed} = :gen_tcp.recv(client, 0, 2_000)
      assert {:error, :closed} = :gen_tcp.recv(server, 0, 2_000)
    end

    test "tunnels CONNECT bytes both ways", context do
      {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, context.proxy_port, [:binary, active: false])
      :ok = :gen_tcp.send(client, "CONNECT public.example:#{context.upstream_port} HTTP/1.1\r\n\r\nearly")

      {:ok, server} = :gen_tcp.accept(context.upstream, 2_000)
      assert recv_until(client, "\r\n\r\n") == "HTTP/1.1 200 Connection Established\r\n\r\n"
      assert recv_until(server, "early") == "early"

      :ok = :gen_tcp.send(client, "ping")
      assert recv_until(server, "ping") == "ping"
      :ok = :gen_tcp.send(server, "pong")
      assert recv_until(client, "pong") == "pong"
    end
  end

  defp proxy_request(context, request) do
    {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, context.proxy_port, [:binary, active: false])
    :ok = :gen_tcp.send(client, request)
    recv_all(client)
  end

  defp recv_all(socket, acc \\ "") do
    case :gen_tcp.recv(socket, 0, 2_000) do
      {:ok, data} -> recv_all(socket, acc <> data)
      {:error, :closed} -> acc
    end
  end

  defp recv_until(socket, marker, acc \\ "") do
    if String.contains?(acc, marker) do
      acc
    else
      {:ok, data} = :gen_tcp.recv(socket, 0, 2_000)
      recv_until(socket, marker, acc <> data)
    end
  end
end
