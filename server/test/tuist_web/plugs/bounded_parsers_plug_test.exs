defmodule TuistWeb.Plugs.BoundedParsersPlugTest do
  use ExUnit.Case, async: true
  use Mimic

  import Plug.Conn

  alias Plug.Parsers.ParseError
  alias TuistWeb.LargeBodyLimiter
  alias TuistWeb.Plugs.BoundedParsersPlug
  alias TuistWeb.Plugs.DeflateBodyReader

  setup do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: 100})

    opts =
      BoundedParsersPlug.init(
        parsers: [:json],
        json_decoder: Phoenix.json_library(),
        body_reader: {DeflateBodyReader, :read_body, [[large_body_limiter: name]]},
        length: 50_000_000
      )

    %{name: name, opts: opts, gated_opts: gated_opts(name)}
  end

  # Options whose body reader also gates inflation past 1 MB, as the endpoint's do.
  defp gated_opts(name) do
    BoundedParsersPlug.init(
      parsers: [:json],
      json_decoder: Phoenix.json_library(),
      body_reader: {DeflateBodyReader, :read_body, [[anonymous_inflated_length: 1_000_000, large_body_limiter: name]]},
      length: 50_000_000
    )
  end

  defp wait_until(condition, attempts \\ 500) do
    cond do
      condition.() -> :ok
      attempts == 0 -> flunk("condition was not met in time")
      true -> Process.sleep(10) && wait_until(condition, attempts - 1)
    end
  end

  defp deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    compressed = IO.iodata_to_binary([:zlib.deflate(z, data), :zlib.deflate(z, [], :finish)])
    :zlib.close(z)
    compressed
  end

  # A credential-free report on a self-hosted instance that allows them is the
  # one path that inflates past 1 MB without a database lookup, so it drives the
  # reserve-before-inflate path in a unit test.
  defp post_network_report(body, opts, encoding \\ "deflate") do
    :post
    |> Plug.Test.conn("/api/projects/acme/app/gradle/builds", body)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("content-encoding", encoding)
    |> BoundedParsersPlug.call(opts)
  end

  defp post(body, opts) do
    :post
    |> Plug.Test.conn("/", body)
    |> put_req_header("content-type", "application/json")
    |> BoundedParsersPlug.call(opts)
  end

  defp large_body(bytes), do: JSON.encode!(%{"padding" => String.duplicate("a", bytes)})

  test "holds a large body's share until its response is sent", %{name: name, opts: opts} do
    conn = post(large_body(4_000_000), opts)
    assert byte_size(conn.body_params["padding"]) == 4_000_000
    assert :sys.get_state(name).used > 4_000_000

    send_resp(conn, 200, "")
    assert :sys.get_state(name).used == 0
  end

  test "passes on a request an earlier plug already answered", %{name: name, opts: opts} do
    # `WebhookPlug` answers a verified webhook without halting.
    sent =
      :post
      |> Plug.Test.conn("/webhooks/github", large_body(2_000_000))
      |> put_req_header("content-type", "application/json")
      |> send_resp(200, "OK")

    conn = BoundedParsersPlug.call(sent, opts)
    assert conn.state == :sent
    assert conn.status == 200
    # No hook can run after the send, so the share goes back at once.
    assert :sys.get_state(name).used == 0
  end

  test "gives the share back when the body fails to parse", %{name: name, opts: opts} do
    assert_raise ParseError, fn -> post("{" <> String.duplicate("a", 2_000_000), opts) end
    assert :sys.get_state(name).used == 0
  end

  test "reserves the inflated body's exact size, held until the response is sent", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    # A small compressed body that inflates to ~2 MB takes exactly ~2 MB of the
    # budget, not the whole 50 MB length, so concurrent uploads are not refused.
    body = deflate(large_body(2_000_000))

    conn = post_network_report(body, opts)
    assert byte_size(conn.body_params["padding"]) == 2_000_000
    used = :sys.get_state(name).used
    assert used > 2_000_000 and used < 2_100_000

    send_resp(conn, 200, "")
    assert :sys.get_state(name).used == 0
  end

  test "a compressed body waiting for the budget holds only its compressed bytes" do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: to_timeout(minute: 1)}, id: name)
    assert LargeBodyLimiter.admit(name, 5_000_000) == :ok
    body = deflate(large_body(4_000_000))

    request =
      spawn(fn ->
        receive do: (:start -> post_network_report(body, gated_opts(name)))
      end)

    allow(Tuist.Environment, self(), request)
    send(request, :start)
    wait_until(fn -> :sys.get_state(name).waiting_bytes > 4_000_000 end)

    :erlang.garbage_collect(request)
    {:binary, binaries} = Process.info(request, :binary)
    assert binaries |> Enum.map(&elem(&1, 1)) |> Enum.sum() < 1_000_000

    # A client that gives up while waiting leaves nothing reserved.
    Process.exit(request, :kill)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 0 end)
    assert LargeBodyLimiter.release_held() == :ok
    assert :sys.get_state(name).used == 0
  end

  test "a body padded with empty gzip members reserves its compressed size", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    body = :zlib.gzip(large_body(1_500_000)) <> String.duplicate(:zlib.gzip(""), 150_000)
    assert byte_size(body) > 2_500_000

    conn = post_network_report(body, opts, "gzip")
    assert byte_size(conn.body_params["padding"]) == 1_500_000
    assert :sys.get_state(name).used == byte_size(body)
    send_resp(conn, 200, "")
  end

  test "answers a compressed body 503 with Retry-After while the budget stays full", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    test = self()

    holder =
      spawn(fn ->
        send(test, {:admitted, LargeBodyLimiter.admit(name, 5_000_000)})
        Process.sleep(:infinity)
      end)

    assert_receive {:admitted, :ok}

    conn = post_network_report(deflate(large_body(2_000_000)), opts)
    assert conn.status == 503
    assert get_resp_header(conn, "retry-after") == ["5"]
    Process.exit(holder, :kill)
  end

  test "gives the reserved budget back when the inflated body fails to parse", %{name: name, gated_opts: opts} do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    invalid = deflate("{" <> String.duplicate(" ", 2_000_000))

    assert_raise ParseError, fn -> post_network_report(invalid, opts) end
    assert :sys.get_state(name).used == 0
  end

  test "answers 503 with Retry-After while the node's budget stays full", %{name: name, opts: opts} do
    test = self()

    holder =
      spawn(fn ->
        send(test, {:admitted, LargeBodyLimiter.admit(name, 5_000_000)})
        Process.sleep(:infinity)
      end)

    assert_receive {:admitted, :ok}

    conn = post(large_body(2_000_000), opts)
    assert conn.status == 503
    assert conn.halted
    assert get_resp_header(conn, "retry-after") == ["5"]
    assert :sys.get_state(name).used == 5_000_000

    # Small bodies don't wait for the budget.
    assert post(JSON.encode!(%{"a" => 1}), opts).body_params == %{"a" => 1}

    Process.exit(holder, :kill)
    conn = post(large_body(2_000_000), opts)
    assert byte_size(conn.body_params["padding"]) == 2_000_000
    send_resp(conn, 200, "")
  end
end
