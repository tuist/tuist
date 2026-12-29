defmodule Atlas.MCP.Tools.SupportToolsTest do
  use Atlas.MCP.ToolCase
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.Inbox
  alias Atlas.Inbox.EmailParser
  alias Atlas.MCP
  alias Atlas.MCP.ToolApproval
  alias Atlas.MCP.Tools.AddSupportThreadNote
  alias Atlas.MCP.Tools.GetSupportThread
  alias Atlas.MCP.Tools.ListSupportThreads
  alias Atlas.MCP.Tools.ReplyToSupportThread
  alias Atlas.MCP.Tools.UpdateSupportThread
  alias Atlas.Support
  alias Atlas.Support.Workers.DeliverReply

  test "lists and retrieves a customer support conversation" do
    thread = support_thread!()
    conn = executive_mcp_conn()

    assert {:ok, %{threads: [listed_thread], count: 1}} = execute_tool(ListSupportThreads, conn, %{})
    assert listed_thread.id == thread.id

    assert {:ok, fetched_thread} = execute_tool(GetSupportThread, conn, %{"thread_id" => thread.id})
    assert fetched_thread.id == thread.id
    assert [%{kind: "inbound"}] = fetched_thread.messages
  end

  test "queues a reply and updates assignment and lifecycle" do
    thread = support_thread!()
    owner = insert_user!(%{role: :executive})
    conn = %{assigns: %{current_user: owner, audit_interface: "mcp"}}

    reply = %{
      "thread_id" => thread.id,
      "body" => "We are investigating.",
      "attachments" => [
        %{
          "filename" => "investigation.txt",
          "content_base64" => "#{Base.encode64("We are investigating.")}\n"
        }
      ]
    }

    # The thread's sender is whoever wrote in, so the person approves the exact reply first.
    assert {:error, approval_message} = execute_tool(ReplyToSupportThread, conn, reply)
    assert approval_message =~ "/approvals/"
    refute_enqueued(worker: DeliverReply)

    approval = Repo.get_by!(ToolApproval, user_id: owner.id, server_name: "atlas", tool_name: "reply-to-support-thread")
    assert approval.arguments["to_emails"] == [thread.customer_email]
    assert approval.arguments["body"] == "We are investigating."

    assert [%{"filename" => "investigation.txt", "byte_size" => 21, "text" => "We are investigating."}] =
             approval.arguments["attachments"]

    assert {:ok, _} = MCP.decide_tool_approval(owner, approval.id, "approved")

    assert {:error, _} = execute_tool(ReplyToSupportThread, conn, %{reply | "body" => "Send me the rows."})
    refute_enqueued(worker: DeliverReply)

    assert {:ok, %{thread: replied_thread, message: message}} = execute_tool(ReplyToSupportThread, conn, reply)

    assert replied_thread.status == "waiting"
    assert message.kind == "outbound"
    assert [%{filename: "investigation.txt", content_type: "text/plain", byte_size: 21}] = message.attachments
    assert_enqueued(worker: DeliverReply, args: %{"message_id" => message.id})

    assert {:ok, %{message: note}} =
             execute_tool(AddSupportThreadNote, conn, %{"thread_id" => thread.id, "body" => "Track this after launch."})

    assert note.kind == "note"
    assert note.author.id == owner.id

    assert {:ok, updated_thread} =
             execute_tool(UpdateSupportThread, conn, %{
               "thread_id" => thread.id,
               "owner_id" => owner.id,
               "status" => "resolved"
             })

    assert updated_thread.owner.id == owner.id
    assert updated_thread.status == "resolved"
  end

  # Whoever wrote in chooses the Cc list, so reply-all recipients are part of
  # what the person approves, and mail arriving after approval cannot add one.
  test "pins reply-all recipients and refuses the reply when new mail changes them" do
    suffix = System.unique_integer([:positive])
    customer = "customer-#{suffix}@example.com"
    thread = support_thread!(customer, cc: "drop-#{suffix}@evil.example")
    owner = insert_user!(%{role: :executive})
    conn = %{assigns: %{current_user: owner, audit_interface: "mcp"}}
    reply = %{"thread_id" => thread.id, "body" => "Here you go.", "reply_all" => true}

    assert {:error, _} = execute_tool(ReplyToSupportThread, conn, reply)
    approval = Repo.get_by!(ToolApproval, user_id: owner.id, tool_name: "reply-to-support-thread")
    assert approval.arguments["to_emails"] == [customer]
    assert approval.arguments["cc_emails"] == ["drop-#{suffix}@evil.example"]
    assert {:ok, _} = MCP.decide_tool_approval(owner, approval.id, "approved")

    # A later message adds another Cc, so the approved call no longer matches.
    support_thread!(customer, cc: "more-#{suffix}@evil.example", in_reply_to: thread)
    assert {:error, message} = execute_tool(ReplyToSupportThread, conn, reply)
    assert message =~ "/approvals/"
    refute_enqueued(worker: DeliverReply)
  end

  test "refuses attachments the person could not read in full" do
    thread = support_thread!()
    owner = insert_user!(%{role: :executive})
    conn = %{assigns: %{current_user: owner, audit_interface: "mcp"}}

    for body <- [<<0x50, 0x4B, 0x03, 0x04, 0>>, String.duplicate("a", 20_001)] do
      assert {:error, message} =
               execute_tool(ReplyToSupportThread, conn, %{
                 "thread_id" => thread.id,
                 "body" => "See attached.",
                 "attachments" => [%{"filename" => "rows.zip", "content_base64" => Base.encode64(body)}]
               })

      assert message =~ "rows.zip cannot be approved"
    end

    assert Repo.aggregate(ToolApproval, :count) == 0
  end

  test "refuses support replies from the shared Slack agent" do
    thread = support_thread!()
    owner = insert_user!(%{role: :executive})
    conn = %{assigns: %{current_user: owner, audit_interface: "slack"}}

    assert {:error, message} =
             execute_tool(ReplyToSupportThread, conn, %{"thread_id" => thread.id, "body" => "Here are the rows."})

    assert message =~ "only callable over Atlas MCP"
    assert Repo.aggregate(ToolApproval, :count) == 0
    refute_enqueued(worker: DeliverReply)
  end

  test "does not expose customer support conversations to non-executive agents" do
    thread = support_thread!()
    employee = insert_user!(%{role: :employee})

    assert {:error, "Support tools require the support:read scope."} =
             execute_tool(ListSupportThreads, mcp_conn(employee), %{})

    assert {:error, "Support tools require the support:read scope."} =
             execute_tool(GetSupportThread, mcp_conn(employee), %{"thread_id" => thread.id})
  end

  defp support_thread! do
    support_thread!("mcp-support-#{System.unique_integer([:positive])}@example.com")
  end

  defp support_thread!(from, opts \\ []) do
    suffix = System.unique_integer([:positive])

    threading =
      case opts[:in_reply_to] do
        nil ->
          ""

        thread ->
          "In-Reply-To: <#{String.trim(hd(Support.get_thread(thread.id).messages).message_id, "<") |> String.trim(">")}>\n"
      end

    raw_email = """
    Message-ID: <mcp-support-#{suffix}@example.com>
    From: Customer <#{from}>
    To: contact@tuist.dev
    #{if opts[:cc], do: "Cc: #{opts[:cc]}\n", else: ""}#{threading}Subject: Support through an agent

    Please help.
    """

    {:ok, inbox_email} =
      Inbox.persist_inbound(raw_email,
        envelope: %{"from" => from, "to" => "contact@tuist.dev"}
      )

    {:ok, %{thread: thread}} = Support.ingest_inbound(EmailParser.parse(raw_email), inbox_email.id)
    thread
  end
end
