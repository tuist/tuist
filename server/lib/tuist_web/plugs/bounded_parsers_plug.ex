defmodule TuistWeb.Plugs.BoundedParsersPlug do
  @moduledoc """
  `Plug.Parsers` for the endpoint, giving back the large-body budget share
  its body reader took before the response is sent, or when parsing fails
  (`TuistWeb.LargeBodyLimiter`), and
  answering a request the budget had no room for with a 503.
  """
  import Plug.Conn

  alias TuistWeb.LargeBodyLimiter
  alias TuistWeb.LargeBodyLimiter.OverloadedError

  def init(opts), do: Plug.Parsers.init(opts)

  def call(conn, opts) do
    conn = Plug.Parsers.call(conn, opts)

    # An earlier plug can answer without halting, as `WebhookPlug` does when
    # its handler sends the response, and a sent conn takes no more hooks.
    if conn.state in [:sent, :chunked, :file, :upgraded] do
      LargeBodyLimiter.release_held()
      conn
    else
      register_before_send(conn, fn conn ->
        LargeBodyLimiter.release_held()
        conn
      end)
    end
  rescue
    # The error's conn has read the body; the one passed in has not.
    error in OverloadedError ->
      error.conn
      |> put_resp_header("retry-after", "5")
      |> put_resp_content_type("application/json")
      |> send_resp(503, JSON.encode!(%{message: error.message}))
      |> halt()

    error ->
      LargeBodyLimiter.release_held()
      reraise error, __STACKTRACE__
  end
end
