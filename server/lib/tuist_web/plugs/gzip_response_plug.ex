defmodule TuistWeb.Plugs.GzipResponsePlug do
  @moduledoc """
  Gzips a response body past `threshold` bytes (16 KiB by default) when the
  request accepts gzip, for API responses that can grow with a project's
  tests, such as a skip list naming every skipped test. The server doesn't
  compress responses otherwise. URLSession, Req and OkHttp send
  `Accept-Encoding: gzip` and decompress on their own, so clients need no
  change, and one that doesn't ask gets the plain body.
  """
  import Plug.Conn

  @default_threshold 16 * 1024

  def init(opts), do: Keyword.get(opts, :threshold, @default_threshold)

  def call(conn, threshold) do
    if accepts_gzip?(conn), do: register_before_send(conn, &compress(&1, threshold)), else: conn
  end

  defp compress(%Plug.Conn{resp_body: body} = conn, threshold) when not is_nil(body) do
    if get_resp_header(conn, "content-encoding") == [] and IO.iodata_length(body) > threshold do
      conn
      |> put_resp_header("content-encoding", "gzip")
      |> put_resp_header("vary", "accept-encoding")
      |> Map.put(:resp_body, :zlib.gzip(body))
    else
      conn
    end
  end

  defp compress(conn, _threshold), do: conn

  defp accepts_gzip?(conn) do
    conn
    |> get_req_header("accept-encoding")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.any?(fn encoding ->
      case encoding |> String.trim() |> String.downcase() |> String.split(";") do
        [coding | params] when coding in ["gzip", "*"] -> not Enum.any?(params, &(String.trim(&1) in ["q=0", "q=0.0"]))
        _ -> false
      end
    end)
  end
end
