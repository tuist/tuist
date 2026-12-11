defmodule TuistWeb.Plugs.BoundedParsersPlugTest do
  use ExUnit.Case, async: true

  import Plug.Conn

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

    %{name: name, opts: opts}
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
    assert_raise Plug.Parsers.ParseError, fn -> post("{" <> String.duplicate("a", 2_000_000), opts) end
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
