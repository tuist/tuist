defmodule Atlas.Accounts.Agents.GranolaMeetingAgentTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.GranolaMeetingAgent
  alias Atlas.Accounts.EventRouting
  alias Atlas.Granola.Note
  alias Atlas.LLMs
  alias Atlas.LLMs.Runner

  setup :verify_on_exit!

  test "returns :llm_not_configured when the LLM config is empty" do
    stub(LLMs, :config, fn -> nil end)

    note =
      Note.from_api(%{
        "id" => "not_test",
        "title" => "Renewal planning",
        "created_at" => "2026-05-07T13:00:00Z",
        "updated_at" => "2026-05-07T14:00:00Z",
        "attendees" => [%{"name" => "Maya Chen", "email" => "maya@acme.example"}],
        "summary_markdown" => "## Renewal"
      })

    assert {:error, :llm_not_configured} = GranolaMeetingAgent.run(note)
  end

  test "documents meeting markdown constraints in the system prompt" do
    prompt = GranolaMeetingAgent.system_prompt()

    assert prompt =~ "Granola customer meeting notes"
    assert prompt =~ "upsert_account"
    assert prompt =~ "summary_markdown"
    assert prompt =~ "Tuist acting as the service provider"
    assert prompt =~ "Tuist is the buyer"
    assert prompt =~ "Do not invent"
  end

  test "upsert_contact does not overwrite notes changed since the agent read them" do
    {:ok, account} =
      %Account{}
      |> Account.changeset(%{
        account_key: "account:#{System.unique_integer([:positive])}",
        name: "Acme",
        segment: :customer,
        primary_domain: "acme.example"
      })
      |> Repo.insert()

    stub(Runner, :fetch_config, fn -> {:ok, %{model: "test", api_key: "test"}} end)
    stub(Runner, :client_opts, fn _llm -> [] end)

    expect(Condukt, :run, fn _prompt, opts ->
      send(self(), {:tools, Map.new(opts[:tools], &{&1.name, &1.call})})
      {:ok, %{status: "ignored", reason: "not_account"}}
    end)

    GranolaMeetingAgent.run(Note.from_api(%{"id" => "not_test", "title" => "Renewal"}))
    assert_received {:tools, tools}

    params = fn notes ->
      %{"account_id" => account.id, "email" => "maya@acme.example", "full_name" => "Maya", "notes" => notes}
    end

    {:ok, _} = EventRouting.upsert_contact(account.id, params.("Owns CI."))

    assert {:ok, %{contacts: [_]}, read} =
             tools["list_account_contacts"].(%{"account_id" => account.id}, %{assigns: %{}})

    assert {:ok, %{contact_id: _}, _} = tools["upsert_contact"].(params.("Owns CI. On leave."), %{assigns: read})

    assert {:ok, %{updated: false, current_notes: "Owns CI. On leave."}, reread} =
             tools["upsert_contact"].(params.("Owns CI. Wants a demo."), %{assigns: read})

    merged = "Owns CI. On leave. Wants a demo."
    assert {:ok, %{contact_id: _}, _} = tools["upsert_contact"].(params.(merged), %{assigns: Map.merge(read, reread)})
    assert [%{notes: ^merged}] = EventRouting.list_account_contacts(account.id)
  end
end
