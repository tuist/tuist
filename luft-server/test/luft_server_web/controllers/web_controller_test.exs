defmodule LuftServerWeb.WebControllerTest do
  # Writes the release's static directory, so not async.
  use LuftServerWeb.ConnCase, async: false

  @static Application.app_dir(:luft_server, "priv/static")
  @files %{
    "index.html" => "<!doctype html><title>Luft</title>",
    "assets/main-abc123.js" => "console.log(1)",
    "assets/main-abc123.js.gz" => :zlib.gzip("console.log(1)"),
    "brand/index.html" => "<!doctype html><title>Not public</title>",
    "brand/other.png" => "not an allowed brand image",
    "app/index.html" => "<!doctype html><title>Luft web edge</title>",
    "app/luft_gpui_web_bg.wasm" => <<0, ?a, ?s, ?m>>,
    "app/luft_gpui_web_bg.wasm.gz" => :zlib.gzip(<<0, ?a, ?s, ?m>>),
    "app/other.js" => "console.log(2)"
  }

  # A local build may already be in priv/static: restore it afterwards.
  setup do
    backup = Path.join(System.tmp_dir!(), "luft-static-#{System.unique_integer([:positive])}")
    existed? = File.dir?(@static)
    if existed?, do: File.cp_r!(@static, backup)

    for {path, contents} <- @files do
      path = Path.join(@static, path)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, contents)
    end

    on_exit(fn ->
      File.rm_rf!(@static)
      if existed?, do: File.cp_r!(backup, @static)
      File.rm_rf!(backup)
    end)
  end

  test "the root is the homepage, never a built shell, allowing only its own script", %{
    conn: conn
  } do
    conn = conn |> put_req_header("accept", "text/html") |> get("/")
    page = html_response(conn, 200)
    assert page =~ "A new way to work"
    assert page =~ "It’s in private preview."

    [policy] = get_resp_header(conn, "content-security-policy")
    [_, style] = Regex.run(~r/<style>(.*?)<\/style>/s, page)
    hash = :sha256 |> :crypto.hash(style) |> Base.encode64()
    assert policy =~ "style-src 'sha256-#{hash}'"
    assert policy =~ "font-src 'self'"
    assert policy =~ "img-src 'self'"
    assert [[_, script]] = Regex.scan(~r/<script[^>]*>(.*?)<\/script>/s, page)
    hash = :sha256 |> :crypto.hash(script) |> Base.encode64()
    assert policy =~ "script-src 'sha256-#{hash}';"
    refute policy =~ "unsafe-inline"
  end

  test "brand images are served without exposing other static files", %{conn: conn} do
    for name <- ~w(favicon.png apple-touch-icon.png share.png) do
      conn = get(conn, "/brand/#{name}")
      assert response(conn, 200) != ""
      assert ["image/" <> _] = get_resp_header(conn, "content-type")
    end

    for path <- ["/brand/index.html", "/brand/other.png"] do
      assert json_response(get(conn, path), 404) == %{"error" => "not_found"}
    end

    for name <- ~w(LibreFranklin-Regular.woff2 LibreFranklin-Bold.woff2) do
      assert response(get(conn, "/brand/#{name}"), 200) != ""
    end
  end

  test "client-side routes are JSON 404s even with a built HTML shell", %{conn: conn} do
    for path <- ["/index.html", "/organizations/tuist"] do
      conn = conn |> put_req_header("accept", "text/html") |> get(path)
      assert json_response(conn, 404) == %{"error" => "not_found"}
      refute response(conn, 404) =~ "<title>Luft</title>"
    end
  end

  test "built assets are never served, including compressed copies", %{conn: conn} do
    for path <- ["/assets/main-abc123.js", "/assets/main-abc123.js.gz"],
        encoding <- ["identity", "gzip"] do
      conn = conn |> put_req_header("accept-encoding", encoding) |> get(path)
      assert json_response(conn, 404) == %{"error" => "not_found"}
      assert get_resp_header(conn, "content-encoding") == []
      refute get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    end
  end

  test "missing assets, auth routes and dotfiles are JSON 404s, never the shell", %{conn: conn} do
    for path <- [
          "/assets/missing.js",
          "/auth/missing",
          "/.env",
          "/@vite/client",
          "/src/main.ts",
          "/node_modules/.vite/deps/example.js"
        ] do
      assert json_response(get(conn, path), 404) == %{"error" => "not_found"}
    end
  end

  test "/app serves the web edge's page under its own policy; other paths stay headless", %{
    conn: conn
  } do
    assert redirected_to(get(conn, "/app?from=link"), 302) == "/app/?from=link"

    for path <- ["/app/", "/app/threads/123"] do
      conn = get(conn, path)
      assert html_response(conn, 200) =~ "<title>Luft web edge</title>"
      assert get_resp_header(conn, "cache-control") == ["no-cache"]
      [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "script-src 'self' 'wasm-unsafe-eval'"
      assert policy =~ "frame-ancestors 'none'"
    end

    assert get_resp_header(get(conn, "/organizations/tuist"), "content-security-policy") == [
             "default-src 'none'; frame-ancestors 'none'; base-uri 'none'"
           ]
  end

  test "only the web edge's own files are served under /app", %{conn: conn} do
    conn = conn |> put_req_header("accept-encoding", "gzip") |> get("/app/luft_gpui_web_bg.wasm")
    assert response(conn, 200) == :zlib.gzip(<<0, ?a, ?s, ?m>>)
    assert get_resp_header(conn, "content-encoding") == ["gzip"]
    assert [<<"application/wasm", _::binary>>] = get_resp_header(conn, "content-type")

    for path <- ["/app/other.js", "/app/missing.wasm", "/app/index.html", "/app/threads/a.js"] do
      assert json_response(get(build_conn(), path), 404) == %{"error" => "not_found"}
    end
  end
end
