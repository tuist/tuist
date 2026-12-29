defmodule TuistWeb.Plugs.BoundedParsersPlug do
  @moduledoc """
  `Plug.Parsers` for the endpoint, giving back the large-body budget share
  its body reader took before the response is sent, or when parsing fails
  (`TuistWeb.LargeBodyLimiter`), and
  answering a request the budget had no room for with a 503.

  A connection that carried a large body closes after its response: an idle
  keep-alive process would otherwise keep the decoded body as garbage until its
  next collection, long after the share was given back.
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
        large? = LargeBodyLimiter.holding?()
        LargeBodyLimiter.release_held()
        # HTTP/2 has no connection header, and its streams have a process each.
        if large? and get_http_protocol(conn) != :"HTTP/2", do: put_resp_header(conn, "connection", "close"), else: conn
      end)
    end
  rescue
    # The error's conn has read the body; the one passed in has not.
    error in OverloadedError ->
      # Loading the body from disk can fail after it took its share.
      LargeBodyLimiter.release_held()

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
