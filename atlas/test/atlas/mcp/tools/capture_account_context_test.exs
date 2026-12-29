defmodule Atlas.MCP.Tools.CaptureAccountContextTest do
  use Atlas.MCP.ToolCase
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.Accounts.Event
  alias Atlas.Accounts.Workers.ReconcileSales
  alias Atlas.Audit
  alias Atlas.Audit.Activity
  alias Atlas.MCP.Tools.CaptureAccountContext

  setup :verify_on_exit!

  setup do
    account = insert_account!()
    user = insert_user!()

    args = %{
      "account_id" => account.id,
      "submission_id" => "call:#{System.unique_integer([:positive])}",
      "occurred_at" => "2026-04-20T13:15:00+02:00",
      "summary" => "The buyer approved the budget."
    }

    %{account: account, conn: conn_for(user), args: args}
  end

  test "attributes one event and one job across retries by key and handle", %{account: account, conn: conn, args: args} do
    handle = insert_handle!(account)
    assert {:ok, receipt} = execute_tool(CaptureAccountContext, conn, args)
    assert receipt.status == "created"
    assert receipt.account_id == account.id
    assert receipt.submission_id == args["submission_id"]
    assert receipt.occurred_at == "2026-04-20T11:15:00Z"
    refute inspect(receipt) =~ args["summary"]

    for identifier <- [%{"account_key" => account.account_key}, %{"handle" => handle.handle}] do
      retry = args |> Map.delete("account_id") |> Map.merge(identifier)
      assert execute_tool(CaptureAccountContext, conn, retry) == {:ok, %{receipt | status: "duplicate"}}
    end

    event = Repo.get_by!(Event, account_id: account.id)
    assert event.id == receipt.event_id
    assert event.author_id == conn.assigns.current_user.id
    assert event.source == "account_context"
    assert event.body == args["summary"]
    assert event.metadata == %{}
    assert event.occurred_at == ~U[2026-04-20 11:15:00Z]
    assert Repo.reload!(account).latest_activity_at == event.occurred_at
    assert [_job] = all_enqueued(worker: ReconcileSales, args: %{"account_id" => account.id})
    audit = Repo.get_by!(Activity, action: "account_context.captured", target_id: event.id)
    assert audit.actor_id == event.author_id
    assert audit.metadata["account_id"] == account.id
    refute inspect(audit) =~ args["summary"]
  end

  test "Slack captures belong to the requester across audit, timeline and personal retries", %{args: args} do
    operator = insert_user!(%{scopes: ["accounts:write"]})
    requester = insert_user!(%{name: "Requester", scopes: ["accounts:write"]})

    claims = %{
      "slack_agent" => "systems",
      "slack_requester_user_id" => requester.id,
      "slack_requester_scopes" => ["accounts:write"]
    }

    conn = Plug.Conn.assign(conn_for(operator), :mcp_claims, claims)

    assert {:ok, receipt} =
             Audit.with_context(Audit.context_from_conn(conn, "slack"), fn ->
               execute_tool(CaptureAccountContext, conn, args)
             end)

    assert Repo.get!(Event, receipt.event_id).author_id == requester.id
    audit = Repo.get_by!(Activity, action: "account_context.captured", target_id: receipt.event_id)
    assert {audit.actor_id, audit.actor_email, audit.actor_name} == {requester.id, requester.email, requester.name}
    assert execute_tool(CaptureAccountContext, conn_for(requester), args) == {:ok, %{receipt | status: "duplicate"}}
    assert {:ok, %{status: "created"}} = execute_tool(CaptureAccountContext, conn_for(operator), args)
  end

  test "Slack never falls back to the operator for an unverifiable requester", %{args: args} do
    conn = Plug.Conn.assign(conn_for(insert_user!(%{scopes: ["accounts:write"]})), :audit_interface, "slack")
    assert {:error, _} = execute_tool(CaptureAccountContext, conn, args)

    for id <- [nil, "invalid", Atlas.UUIDv7.generate(), insert_user!(%{scopes: ["accounts:read"]}).id] do
      claims = %{
        "slack_agent" => "systems",
        "slack_requester_user_id" => id,
        "slack_requester_scopes" => ["accounts:write"]
      }

      assert {:error, _} = execute_tool(CaptureAccountContext, Plug.Conn.assign(conn, :mcp_claims, claims), args)
    end

    refute Repo.get_by(Event, account_id: args["account_id"])
    refute_enqueued(worker: ReconcileSales)
  end

  test "rejects reuse with different evidence or account", %{conn: conn, args: args} do
    assert {:ok, receipt} = execute_tool(CaptureAccountContext, conn, args)

    for change <- [
          %{"account_id" => insert_account!().id},
          %{"summary" => "Different"},
          %{"occurred_at" => "2026-04-19"}
        ] do
      assert {:error, message} = execute_tool(CaptureAccountContext, conn, Map.merge(args, change))
      assert message =~ "submission_id"
    end

    assert Repo.get!(Event, receipt.event_id).body == args["summary"]
    assert [_job] = all_enqueued(worker: ReconcileSales)
  end

  test "backdated date-only evidence does not regress latest activity", %{account: account, conn: conn, args: args} do
    account |> change(latest_activity_at: ~U[2026-05-02 11:00:00Z]) |> Repo.update!()

    assert {:ok, %{occurred_at: "2026-04-20T00:00:00Z"}} =
             execute_tool(CaptureAccountContext, conn, %{args | "occurred_at" => "2026-04-20"})

    assert Repo.reload!(account).latest_activity_at == ~U[2026-05-02 11:00:00Z]
    assert_enqueued(worker: ReconcileSales, args: %{"account_id" => account.id})
  end

  test "refuses anonymous, ambiguous, invalid or unminimized input", %{conn: conn, args: args} do
    assert {:error, _} = execute_tool(CaptureAccountContext, conn_for(nil), args)

    for invalid <- [
          Map.delete(args, "account_id"),
          Map.put(args, "handle", "extra"),
          %{args | "account_id" => "invalid"},
          Map.delete(args, "submission_id"),
          %{args | "submission_id" => " "},
          Map.delete(args, "occurred_at"),
          %{args | "occurred_at" => "2026-02-29"},
          %{args | "occurred_at" => "2026-04-20T11:00:00"},
          %{args | "summary" => " "},
          %{args | "summary" => String.duplicate("x", 1001)},
          %{args | "summary" => "A: hello\nB: hi"},
          Map.put(args, "transcript", "private"),
          Map.put(args, "author_id", insert_user!().id)
        ] do
      assert {:error, _} = execute_tool(CaptureAccountContext, conn, invalid)
    end

    refute Repo.get_by(Event, account_id: args["account_id"])
    refute_enqueued(worker: ReconcileSales)
  end

  test "a queue failure rolls back the event and latest activity", %{account: account, conn: conn, args: args} do
    expect(Oban, :insert, fn _job -> {:error, :unavailable} end)
    assert {:error, message} = execute_tool(CaptureAccountContext, conn, args)
    assert message =~ "Retry"
    refute Repo.get_by(Event, account_id: account.id)
    assert Repo.reload!(account).latest_activity_at == account.latest_activity_at
  end
end
