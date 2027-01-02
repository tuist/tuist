defmodule Atlas.Accounts.Agents.ConversationAgentTest do
  use Atlas.DataCase, async: true
  use Mimic

  import Atlas.MCP.ToolCase, only: [insert_account!: 0]

  alias Atlas.Accounts.Agents.ConversationAgent
  alias Atlas.Accounts.ConversationChecks
  alias Atlas.Agents.Sessions.Session
  alias Atlas.Agents.Sessions.TelemetryHandler
  alias Atlas.LLMs.PlugAdapter
  alias Atlas.LLMs.Runner

  @tag :capture_log
  test "native structured output reaches the verifier without saving the original message in agent history" do
    account = insert_account!()
    text = "Please send the invoice ASAP for the period ending 2027-06-30."
    message = %{id: Ecto.UUID.generate(), date: ~D[2027-05-01], speaker: "customer", text: text}

    item = %{
      anchor_id: message.id,
      anchor_quote: text,
      source_id: message.id,
      quote: text,
      number: 1,
      deliverable: "invoice",
      timing: "today",
      date: "",
      uncertain: false
    }

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"tools" => [%{"function" => %{"name" => name}}]} = JSON.decode!(body)
      assert body =~ text

      output =
        if body =~ "reviewed_through" do
          assert body =~ "candidates"
          %{items: [Map.put(item, :candidate, 1)], complete: true, reviewed_through: message.id}
        else
          %{items: [item]}
        end

      call = %{id: "call1", type: "function", function: %{name: name, arguments: JSON.encode!(output)}}
      reply = %{role: "assistant", content: nil, tool_calls: [call]}

      Req.Test.json(conn, %{
        id: "test",
        object: "chat.completion",
        created: 0,
        model: "atlas-default",
        choices: [%{index: 0, finish_reason: "tool_calls", message: reply}],
        usage: %{prompt_tokens: 1, completion_tokens: 1, total_tokens: 2}
      })
    end

    opts = Runner.client_opts(%{mode: :local})
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Runner, :client_opts, fn _ ->
      Keyword.put(opts, :llm_request_options, req_http_options: PlugAdapter.http_options(plug))
    end)

    assert {:ok, output} = ConversationAgent.extract(account.id, [message])
    assert {:ok, review} = ConversationAgent.adjudicate(account.id, [message], output["items"])
    assert {:ok, checks, true} = ConversationChecks.verify("email:#{message.id}", [message], output["items"], review)
    assert [%{check_on: ~D[2027-05-01], deadline: nil, reason: nil}] = Map.values(checks)
    assert [session, other] = Repo.all(from s in Session, where: s.account_id == ^account.id)

    for s <- [session, other] do
      assert s.prompt == "redacted"
      assert s.result == %{"redacted" => true}
    end

    # Emit in the sandbox owner since the runtime's telemetry task has no database checkout.
    TelemetryHandler.handle_event(
      [:condukt, :run, :stop],
      %{duration: 1},
      %{session_id: session.id, agent: ConversationAgent, result: output},
      nil
    )

    events = Repo.preload(session, :events).events
    assert Enum.any?(events, &(&1.metadata["redacted"] == true))
    refute inspect(events, limit: :infinity) =~ text
  end
end
