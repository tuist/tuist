defmodule LuftServerWeb.AISubscriptionsControllerTest do
  use LuftServerWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.ChannelTest
  import Phoenix.ConnTest, except: [connect: 2, connect: 3]

  alias LuftServer.AISubscriptions.Subscription
  alias LuftServer.NativeAuth
  alias LuftServer.Repo
  alias LuftServerWeb.ConversationsSocket

  @endpoint LuftServerWeb.Endpoint

  setup do
    Req.Test.set_req_test_to_shared()
    stub_openai("ada@example.com")
    stub_luft_access(true)
    %{bearer: bearer()}
  end

  # OpenAI's device authorization, approving at once as the ChatGPT account `email`.
  defp stub_openai(email) do
    pid = self()

    Req.Test.stub(LuftServer.OpenAI, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(pid, {:openai, conn.request_path, body})

      case conn.request_path do
        "/api/accounts/deviceauth/usercode" ->
          Req.Test.json(conn, %{device_auth_id: "device-1", user_code: "ABCD-EFGH", interval: 5})

        "/api/accounts/deviceauth/token" ->
          Req.Test.json(conn, %{authorization_code: "code", code_verifier: "verifier"})

        "/oauth/token" ->
          Req.Test.json(conn, %{
            access_token: LuftServer.FakeOpenAI.token(),
            refresh_token: "refresh",
            id_token:
              "header." <>
                Base.url_encode64(Jason.encode!(%{"email" => email}),
                  padding: false
                ) <> ".signature",
            expires_in: 3600
          })
      end
    end)
  end

  test "people Tuist no longer lets use Luft can neither read nor change subscriptions", %{
    bearer: bearer
  } do
    stub_luft_access(false)

    assert authorized(bearer) |> get("/api/me/ai-subscriptions") |> json_response(403)

    assert authorized(bearer)
           |> post("/api/me/ai-subscriptions/chatgpt/login")
           |> json_response(403)

    refute_received {:openai, _, _}

    {:ok, socket} = connect(ConversationsSocket, %{}, connect_info: %{auth_token: bearer})
    assert {:error, _} = subscribe_and_join(socket, "ai_subscriptions")
  end

  test "changes made through Luft are saved and reach the person's open channels at once", %{
    bearer: bearer
  } do
    {:ok, socket} = connect(ConversationsSocket, %{}, connect_info: %{auth_token: bearer})

    assert {:ok, %{subscriptions: [%{"connected" => false}, %{"connected" => false}]}, _joined} =
             subscribe_and_join(socket, "ai_subscriptions")

    conn = authorized(bearer)

    assert %{"message" => _} =
             conn
             |> put("/api/me/ai-subscriptions/claude", %{token: "nope"})
             |> json_response(422)

    refute_push "snapshot", _

    token = "sk-ant-oat01-" <> String.duplicate("a", 40)

    assert %{"subscriptions" => subscriptions} =
             conn
             |> put("/api/me/ai-subscriptions/claude", %{token: token})
             |> json_response(200)

    # Luft says which subscriptions can run its threads: Claude's can't.
    # A Claude token names no account.
    assert %{"connected" => true, "runs_threads" => false, "account" => nil} =
             provider(subscriptions, "claude")

    assert_push "snapshot", %{subscriptions: pushed}
    assert provider(pushed, "claude")["connected"]
    # Saved encrypted, never as the token itself.
    refute raw_columns_contain?(token)

    assert %{"login_id" => login_id, "user_code" => "ABCD-EFGH"} =
             authorized(bearer)
             |> post("/api/me/ai-subscriptions/chatgpt/login")
             |> json_response(200)

    assert_received {:openai, "/api/accounts/deviceauth/usercode", body}
    assert Jason.decode!(body) == %{"client_id" => "test-chatgpt-client"}

    # OpenAI's polling interval holds back the first poll.
    assert %{"status" => "pending"} = poll(bearer, login_id)
    refute_received {:openai, "/api/accounts/deviceauth/token", _}

    Repo.update_all(Subscription,
      set: [next_poll_at: DateTime.add(DateTime.utc_now(:second), -1)]
    )

    assert %{"status" => "connected"} = poll(bearer, login_id)
    assert_push "snapshot", %{subscriptions: pushed}
    # The ChatGPT account it signed in as shows, from OpenAI's ID token.
    assert %{"connected" => true, "runs_threads" => true, "account" => "ada@example.com"} =
             provider(pushed, "chatgpt")

    # The sign-in finished, so there is nothing left to cancel.
    assert authorized(bearer)
           |> delete("/api/me/ai-subscriptions/chatgpt/login?login_id=#{login_id}")
           |> json_response(404)

    assert %{"subscriptions" => _} =
             authorized(bearer) |> delete("/api/me/ai-subscriptions/claude") |> json_response(200)

    assert_push "snapshot", %{subscriptions: pushed}
    refute provider(pushed, "claude")["connected"]
    assert provider(pushed, "chatgpt")["connected"]

    assert authorized(bearer) |> delete("/api/me/ai-subscriptions/other") |> json_response(404)
    # Disconnecting what isn't connected changes nothing, so it records nothing.
    assert authorized(bearer) |> delete("/api/me/ai-subscriptions/claude") |> json_response(200)

    # Each change is recorded with who made it, never with a credential.
    assert [
             %{action: "ai_subscription.connected", details: %{"provider" => "claude"}},
             %{action: "ai_subscription.connected", details: %{"provider" => "chatgpt"}},
             %{action: "ai_subscription.disconnected", details: %{"provider" => "claude"}}
           ] = events = audit_events()

    assert Enum.all?(events, &match?(%{actor_sub: "1", owner: "user:1"}, &1))
    refute inspect(events) =~ token
    refute inspect(events) =~ LuftServer.FakeOpenAI.token()
  end

  test "people connect several subscriptions of a provider, name them and disconnect one", %{
    bearer: bearer
  } do
    token = fn char -> "sk-ant-oat01-" <> String.duplicate(char, 40) end
    authorized(bearer) |> put("/api/me/ai-subscriptions/claude", %{token: token.("a")})
    Repo.update_all(Subscription, set: [inserted_at: ~U[2025-01-01 00:00:00Z]])

    assert %{"connections" => [first, second]} =
             authorized(bearer)
             |> put("/api/me/ai-subscriptions/claude", %{token: token.("b")})
             |> json_response(200)

    assert %{"provider" => "claude", "name" => nil, "connected" => true} = first
    assert %{"provider" => "claude", "connected" => true} = second

    assert %{"connections" => [%{"name" => "Work"}, %{"name" => nil}]} =
             authorized(bearer)
             |> patch("/api/me/ai-subscriptions/#{first["id"]}", %{name: "  Work "})
             |> json_response(200)

    assert authorized(bearer)
           |> patch("/api/me/ai-subscriptions/#{first["id"]}", %{name: "two\nlines"})
           |> json_response(422)

    # Two ChatGPT accounts; threads run on the one connected first.
    connect_chatgpt(bearer)
    # Timestamps have one-second precision; these were added a while ago.
    Repo.update_all(from(s in Subscription, where: s.provider == :chatgpt),
      set: [inserted_at: ~U[2026-01-01 00:00:00Z]]
    )

    stub_openai("grace@example.com")
    connect_chatgpt(bearer)

    assert %{"connections" => connections, "subscriptions" => summary} =
             authorized(bearer) |> get("/api/me/ai-subscriptions") |> json_response(200)

    assert [
             %{"account" => "ada@example.com", "runs_threads" => true},
             %{"account" => "grace@example.com", "runs_threads" => false} = grace
           ] = Enum.filter(connections, &(&1["provider"] == "chatgpt"))

    assert %{"connected" => true, "account" => "ada@example.com"} = provider(summary, "chatgpt")

    # Signing in again as Grace renews her subscription, keeping its name,
    # instead of adding another.
    assert %{"connections" => renamed} =
             authorized(bearer)
             |> patch("/api/me/ai-subscriptions/#{grace["id"]}", %{name: "Personal"})
             |> json_response(200)

    assert %{"name" => "Personal"} = Enum.find(renamed, &(&1["id"] == grace["id"]))
    connect_chatgpt(bearer)

    assert %{"connections" => after_again} =
             authorized(bearer) |> get("/api/me/ai-subscriptions") |> json_response(200)

    assert [_ada, %{"id" => id, "name" => "Personal"}] =
             Enum.filter(after_again, &(&1["provider"] == "chatgpt"))

    assert id == grace["id"]

    # Disconnecting one leaves the others; threads keep running on Ada's.
    assert %{"connections" => left} =
             authorized(bearer)
             |> delete("/api/me/ai-subscriptions/#{first["id"]}")
             |> json_response(200)

    assert Enum.sort(Enum.map(left, & &1["id"])) ==
             Enum.sort(Enum.map(connections, & &1["id"]) -- [first["id"]])

    assert {:ok, %{access_token: chatgpt_token}} =
             LuftServer.AISubscriptions.credentials("1", :chatgpt)

    assert chatgpt_token == LuftServer.FakeOpenAI.token()

    assert {:ok, %{access_token: claude_token}} =
             LuftServer.AISubscriptions.credentials("1", :claude)

    assert claude_token == token.("b")
  end

  test "a credential that no longer decrypts reads as disconnected, with a warning", %{
    bearer: bearer
  } do
    token = "sk-ant-oat01-" <> String.duplicate("a", 40)
    authorized(bearer) |> put("/api/me/ai-subscriptions/claude", %{token: token})
    Repo.query!("UPDATE ai_subscriptions SET access_token = $1", ["sealed under another key"])

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :not_connected} = LuftServer.AISubscriptions.credentials("1", :claude)
      end)

    assert log =~ "AI subscription credential could not be decrypted"
    refute log =~ "sealed under another key"
  end

  test "a cancelled ChatGPT sign-in can no longer connect", %{bearer: bearer} do
    assert %{"login_id" => login_id} =
             authorized(bearer)
             |> post("/api/me/ai-subscriptions/chatgpt/login")
             |> json_response(200)

    assert authorized(bearer)
           |> delete("/api/me/ai-subscriptions/chatgpt/login?login_id=#{login_id}")
           |> response(204)

    assert authorized(bearer)
           |> post("/api/me/ai-subscriptions/chatgpt/login/poll", %{login_id: login_id})
           |> json_response(404)

    assert %{"subscriptions" => subscriptions} =
             authorized(bearer) |> get("/api/me/ai-subscriptions") |> json_response(200)

    refute provider(subscriptions, "chatgpt")["connected"]
  end

  test "ChatGPT sign-ins are limited per person", %{bearer: bearer} do
    for _attempt <- 1..5 do
      authorized(bearer) |> post("/api/me/ai-subscriptions/chatgpt/login") |> json_response(200)
    end

    # Disconnecting drops the subscription row but not the count.
    authorized(bearer) |> delete("/api/me/ai-subscriptions/chatgpt") |> json_response(200)

    assert authorized(bearer)
           |> post("/api/me/ai-subscriptions/chatgpt/login")
           |> json_response(429)
  end

  # Tuist's personal account context: 404 once the person is deactivated or
  # loses Luft.
  defp stub_luft_access(allowed) do
    Req.Test.stub(LuftServer.Tuist, fn conn ->
      assert conn.request_path == "/api/accounts/one/luft-context"

      if allowed do
        Req.Test.json(conn, %{
          user_id: 1,
          account_id: 1,
          organization_id: nil,
          can_create_threads: true,
          people: []
        })
      else
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{message: "Not found."})
      end
    end)
  end

  defp connect_chatgpt(bearer) do
    assert %{"login_id" => login_id} =
             authorized(bearer)
             |> post("/api/me/ai-subscriptions/chatgpt/login")
             |> json_response(200)

    Repo.update_all(Subscription,
      set: [next_poll_at: DateTime.add(DateTime.utc_now(:second), -1)]
    )

    assert %{"status" => "connected"} = poll(bearer, login_id)
  end

  defp poll(bearer, login_id) do
    authorized(bearer)
    |> post("/api/me/ai-subscriptions/chatgpt/login/poll", %{login_id: login_id})
    |> json_response(200)
  end

  defp raw_columns_contain?(value) do
    %{rows: rows} =
      Repo.query!("SELECT access_token, refresh_token FROM ai_subscriptions")

    rows |> List.flatten() |> Enum.any?(&(is_binary(&1) and String.contains?(&1, value)))
  end

  defp audit_events do
    Repo.all(
      from e in "audit_events",
        order_by: [asc: e.inserted_at],
        select: %{action: e.action, actor_sub: e.actor_sub, owner: e.owner, details: e.details}
    )
  end

  defp provider(subscriptions, name), do: Enum.find(subscriptions, &(&1["provider"] == name))

  defp authorized(bearer) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("accept", "application/json")
  end

  defp bearer do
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
          claims: %{"sub" => "1", "preferred_username" => "one"},
          tokens: %{
            "access_token" => "upstream-secret",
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
