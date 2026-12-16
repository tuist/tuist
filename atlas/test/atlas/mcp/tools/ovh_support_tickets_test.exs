defmodule Atlas.MCP.Tools.OVHSupportTicketsTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Automations.DomainRegistry
  alias Atlas.MCP
  alias Atlas.MCP.OAuthSession
  alias Atlas.MCP.Proxy.Config
  alias Atlas.MCP.Tools.CloseOVHSupportTicket
  alias Atlas.MCP.Tools.CreateOVHSupportTicket
  alias Atlas.MCP.Tools.GetOVHSupportTicket
  alias Atlas.MCP.Tools.ListOVHSupportTickets
  alias Atlas.MCP.Tools.ReplyOVHSupportTicket
  alias Atlas.Orbit.ToolPolicy

  setup :verify_on_exit!

  setup do
    stub(Config, :get, fn ->
      [servers: [%{"name" => "ovh-orders", "url" => "https://mcp.ovh.example/mcp/v1_me", "auth_type" => "oauth2"}]]
    end)

    owner = insert_user!()
    connect!(insert_user!(), "other-token")
    connect!(owner, "owner-token")
    ovh("owner-token")
    %{owner: owner, conn: agent_conn(owner)}
  end

  @open %{
    "ticketId" => 7002,
    "ticketNumber" => 789_792,
    "subject" => "Order 10133508 stuck in delivering",
    "state" => "open",
    "canBeClosed" => true
  }
  @closed %{"ticketId" => 7001, "ticketNumber" => 789_100, "subject" => "Old", "state" => "closed"}
  @create %{"subject" => "Order 10133508 stuck", "body" => "Still delivering since 26 Nov.", "product" => "dedicated"}

  test "lists the newest tickets with details and forwards OVH's filters", %{conn: conn} do
    assert {:ok, %{total: 2, tickets: [%{"ticketNumber" => 789_792, "state" => "open"}]}} =
             ListOVHSupportTickets.execute(conn, %{"status" => "open", "limit" => 1})

    assert_received {:list, %{"status" => "open"}}
    assert {:error, _} = ListOVHSupportTickets.execute(conn, %{"limit" => 51})
  end

  test "reads a ticket by its console number with messages oldest first", %{conn: conn} do
    assert {:ok, %{ticket: %{"ticketId" => 7002}, messages: [%{"from" => "customer"}, %{"from" => "support"}]}} =
             GetOVHSupportTicket.execute(conn, %{"ticketNumber" => 789_792})

    assert_received {:list, %{"ticketNumber" => "789792"}}
    assert {:error, _} = GetOVHSupportTicket.execute(conn, %{})
  end

  test "opens a ticket with the caller's own session only after they approve that exact call", %{
    owner: owner,
    conn: conn
  } do
    assert {:error, message} = CreateOVHSupportTicket.execute(conn, @create)

    assert [%{id: id, server_name: "ovh-orders", tool_name: "create-support-ticket"}] =
             MCP.list_pending_tool_approvals(owner)

    assert message =~ "/approvals/#{id}"
    refute_received {:post, _, _}

    assert {:ok, _} = MCP.decide_tool_approval(owner, id, "approved")
    assert {:ok, %{"ticketId" => 7003, "ticketNumber" => 789_900}} = CreateOVHSupportTicket.execute(conn, @create)
    assert_received {:post, "/1.0/support/tickets/create", @create}

    # The approval is spent; opening it again needs a new one.
    assert {:error, _} = CreateOVHSupportTicket.execute(conn, @create)
    refute_received {:post, _, _}
  end

  test "replies and closes only after approval, and never asks to approve what OVH would refuse", %{
    owner: owner,
    conn: conn
  } do
    reply = %{"ticketId" => 7002, "body" => "Any update?"}
    approve_next!(owner, ReplyOVHSupportTicket, reply)
    assert {:ok, %{replied: true, ticketNumber: 789_792}} = ReplyOVHSupportTicket.execute(conn, reply)
    assert_received {:post, "/1.0/support/tickets/7002/reply", %{"body" => "Any update?"}}

    approve_next!(owner, CloseOVHSupportTicket, %{"ticketId" => 7002})
    assert {:ok, %{changed: true}} = CloseOVHSupportTicket.execute(conn, %{"ticketId" => 7002})
    assert_received {:post, "/1.0/support/tickets/7002/close", _}

    assert {:ok, %{changed: false}} = CloseOVHSupportTicket.execute(conn, %{"ticketId" => 7001})
    assert {:error, message} = ReplyOVHSupportTicket.execute(conn, %{"ticketId" => 7001, "body" => "Hi"})
    assert message =~ "closed"
    assert MCP.list_pending_tool_approvals(owner) == []
    refute_received {:post, _, _}
  end

  test "a session OVH refuses names the IAM actions it needs", %{conn: conn} do
    stub_http(fn conn -> Plug.Conn.send_resp(conn, 403, "") end)

    assert {:error, message} = ListOVHSupportTickets.execute(conn, %{})
    assert message =~ "HTTP 403"
    assert message =~ "account:apiovh:support/tickets/*"
  end

  test "shared identities cannot use them, and Orbit and Automation never mount them", %{owner: owner} do
    slack = %{assigns: %{current_user: owner, audit_interface: "slack"}}

    for {tool, args} <- [{ListOVHSupportTickets, %{}}, {GetOVHSupportTicket, %{"ticketId" => 7002}}] do
      assert {:error, message} = tool.execute(slack, args)
      assert message =~ "shared Slack"
    end

    for {tool, args} <- [
          {CreateOVHSupportTicket, @create},
          {ReplyOVHSupportTicket, %{"ticketId" => 7002, "body" => "Hi"}},
          {CloseOVHSupportTicket, %{"ticketId" => 7002}}
        ] do
      assert {:error, message} = tool.execute(slack, args)
      assert message =~ "only callable over Atlas MCP"
    end

    for tool <- [
          ListOVHSupportTickets,
          GetOVHSupportTicket,
          CreateOVHSupportTicket,
          ReplyOVHSupportTicket,
          CloseOVHSupportTicket
        ] do
      assert tool.name() in ToolPolicy.never()
      assert Map.has_key?(DomainRegistry.exclusions(), tool.name())
    end

    assert MCP.list_pending_tool_approvals(owner) == []
    refute_received {:post, _, _}
  end

  defp agent_conn(user), do: %{assigns: %{current_user: user, audit_interface: "mcp"}}

  defp approve_next!(owner, tool, args) do
    assert {:error, _} = tool.execute(agent_conn(owner), args)
    [%{id: id}] = MCP.list_pending_tool_approvals(owner)
    {:ok, _} = MCP.decide_tool_approval(owner, id, "approved")
  end

  defp connect!(user, token) do
    %OAuthSession{user_id: user.id, server_name: "ovh-orders"}
    |> OAuthSession.changeset(%{
      access_token: token,
      expires_at: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
    })
    |> Repo.insert!()
  end

  # A fake of OVH's /support API holding one open and one closed ticket.
  defp ovh(token) do
    stub_http(fn conn ->
      assert ["Bearer #{token}"] == Plug.Conn.get_req_header(conn, "authorization")
      conn = Plug.Conn.fetch_query_params(conn)

      case {conn.method, conn.request_path} do
        {"GET", "/1.0/support/tickets"} ->
          send(self(), {:list, conn.query_params})

          case conn.query_params do
            %{"ticketNumber" => "789792"} -> Req.Test.json(conn, [7002])
            _ -> Req.Test.json(conn, [7001, 7002])
          end

        {"GET", "/1.0/support/tickets/7002"} ->
          Req.Test.json(conn, @open)

        {"GET", "/1.0/support/tickets/7001"} ->
          Req.Test.json(conn, @closed)

        {"GET", "/1.0/support/tickets/7002/messages"} ->
          Req.Test.json(conn, [
            %{"messageId" => 2, "from" => "support", "creationDate" => "2026-11-30T11:00:00Z", "body" => "Checking."},
            %{"messageId" => 1, "from" => "customer", "creationDate" => "2026-11-30T10:22:00Z", "body" => "Stuck."}
          ])

        {"POST", path} ->
          post(conn, path)
      end
    end)
  end

  defp post(conn, path) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    send(self(), {:post, path, if(body != "", do: JSON.decode!(body))})

    if path == "/1.0/support/tickets/create",
      do: Req.Test.json(conn, %{"ticketId" => 7003, "ticketNumber" => 789_900, "messageId" => 9}),
      else: Req.Test.json(conn, nil)
  end

  defp stub_http(plug), do: stub(Req, :request, fn opts -> Req.request(Req.new(Keyword.put(opts, :plug, plug)), []) end)
end
