defmodule Atlas.Accounts.Agents.EmailEventAgentTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.EmailEventAgent
  alias Atlas.Agents.Sessions
  alias Atlas.Inbox
  alias Atlas.Inbox.EmailParser
  alias Atlas.LLMs
  alias Atlas.LLMs.Runner

  test "returns :llm_not_configured when the LLM config is empty" do
    stub(LLMs, :config, fn -> nil end)

    email = %{
      subject: "Hello",
      message_id: nil,
      occurred_at: DateTime.utc_now(),
      from: [],
      to: [],
      cc: [],
      reply_to: [],
      participants: [],
      text_body: nil,
      envelope: %{}
    }

    assert {:error, :llm_not_configured} = EmailEventAgent.run(email)
  end

  test "documents service-provider account boundaries in the system prompt" do
    prompt = EmailEventAgent.system_prompt()

    assert prompt =~ "inbound customer emails"
    assert prompt =~ "Tuist acting as the service provider"
    assert prompt =~ "Tuist is the buyer"
    assert prompt =~ "not_account"
  end

  describe "tools" do
    setup do
      {:ok, account} =
        %Account{}
        |> Account.changeset(%{
          account_key: "account:#{System.unique_integer([:positive])}",
          name: "Acme",
          segment: :customer,
          primary_domain: "acme.example"
        })
        |> Repo.insert()

      email =
        "From: maya@acme.example\nTo: buyer@acme.example\nCc: mallory@evil.example\nSubject: Hi\n\nBody"
        |> EmailParser.parse(%{})
        |> Map.put(:trusted_addresses, ["maya@acme.example", "buyer@acme.example"])

      stub(Runner, :fetch_config, fn -> {:ok, %{model: "test", api_key: "test"}} end)
      stub(Runner, :client_opts, fn _llm -> [] end)

      stub(Sessions, :run, fn _module, _prompt, opts ->
        send(self(), {:tools, Map.new(opts[:tools], &{&1.name, &1})})
        {:ok, %{status: "ignored", reason: "not_account"}}
      end)

      EmailEventAgent.run(email)
      assert_received {:tools, tools}

      %{account: account, tools: tools}
    end

    test "find_account routes only by addresses the email's signatures vouch for", %{account: account, tools: tools} do
      ctx = %{assigns: %{}}

      {:ok, _victim} =
        %Account{}
        |> Account.changeset(%{
          account_key: "account:#{System.unique_integer([:positive])}",
          name: "Victim",
          segment: :customer,
          primary_domain: "victim.example"
        })
        |> Repo.insert()

      assert {:ok, %{found: false}} = tools["find_account"].call.(%{"emails" => ["CEO@victim.example"]}, ctx)

      assert {:ok, %{found: true, account: %{id: id}}, _assigns} =
               tools["find_account"].call.(%{"emails" => ["mallory@evil.example", "Buyer@acme.example"]}, ctx)

      assert id == account.id
    end

    test "upsert_contact creates contacts only from vouched-for addresses on the found account", %{
      account: account,
      tools: tools
    } do
      ctx = %{assigns: %{found_account_id: account.id}}
      upsert = tools["upsert_contact"].call

      assert {:ok, %{skipped: true}} =
               upsert.(%{"account_id" => account.id, "email" => "mallory@evil.example", "full_name" => "M"}, ctx)

      assert {:error, _} =
               upsert.(
                 %{"account_id" => Ecto.UUID.generate(), "email" => "buyer@acme.example", "full_name" => "B"},
                 ctx
               )

      assert {:ok, %{contact_id: _}, _assigns} =
               upsert.(%{"account_id" => account.id, "email" => "buyer@acme.example", "full_name" => "B"}, ctx)

      assert [%{email: "buyer@acme.example"}] = Inbox.list_account_contacts(account.id)
    end

    test "upsert_contact does not overwrite notes another email changed", %{account: account, tools: tools} do
      list = tools["list_account_contacts"].call
      upsert = tools["upsert_contact"].call
      notes = fn -> Map.new(Inbox.list_account_contacts(account.id), &{&1.email, &1.notes}) end

      params = fn name, notes ->
        %{"account_id" => account.id, "email" => "#{name}@acme.example", "full_name" => name, "notes" => notes}
      end

      ctx = %{assigns: %{found_account_id: account.id}}
      assert {:ok, %{contact_id: _}, _} = upsert.(params.("maya", "Owns CI."), ctx)
      assert {:ok, %{contact_id: _}, _} = upsert.(params.("buyer", "Signs."), ctx)

      # Two emails read the same notes, then both add to them.
      assert {:ok, %{contacts: [_, _]}, read} = list.(%{"account_id" => account.id}, ctx)
      ctx = %{assigns: Map.merge(ctx.assigns, read)}
      assert {:ok, %{contact_id: _}, wrote} = upsert.(params.("maya", "Owns CI. Asked for a quote."), ctx)

      assert {:ok, %{updated: false, current_notes: "Owns CI. Asked for a quote."}, reread} =
               upsert.(Map.put(params.("maya", "Owns CI. On leave."), "title", "CTO"), ctx)

      assert %{"maya@acme.example" => "Owns CI. Asked for a quote.", "buyer@acme.example" => "Signs."} = notes.()
      refute Enum.any?(Inbox.list_account_contacts(account.id), &(&1.title == "CTO"))

      # The refused email has now read the current notes, and can still update other contacts.
      merged = "Owns CI. Asked for a quote. On leave."
      retry = %{assigns: Map.merge(ctx.assigns, reread)}
      assert {:ok, %{contact_id: _}, _} = upsert.(params.("maya", merged), retry)
      assert {:ok, %{contact_id: _}, _} = upsert.(params.("buyer", "Signs. In Berlin."), retry)

      # The first email's own write counts as read, but not what came after it.
      first = %{assigns: Map.merge(ctx.assigns, wrote)}
      assert {:ok, %{updated: false, current_notes: ^merged}, _} = upsert.(params.("maya", "Owns CI."), first)

      # Changing only the title shows the current notes, so they count as read.
      assert {:ok, %{contact_id: _, notes: ^merged}, _} =
               upsert.(Map.delete(params.("maya", nil), "notes"), first)

      # An email that never read the notes cannot replace them, and blank notes do not clear them.
      unread = %{assigns: %{found_account_id: account.id}}
      assert {:ok, %{updated: false}, _} = upsert.(params.("maya", "New here."), unread)

      for blank <- [nil, "", " "] do
        assert {:ok, %{contact_id: _}, _} = upsert.(params.("maya", blank), unread)
      end

      assert notes.() == %{"maya@acme.example" => merged, "buyer@acme.example" => "Signs. In Berlin."}
    end

    test "store_email_event refuses an account find_account did not match", %{account: account, tools: tools} do
      params = %{"account_id" => account.id, "title" => "Forged", "summary" => "Forged."}

      assert {:error, _} = tools["store_email_event"].call.(params, %{assigns: %{}})
    end
  end
end
