defmodule LuftServerWeb.MCPServersControllerTest do
  use LuftServerWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.ConnTest

  alias LuftServer.MCPServers.Server
  alias LuftServer.NativeAuth
  alias LuftServer.Repo
  alias LuftServer.Threads.Participant
  alias LuftServer.Threads.Thread

  setup do
    Req.Test.set_req_test_to_shared()
    stub_scope(true)
    stub_oauth(self())
    %{bearer: bearer()}
  end

  test "public endpoints discover names, are immediately connected and need no browser", %{
    bearer: bearer
  } do
    Req.Test.stub(LuftServer.MCPServers, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == []
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"id" => 1, "method" => "initialize"} = Jason.decode!(body)

      Req.Test.json(conn, %{
        jsonrpc: "2.0",
        id: 1,
        result: %{
          protocolVersion: "2025-06-18",
          capabilities: %{},
          serverInfo: %{name: "machine-name", title: "Public tools"}
        }
      })
    end)

    assert %{
             "server" => %{
               "id" => id,
               "name" => "Public tools",
               "auth_method" => "none",
               "connected" => true
             }
           } =
             authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://public.example/mcp"})
             |> json_response(200)

    assert {:ok, %{access_token: nil}} = LuftServer.MCPServers.credentials("user:1", id)

    assert %{"servers" => [%{"auth_method" => "none", "connected" => true}]} =
             authorized(bearer) |> get("/api/me/mcp-servers") |> json_response(200)

    assert %{"code" => "authorization_not_required"} =
             authorized(bearer)
             |> post("/api/me/mcp-servers/#{id}/authorize")
             |> json_response(422)

    # Duplicate adds do not probe again or overwrite a saved name.
    Req.Test.stub(LuftServer.MCPServers, fn _ -> flunk("duplicate was probed") end)

    assert %{"server" => %{"id" => ^id, "name" => "Public tools"}} =
             authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://public.example/mcp", name: "Changed"})
             |> json_response(200)
  end

  test "OAuth discovery uses resource_name but preserves explicit overrides", %{bearer: bearer} do
    stub_oauth(self(), "Discovered provider")

    assert %{
             "server" => %{
               "id" => id,
               "name" => "Discovered provider",
               "auth_method" => "oauth",
               "connected" => false
             }
           } =
             authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
             |> json_response(200)

    authorized(bearer) |> delete("/api/me/mcp-servers/#{id}") |> response(204)

    assert %{"server" => %{"name" => "Provider", "auth_method" => "oauth", "connected" => false}} =
             authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp", name: " Provider "})
             |> json_response(200)

    assert [%Server{auth_method: "oauth", name: "Provider"}] = Repo.all(Server)
  end

  test "arbitrary successful HTTP responses are not mistaken for public MCP", %{bearer: bearer} do
    for body <- [
          "<html>hello</html>",
          Jason.encode!(%{jsonrpc: "2.0", id: 99, result: %{}}),
          Jason.encode!(%{jsonrpc: "2.0", id: 1, error: %{code: -32_000, message: "denied"}})
        ] do
      Req.Test.stub(LuftServer.MCPServers, &Plug.Conn.send_resp(&1, 200, body))

      assert authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://bad.example/mcp"})
             |> json_response(422)
    end

    assert Repo.all(Server) == []
  end

  test "a person adds a server, signs in through the app and removes it", %{bearer: bearer} do
    assert %{"server" => %{"id" => id, "name" => "mcp.example", "connected" => false}} =
             authorized(bearer)
             |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
             |> json_response(200)

    assert authorized(bearer)
           |> post("/api/me/mcp-servers", %{url: "http://mcp.example/mcp"})
           |> json_response(422)

    assert %{"url" => url} =
             authorized(bearer)
             |> post("/api/me/mcp-servers/#{id}/authorize")
             |> json_response(200)

    query = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert query["redirect_uri"] =~ "/mcp-servers/callback"
    assert query["code_challenge_method"] == "S256"
    assert query["resource"] == "https://mcp.example"
    assert_received {:registered, %{"client_name" => "Luft"}}

    # The browser comes back to Luft, which hands the answer to the app as is.
    callback = get(build_conn(), "/mcp-servers/callback?state=#{query["state"]}&code=the-code")

    assert redirected_to(callback, 302) ==
             "luft://mcp-callback?state=#{query["state"]}&code=the-code"

    # Another person cannot complete it.
    assert other_bearer("2")
           |> authorized()
           |> post("/api/me/mcp-servers/complete", %{state: query["state"], code: "the-code"})
           |> json_response(404)

    assert %{"server" => %{"connected" => true}} =
             authorized(bearer)
             |> post("/api/me/mcp-servers/complete", %{state: query["state"], code: "the-code"})
             |> json_response(200)

    assert_received {:exchanged, %{"code" => "the-code", "client_id" => "client-1"}}

    # Single use.
    assert authorized(bearer)
           |> post("/api/me/mcp-servers/complete", %{state: query["state"], code: "the-code"})
           |> json_response(404)

    assert %{"servers" => [%{"id" => ^id, "connected" => true} = listed]} =
             authorized(bearer) |> get("/api/me/mcp-servers") |> json_response(200)

    refute Map.has_key?(listed, "access_token")
    # Saved encrypted, never as the token itself.
    %{rows: rows} = Repo.query!("SELECT access_token FROM mcp_servers")
    refute rows |> List.flatten() |> Enum.any?(&String.contains?(&1, "access-1"))

    assert authorized(bearer) |> delete("/api/me/mcp-servers/#{id}") |> response(204)

    assert %{"servers" => []} =
             authorized(bearer) |> get("/api/me/mcp-servers") |> json_response(200)
  end

  test "organization servers are listed for members and changed only by admins", %{
    bearer: bearer
  } do
    assert %{"server" => %{"id" => id}} =
             authorized(bearer)
             |> post("/api/accounts/team/mcp-servers", %{url: "https://mcp.example/mcp"})
             |> json_response(200)

    assert [%Server{owner: "account:100"}] = Repo.all(Server)

    stub_scope(false)

    assert %{"servers" => [%{"id" => ^id}]} =
             authorized(bearer) |> get("/api/accounts/team/mcp-servers") |> json_response(200)

    assert authorized(bearer)
           |> post("/api/accounts/team/mcp-servers/#{id}/authorize")
           |> json_response(403)

    assert authorized(bearer)
           |> delete("/api/accounts/team/mcp-servers/#{id}")
           |> json_response(403)

    # Personal servers are separate from the organization's.
    assert %{"servers" => []} =
             authorized(bearer) |> get("/api/me/mcp-servers") |> json_response(200)
  end

  test "an organization server's history names the admin, owner, URL and time after removal",
       %{bearer: bearer} do
    started = DateTime.utc_now()

    assert %{"server" => %{"id" => id}} =
             authorized(bearer)
             |> post("/api/accounts/team/mcp-servers", %{url: "https://mcp.example/mcp"})
             |> json_response(200)

    assert %{"url" => url} =
             authorized(bearer)
             |> post("/api/accounts/team/mcp-servers/#{id}/authorize")
             |> json_response(200)

    state = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

    assert authorized(bearer)
           |> post("/api/accounts/team/mcp-servers/complete", %{state: state, code: "the-code"})
           |> json_response(200)

    # Someone who isn't an admin can't remove it, and leaves no record.
    stub_scope(false)

    assert other_bearer("2")
           |> authorized()
           |> delete("/api/accounts/team/mcp-servers/#{id}")
           |> json_response(403)

    stub_scope(true)
    assert authorized(bearer) |> delete("/api/accounts/team/mcp-servers/#{id}") |> response(204)
    # Removing it again changes nothing, so it records nothing.
    assert authorized(bearer) |> delete("/api/accounts/team/mcp-servers/#{id}") |> response(204)
    assert Repo.all(Server) == []

    server = %{
      "name" => "mcp.example",
      "url" => "https://mcp.example/mcp",
      "host" => "mcp.example"
    }

    assert [
             %{action: "mcp_server.added", details: ^server},
             %{action: "mcp_server.authorization_started", details: started_details},
             %{action: "mcp_server.authorized", details: authorized_details},
             %{action: "mcp_server.removed", details: ^server}
           ] = events = audit_events()

    assert Map.take(started_details, ["url", "issuer"]) ==
             %{"url" => "https://mcp.example/mcp", "issuer" => "https://auth.example"}

    assert Map.take(authorized_details, ["url", "issuer"]) ==
             %{"url" => "https://mcp.example/mcp", "issuer" => "https://auth.example"}

    for event <- events do
      assert %{actor_sub: "1", owner: "account:100", subject_id: ^id} = event
      assert DateTime.compare(event.inserted_at, started) != :lt
    end

    # Never a credential.
    refute inspect(events) =~ "access-1"
    refute inspect(events) =~ "the-code"
  end

  test "a person shares their own server with a thread they can read, and stops sharing it",
       %{bearer: bearer} do
    thread = thread(owner_id: 1, account_id: 100)
    base = "/api/accounts/team/threads/#{thread.id}/mcp-servers"

    %{"server" => %{"id" => id}} =
      authorized(bearer)
      |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
      |> json_response(200)

    %{"server" => %{"id" => team_id}} =
      authorized(bearer)
      |> post("/api/accounts/team/mcp-servers", %{url: "https://mcp.example/mcp"})
      |> json_response(200)

    assert %{"servers" => [%{"id" => ^id, "shared" => false}]} =
             authorized(bearer) |> get(base) |> json_response(200)

    assert authorized(bearer) |> put(base <> "/#{id}/share") |> response(204)
    # Sharing again changes nothing.
    assert authorized(bearer) |> put(base <> "/#{id}/share") |> response(204)

    assert %{"servers" => [%{"id" => ^id, "shared" => true}]} =
             authorized(bearer) |> get(base) |> json_response(200)

    # An organization's server isn't the person's to share.
    assert authorized(bearer) |> put(base <> "/#{team_id}/share") |> json_response(404)

    # Someone who can't read the thread can't share into it, and once they can,
    # they still can't share somebody else's server.
    other = other_bearer("2")
    assert other |> authorized() |> get(base) |> json_response(404)
    assert other |> authorized() |> put(base <> "/#{id}/share") |> json_response(404)
    Repo.insert!(%Participant{thread_id: thread.id, user_id: 2})
    assert other |> authorized() |> put(base <> "/#{id}/share") |> json_response(404)
    assert %{"servers" => []} = other |> authorized() |> get(base) |> json_response(200)

    assert authorized(bearer) |> delete(base <> "/#{id}/share") |> response(204)
    assert authorized(bearer) |> delete(base <> "/#{id}/share") |> response(204)

    assert %{"servers" => [%{"shared" => false}]} =
             authorized(bearer) |> get(base) |> json_response(200)

    assert [
             %{action: "mcp_server.shared", details: shared},
             %{action: "mcp_server.unshared", details: unshared}
           ] =
             Enum.filter(
               audit_events(),
               &(&1.action in ["mcp_server.shared", "mcp_server.unshared"])
             )

    for details <- [shared, unshared] do
      assert %{"thread_id" => thread_id, "host" => "mcp.example"} = details
      assert thread_id == thread.id
    end

    assert authorized(bearer)
           |> get("/api/accounts/team/threads/not-a-thread/mcp-servers")
           |> json_response(404)
  end

  test "a credential that no longer decrypts reads as disconnected, with a warning", %{
    bearer: bearer
  } do
    %{"server" => %{"id" => id}} =
      authorized(bearer)
      |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
      |> json_response(200)

    Repo.query!("UPDATE mcp_servers SET access_token = $1", ["sealed under another key"])

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :not_connected} = LuftServer.MCPServers.credentials("user:1", id)
      end)

    assert log =~ "MCP server credential could not be decrypted"
    refute log =~ "sealed under another key"
  end

  test "people Tuist no longer lets use Luft can't add personal servers", %{bearer: bearer} do
    stub_scope(true, ["1"])

    assert authorized(bearer)
           |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
           |> json_response(403)

    assert authorized(bearer) |> get("/api/me/mcp-servers") |> json_response(403)
    assert Repo.all(Server) == []
  end

  test "sign-ins to one server are limited", %{bearer: bearer} do
    %{"server" => %{"id" => id}} =
      authorized(bearer)
      |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
      |> json_response(200)

    for _ <- 1..10 do
      authorized(bearer) |> post("/api/me/mcp-servers/#{id}/authorize") |> json_response(200)
    end

    # Removing and adding the server again doesn't reset the count.
    authorized(bearer) |> delete("/api/me/mcp-servers/#{id}") |> response(204)

    %{"server" => %{"id" => readded}} =
      authorized(bearer)
      |> post("/api/me/mcp-servers", %{url: "https://mcp.example/mcp"})
      |> json_response(200)

    assert authorized(bearer)
           |> post("/api/me/mcp-servers/#{readded}/authorize")
           |> json_response(429)
  end

  # `team` is an organization; `user-<sub>` is each person's own account,
  # which Tuist refuses for people in `denied`.
  defp stub_scope(admin, denied \\ []) do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      ["Bearer upstream-" <> sub] = Plug.Conn.get_req_header(conn, "authorization")

      denied? = sub in denied

      case conn.request_path do
        "/api/accounts/team/luft-context" ->
          Req.Test.json(conn, %{
            user_id: String.to_integer(sub),
            account_id: 100,
            organization_id: 10,
            can_create_threads: admin,
            people: []
          })

        "/api/accounts/user-" <> _ when denied? ->
          conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{})

        "/api/accounts/user-" <> _ ->
          Req.Test.json(conn, %{
            user_id: String.to_integer(sub),
            account_id: 1000 + String.to_integer(sub),
            organization_id: nil,
            can_create_threads: true,
            people: []
          })
      end
    end)
  end

  # An MCP server at mcp.example whose authorization server is auth.example.
  defp stub_oauth(test, resource_name \\ nil) do
    Req.Test.stub(LuftServer.MCPServers, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case {conn.host, conn.request_path} do
        {"mcp.example", "/mcp"} ->
          conn
          |> Plug.Conn.put_resp_header(
            "www-authenticate",
            ~s(Bearer resource_metadata="https://mcp.example/.well-known/oauth-protected-resource")
          )
          |> Plug.Conn.send_resp(401, "")

        {"mcp.example", "/.well-known/oauth-protected-resource"} ->
          Req.Test.json(conn, %{
            resource: "https://mcp.example",
            resource_name: resource_name,
            authorization_servers: ["https://auth.example"]
          })

        {"auth.example", "/.well-known/oauth-authorization-server"} ->
          Req.Test.json(conn, %{
            issuer: "https://auth.example",
            authorization_endpoint: "https://auth.example/authorize",
            token_endpoint: "https://auth.example/token",
            registration_endpoint: "https://auth.example/register",
            code_challenge_methods_supported: ["S256"]
          })

        {"auth.example", "/register"} ->
          send(test, {:registered, Jason.decode!(body)})
          Req.Test.json(conn, %{client_id: "client-1"})

        {"auth.example", "/token"} ->
          send(test, {:exchanged, URI.decode_query(body)})
          Req.Test.json(conn, %{access_token: "access-1", token_type: "Bearer", expires_in: 3600})
      end
    end)
  end

  defp thread(attrs) do
    Repo.insert!(
      struct!(
        %Thread{
          account_handle: "team",
          request_id: Ecto.UUID.generate(),
          request_hash: <<1>>,
          title: "Test",
          goal: "hello",
          revision: 1,
          provider: "chatgpt",
          model: "model"
        },
        attrs
      )
    )
  end

  defp audit_events do
    Repo.all(
      from e in "audit_events",
        order_by: [asc: e.inserted_at],
        select: %{
          action: e.action,
          actor_sub: e.actor_sub,
          owner: e.owner,
          subject_id: type(e.subject_id, Ecto.UUID),
          details: e.details,
          inserted_at: type(e.inserted_at, :utc_datetime_usec)
        }
    )
  end

  defp other_bearer(sub), do: bearer(sub)

  defp authorized(bearer) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("accept", "application/json")
  end

  defp bearer(sub \\ "1") do
    verifier = String.duplicate("v", 43)

    request = %{
      "client_id" => NativeAuth.client_id(),
      "response_type" => "code",
      "redirect_uri" => "luft://oauth-callback",
      "state" => "state",
      "code_challenge_method" => "S256",
      "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)
    }

    {:ok, callback, _session} =
      NativeAuth.complete(
        %{
          claims: %{"sub" => sub, "preferred_username" => "user-" <> sub},
          tokens: %{
            "access_token" => "upstream-" <> sub,
            "refresh_token" => "refresh",
            "expires_in" => 3600
          }
        },
        request
      )

    params = callback |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    {:ok, credentials} =
      NativeAuth.exchange(%{
        "grant_type" => "authorization_code",
        "client_id" => NativeAuth.client_id(),
        "redirect_uri" => "luft://oauth-callback",
        "code" => params["code"],
        "code_verifier" => verifier
      })

    credentials.access_token
  end
end
