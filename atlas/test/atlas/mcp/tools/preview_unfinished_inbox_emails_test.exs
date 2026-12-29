defmodule Atlas.MCP.Tools.PreviewUnfinishedInboxEmailsTest do
  use Atlas.MCP.ToolCase

  alias Atlas.Inbox.InboxEmail
  alias Atlas.MCP.Tools.PreviewUnfinishedInboxEmails

  test "lists unfinished mail with the reason it would be refused" do
    row =
      %{raw_email: "From: ada@example.com\nSubject: Hi\n\nBody", received_at: DateTime.utc_now(:second)}
      |> InboxEmail.create_changeset()
      |> Repo.insert!()

    assert {:ok, %{emails: [email], total_count: 1}} =
             execute_tool(PreviewUnfinishedInboxEmails, executive_mcp_conn(), %{"status" => "pending"})

    assert %{subject: "Hi", from: ["ada@example.com"], result: "unverified", account_id: nil} = email
    assert email.id == row.id
  end

  test "requires admin, account and support read access" do
    for scopes <- [~w(accounts:read support:read), ~w(admin:read support:read), ~w(admin:read accounts:read)] do
      conn = mcp_conn(insert_user!(%{scopes: scopes}))
      assert {:error, message} = execute_tool(PreviewUnfinishedInboxEmails, conn, %{"status" => "pending"})
      assert message =~ "scope"
    end
  end
end
