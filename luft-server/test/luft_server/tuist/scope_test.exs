defmodule LuftServer.Tuist.ScopeTest do
  # The cache tests change the node's configuration.
  use LuftServerWeb.ConnCase, async: false

  alias LuftServer.Sessions
  alias LuftServer.Tuist.Scope

  setup do
    {:ok, _cookie, session} =
      Sessions.create(%{
        claims: %{"sub" => "42", "preferred_username" => "person"},
        tokens: %{
          "access_token" => "upstream-access",
          "refresh_token" => "upstream-refresh",
          "expires_in" => 3600
        }
      })

    %{session: session}
  end

  test "resolves fresh identity and permissions through the escrowed upstream grant", %{
    session: session
  } do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      assert conn.request_path == "/api/accounts/team/luft-context"
      assert get_req_header(conn, "authorization") == ["Bearer upstream-access"]
      Req.Test.json(conn, body())
    end)

    assert {:ok,
            %Scope{
              user_id: 42,
              account_id: 123,
              organization_id: 789,
              can_create_threads: false,
              people: [%{id: 42, handle: "person", active: true}]
            }} = Scope.load(session, "team")
  end

  test "does not turn upstream failures or mismatched identities into an authorized scope", %{
    session: session
  } do
    for {status, body, error} <- [
          {401, %{}, :unauthorized},
          {403, %{}, :not_found},
          {404, %{}, :not_found},
          {503, %{}, :tuist_unavailable},
          {200, Map.put(body(), :user_id, 43), :tuist_unavailable},
          {200, Map.put(body(), :can_create_threads, "true"), :tuist_unavailable}
        ] do
      Req.Test.stub(LuftServer.Tuist, fn conn ->
        conn |> put_status(status) |> Req.Test.json(body)
      end)

      assert {:error, ^error} = Scope.load(session, "team")
    end
  end

  describe "with the node's cache on" do
    setup %{session: session} do
      Application.put_env(:luft_server, :scope_cache_ttl_ms, 30_000)
      on_exit(fn -> Application.put_env(:luft_server, :scope_cache_ttl_ms, 0) end)
      test = self()

      # Tuist answers yes until a test sets `:refuse`, and reports every request.
      Req.Test.stub(LuftServer.Tuist, fn conn ->
        send(test, {:asked, conn.request_path, get_req_header(conn, "authorization")})

        case Process.get({:refuse, conn.request_path}) do
          nil -> Req.Test.json(conn, body())
          status -> conn |> put_status(status) |> Req.Test.json(%{})
        end
      end)

      %{session: session}
    end

    test "a second load within the bound does not ask Tuist", %{session: session} do
      assert {:ok, scope} = Scope.load(session, "team")
      assert_received {:asked, "/api/accounts/team/luft-context", _}

      assert {:ok, ^scope} = Scope.load(session, "team")
      refute_received {:asked, _, _}
    end

    test "another account and another sign-in of the same person ask Tuist themselves", %{
      session: session
    } do
      assert {:ok, _} = Scope.load(session, "team")
      assert_received {:asked, "/api/accounts/team/luft-context", _}

      assert {:ok, _} = Scope.load(session, "other")
      assert_received {:asked, "/api/accounts/other/luft-context", _}

      {:ok, _cookie, second} =
        Sessions.create(%{
          claims: %{"sub" => "42", "preferred_username" => "person"},
          tokens: %{
            "access_token" => "second-access",
            "refresh_token" => "second-refresh",
            "expires_in" => 3600
          }
        })

      assert {:ok, _} = Scope.load(second, "team")
      assert_received {:asked, "/api/accounts/team/luft-context", ["Bearer second-access"]}
    end

    test "a fresh load asks Tuist, and its refusal ends the cached yes", %{session: session} do
      assert {:ok, _} = Scope.load(session, "team")
      assert_received {:asked, _, _}

      assert {:ok, _} = Scope.load(session, "team", fresh: true)
      assert_received {:asked, _, _}

      Process.put({:refuse, "/api/accounts/team/luft-context"}, 404)
      assert {:error, :not_found} = Scope.load(session, "team", fresh: true)
      assert_received {:asked, _, _}

      assert {:error, :not_found} = Scope.load(session, "team")
      assert_received {:asked, _, _}
    end

    test "a refusal is never cached, and an unreachable Tuist does not end a cached yes", %{
      session: session
    } do
      Process.put({:refuse, "/api/accounts/team/luft-context"}, 403)
      assert {:error, :not_found} = Scope.load(session, "team")
      assert_received {:asked, _, _}

      Process.delete({:refuse, "/api/accounts/team/luft-context"})
      assert {:ok, scope} = Scope.load(session, "team")
      assert_received {:asked, _, _}

      Process.put({:refuse, "/api/accounts/team/luft-context"}, 503)
      assert {:error, :tuist_unavailable} = Scope.load(session, "team", fresh: true)
      assert {:ok, ^scope} = Scope.load(session, "team")
    end
  end

  defp body do
    %{
      user_id: 42,
      account_id: 123,
      organization_id: 789,
      can_create_threads: false,
      people: [%{id: 42, handle: "person", active: true}]
    }
  end
end
