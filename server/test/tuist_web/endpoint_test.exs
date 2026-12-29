defmodule TuistWeb.EndpointTest do
  use ExUnit.Case, async: true

  import Plug.Conn

  alias Plug.Parsers.RequestTooLargeError

  test "conversation sockets and routes are retired without removing generic sockets or capabilities" do
    sockets = Enum.map(TuistWeb.Endpoint.__sockets__(), &elem(&1, 0))
    assert "/live" in sockets
    assert "/socket" in sockets
    refute "/threads/socket" in sockets
    refute "/jams/socket" in sockets

    paths = Enum.map(TuistWeb.Router.__routes__(), & &1.path)

    for prefix <- [
          "/api/accounts/:account_handle/threads",
          "/api/accounts/:account_handle/jams",
          "/api/accounts/:account_handle/halls",
          "/api/me/thread-runners",
          "/api/thread-runner"
        ] do
      refute Enum.any?(paths, &String.starts_with?(&1, prefix))
    end

    assert "/api/accounts/:account_handle/luft-context" in paths
    assert "/api/accounts/:account_handle/workspace-capabilities" in paths
  end

  describe "body parsers" do
    defp post_json(path, body, headers) do
      headers
      |> Enum.reduce(Plug.Test.conn(:post, path, body), fn {key, value}, conn ->
        put_req_header(conn, key, value)
      end)
      |> put_req_header("content-type", "application/json")
      |> TuistWeb.Endpoint.call([])
    end

    # A path no route matches, so the request ends right after the parsers.
    defp parsed_params(body, headers) do
      conn = post_json("/api/no-such-route", body, headers)
      assert conn.status == 404
      conn.body_params
    end

    test "inflate an anonymous compressed body to at most 1MB" do
      # A few kilobytes of gzip used to inflate to the parsers' 50MB before any
      # authentication. Whitespace keeps this body cheap to decode, so only the
      # inflation limit refuses it.
      small = JSON.encode!(%{"email" => "jane@example.com"})
      padded = :zlib.gzip(small <> String.duplicate(" ", 1_000_000))
      assert byte_size(padded) < 5_000

      assert_raise RequestTooLargeError, fn ->
        post_json("/api/auth", padded, [{"content-encoding", "gzip"}])
      end

      assert parsed_params(:zlib.gzip(small), [{"content-encoding", "gzip"}]) == %{"email" => "jane@example.com"}
    end

    test "keep at most 1MB of multipart text fields in memory and take no multipart files" do
      multipart = fn disposition, bytes ->
        body =
          "--b\r\ncontent-disposition: form-data; #{disposition}\r\n\r\n" <>
            String.duplicate("a", bytes) <> "\r\n--b--\r\n"

        :post
        |> Plug.Test.conn("/api/no-such-route", body)
        |> put_req_header("content-type", "multipart/form-data; boundary=b")
        |> TuistWeb.Endpoint.call([])
      end

      assert multipart.(~s(name="note"), 900_000).status == 404
      # What a browser sends for a file input left empty.
      assert multipart.(~s(name="file"; filename=""), 0).status == 404

      assert_raise RequestTooLargeError, fn -> multipart.(~s(name="note"), 1_100_000) end
      assert_raise RequestTooLargeError, fn -> multipart.(~s(name="file"; filename="a.txt"), 1) end
    end

    test "decode dense JSON bodies past the 2MB that Plug's default heap limit allows" do
      body = JSON.encode!(%{"files" => Enum.map(1..400_000, &[&1, [&1]])})
      assert byte_size(body) > 4_000_000

      assert length(parsed_params(body, [])["files"]) == 400_000
    end
  end

  test "keeps credential headers and actor claims out of Sentry events" do
    conn =
      :post
      |> Plug.Test.conn("/mcp")
      |> put_req_header("x-tuist-atlas-identity", "sa-token")
      |> put_req_header("x-tuist-operator-grant", "grant")
      |> put_req_header("authorization", "Bearer token")
      |> put_req_header("sec-websocket-protocol", "phoenix, base64url.bearer.phx.secret")
      |> put_req_header("x-tuist-actor-id", "jane.doe")
      |> put_req_header("x-tuist-mcp-thread", Ecto.UUID.generate())
      |> put_req_header("x-tuist-runner-grant", "signed.runner.grant")
      |> put_req_header("x-csrf-token", "session-csrf-token")
      |> put_req_header("accept", "application/json")

    assert TuistWeb.Endpoint.scrub_sentry_headers(conn) == %{"accept" => "application/json"}

    request =
      Sentry.PlugContext.build_request_interface_data(conn,
        header_scrubber: {TuistWeb.Endpoint, :scrub_sentry_headers}
      )

    assert request.headers == %{"accept" => "application/json"}
  end

  test "keeps second-factor codes out of Sentry request bodies" do
    conn = %{Plug.Test.conn(:post, "/users/mfa") | params: %{"mfa_code" => "RECOVERYCODE", "recovery" => "true"}}

    request =
      Sentry.PlugContext.build_request_interface_data(conn, body_scrubber: {TuistWeb.Endpoint, :scrub_sentry_body})

    assert request.data == %{"recovery" => "true"}
  end

  test "keeps provider keys, subscription tokens and MCP tool arguments out of logs and Sentry request bodies" do
    params = %{
      "token" => "sk-ant-oat01-secret",
      "route" => %{"provider" => "openai", "api_key" => "provider-secret"},
      "jsonrpc" => "2.0",
      "params" => %{"name" => "connect_claude_subscription", "arguments" => %{"token" => "sk-ant-oat01-secret"}},
      "batch" => [%{"params" => %{"arguments" => %{"token" => "sk-ant-oat01-secret"}}}]
    }

    assert Phoenix.Logger.filter_values(params)["route"] == %{"provider" => "openai", "api_key" => "[FILTERED]"}

    conn = %{Plug.Test.conn(:post, "/mcp") | params: params}

    request =
      Sentry.PlugContext.build_request_interface_data(conn, body_scrubber: {TuistWeb.Endpoint, :scrub_sentry_body})

    assert request.data == %{
             "jsonrpc" => "2.0",
             "route" => %{"provider" => "openai"},
             "params" => %{"name" => "connect_claude_subscription"},
             "batch" => [%{"params" => %{}}]
           }
  end
end
