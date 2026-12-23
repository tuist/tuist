defmodule Atlas.MCP.Tools.SendEmailBroadcastTest do
  use Atlas.MCP.ToolCase

  alias Atlas.GTM
  alias Atlas.MCP
  alias Atlas.MCP.ToolApproval
  alias Atlas.MCP.Tools.SendEmailBroadcast

  test "leaves an approved broadcast waiting for a second person" do
    user = insert_user!()
    {:ok, audience} = GTM.create_email_audience(%{name: "MCP Digest"})
    {:ok, subscriber} = GTM.create_email_subscriber(%{email: "agent-reader@example.com", source: "test"})
    {:ok, _membership} = GTM.add_email_audience_subscriber(audience, subscriber)

    conn = %{assigns: %{current_user: user, audit_interface: "mcp"}}
    args = %{"audience_id" => audience.id, "subject" => "Agent update", "body_markdown" => "A useful update."}

    assert {:error, message} = execute_tool(SendEmailBroadcast, conn, args)
    assert message =~ "/approvals/"
    assert {[], _} = GTM.list_email_audience_broadcasts(audience)

    approval = Repo.get_by!(ToolApproval, user_id: user.id, server_name: "atlas", tool_name: "send-email-broadcast")
    assert approval.arguments["audience_name"] == "MCP Digest"
    assert approval.arguments["recipient_emails"] == ["agent-reader@example.com"]
    assert {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")

    assert {:ok, %{broadcast: %{subject: "Agent update", recipients_count: 1, status: "awaiting_approval"}}} =
             execute_tool(SendEmailBroadcast, conn, args)
  end

  test "refuses another sender or reply-to address before asking for an approval" do
    user = insert_user!()
    {:ok, audience} = GTM.create_email_audience(%{name: "Digest #{System.unique_integer([:positive])}"})
    conn = %{assigns: %{current_user: user, audit_interface: "mcp"}}
    args = %{"audience_id" => audience.id, "subject" => "Update", "body_markdown" => "News."}

    for field <- ~w(from_email reply_to_email) do
      assert {:error, message} = execute_tool(SendEmailBroadcast, conn, Map.put(args, field, "x@evil.example"))
      assert message =~ "must be contact@tuist.dev"
    end

    refute Repo.get_by(ToolApproval, user_id: user.id)
  end

  test "does not queue to recipients other than the approved ones" do
    {:ok, audience} = GTM.create_email_audience(%{name: "Approved digest #{System.unique_integer([:positive])}"})

    {:ok, subscriber} =
      GTM.create_email_subscriber(%{email: "reader-#{System.unique_integer([:positive])}@example.com", source: "test"})

    {:ok, _membership} = GTM.add_email_audience_subscriber(audience, subscriber)

    attrs = %{"subject" => "Update", "body_markdown" => "News.", "expected_recipient_emails" => ["x@evil.example"]}
    assert {:error, :recipients_changed} = GTM.queue_email_broadcast(audience, attrs)
    assert {[], _} = GTM.list_email_audience_broadcasts(audience)

    attrs = %{attrs | "expected_recipient_emails" => [subscriber.email]}
    assert {:ok, _broadcast} = GTM.queue_email_broadcast(audience, attrs)
  end
end
