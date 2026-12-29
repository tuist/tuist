defmodule TuistWeb.Plugs.GzipResponsePlugTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias TuistWeb.Plugs.GzipResponsePlug

  @large String.duplicate(~S|{"module":"AppTests","suite":"MathTests","name":"testAdd()"},|, 1_000)

  defp respond(accept_encoding, body) do
    conn = conn(:post, "/")
    conn = if accept_encoding, do: put_req_header(conn, "accept-encoding", accept_encoding), else: conn

    conn
    |> GzipResponsePlug.call(GzipResponsePlug.init([]))
    |> send_resp(200, body)
  end

  test "gzips a large body when the client accepts gzip" do
    conn = respond("gzip, deflate, br", @large)

    assert get_resp_header(conn, "content-encoding") == ["gzip"]
    assert get_resp_header(conn, "vary") == ["accept-encoding"]
    assert byte_size(conn.resp_body) < byte_size(@large)
    assert :zlib.gunzip(conn.resp_body) == @large
  end

  test "leaves the body as it is for a client that doesn't accept gzip, or refuses it" do
    for accept_encoding <- [nil, "br", "gzip;q=0, br"] do
      conn = respond(accept_encoding, @large)
      assert get_resp_header(conn, "content-encoding") == []
      assert conn.resp_body == @large
    end
  end

  test "leaves a small body as it is" do
    conn = respond("gzip", ~s({"id":"run"}))
    assert get_resp_header(conn, "content-encoding") == []
    assert conn.resp_body == ~s({"id":"run"})
  end
end
