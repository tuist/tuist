defmodule Atlas.Accounts.Agents.EmailEventAgentTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.Accounts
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

      assert {:ok, %{contact_id: _}} =
               upsert.(%{"account_id" => account.id, "email" => "buyer@acme.example", "full_name" => "B"}, ctx)

      assert [%{email: "buyer@acme.example"}] = Inbox.list_account_contacts(account.id)
    end

    test "upsert_contact adds to a contact's notes and never changes what is there", %{account: account, tools: tools} do
      ctx = %{assigns: %{found_account_id: account.id}}
      existing = "Owns CI.\n\n**Sep 7:** Approved the MSA.\n\n- Awaiting: PO"

      {:ok, contact} =
        Inbox.upsert_contact(account.id, %{
          "email" => "maya@acme.example",
          "full_name" => "Maya",
          "notes" => existing
        })

      upsert = fn notes ->
        params = %{"account_id" => account.id, "email" => "maya@acme.example", "full_name" => "Maya", "notes" => notes}
        assert {:ok, %{contact_id: _, notes: shown}} = tools["upsert_contact"].call.(params, ctx)
        assert %{notes: ^shown} = Repo.reload!(contact)
        shown
      end

      for blank <- [nil, "", " \n"], do: assert(upsert.(blank) == existing)

      # A model that shortens the notes, or starts them over, only adds text.
      assert upsert.("Owns CI. MSA approved.") == existing <> "\n\nOwns CI. MSA approved."
      added = upsert.("Sent the W-8.")
      assert added == existing <> "\n\nOwns CI. MSA approved.\n\nSent the W-8."

      # Notes handed back with an addition are not stored twice.
      assert upsert.(added) == added
      signed = added <> "\n\n**Oct 1:** Signed ✅\nNext: invoice"
      assert upsert.("**Oct 1:** Signed ✅\nNext: invoice\n\n" <> added) == signed

      # Long notes can still grow.
      long = String.duplicate("Größe. ", 10_000) <> "End."
      assert upsert.(long) == signed <> "\n\n" <> long
      assert upsert.("In Berlin.") == signed <> "\n\n" <> long <> "\n\nIn Berlin."

      # Changing another field leaves the notes alone.
      assert {:ok, %{title: "CTO", notes: notes}} =
               Inbox.upsert_contact(account.id, %{"email" => "maya@acme.example", "title" => "CTO"})

      assert notes == signed <> "\n\n" <> long <> "\n\nIn Berlin."
    end

    test "upsert_contact keeps a name and title that are filled in, and people can still change them", %{
      account: account,
      tools: tools
    } do
      {:ok, contact} =
        Accounts.create_contact(account, %{
          "email" => "maya@acme.example",
          "full_name" => "Maya Chen",
          "title" => "CTO"
        })

      # An old email shows a former role and no full name.
      old = %{
        "account_id" => account.id,
        "email" => "maya@acme.example",
        "full_name" => "maya",
        "title" => "Engineer",
        "notes" => "Sep 7: asked for a quote."
      }

      assert {:ok, _} = tools["upsert_contact"].call.(old, %{assigns: %{found_account_id: account.id}})

      assert %{full_name: "Maya Chen", title: "CTO", notes: "Sep 7: asked for a quote."} =
               contact = Repo.reload!(contact)

      assert {:ok, %{full_name: "Maya Lee", title: "Advisor"}} =
               Accounts.update_contact(contact, %{"full_name" => "Maya Lee", "title" => "Advisor"})
    end

    test "store_email_event refuses an account find_account did not match", %{account: account, tools: tools} do
      params = %{"account_id" => account.id, "title" => "Forged", "summary" => "Forged."}

      assert {:error, _} = tools["store_email_event"].call.(params, %{assigns: %{}})
    end
  end
end
