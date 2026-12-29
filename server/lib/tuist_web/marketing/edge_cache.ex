defmodule TuistWeb.Marketing.EdgeCache do
  @moduledoc false
  import Plug.Conn

  def candidate?(conn) do
    conn.method in ["GET", "HEAD"] and conn.query_string == "" and
      is_nil(conn.assigns[:current_user]) and
      Enum.all?(~w(cookie authorization range), &(get_req_header(conn, &1) == [])) and
      Phoenix.Controller.get_format(conn) == "html" and
      not match?(%{requested?: true}, conn.private[:markdown_request])
  end

  # The Worker only asks for this variant after resolving an unambiguous
  # English root. Never let the header override actual language negotiation.
  def english_template?(conn) do
    get_req_header(conn, "x-tuist-marketing-template") == ["1"] and
      get_req_header(conn, "accept-language") == ["en"] and candidate?(conn)
  end

  def prepare(conn) do
    conn
    |> configure_session(ignore: true)
    |> assign(:marketing_static, true)
    |> assign(:csp_nonce, TuistWeb.CSP.get_csp_nonce())
    |> put_resp_header("cache-control", "public, max-age=0, must-revalidate")
    |> put_resp_header("vary", "Accept, Accept-Language, Cookie, Authorization, X-Tuist-Marketing-Template")
    |> register_before_send(fn conn ->
      if conn.status == 200 and map_size(conn.resp_cookies) == 0 and
           (conn.request_path != "/" or english_template?(conn)) do
        put_resp_header(conn, "x-tuist-marketing-cache", "v1")
      else
        put_resp_header(conn, "cache-control", "private, no-store")
      end
    end)
  end
end
