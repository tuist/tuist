defmodule Atlas.Accounts.Workers.SuperviseObligationsTest do
  use Atlas.MCP.ToolCase
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  import Atlas.MCP.ToolCase, except: [insert_account!: 0, insert_account!: 1]

  alias Atlas.Accounts.Agents.ConversationAgent
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.ShadowObligation
  alias Atlas.Accounts.ShadowObligationCheck
  alias Atlas.Accounts.Term
  alias Atlas.Accounts.Workers.DetectConversation
  alias Atlas.Accounts.Workers.ReviewTrial
  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Accounts.Workers.SalesAlert.Config
  alias Atlas.Accounts.Workers.SuperviseObligations
  alias Atlas.Agents.Sessions
  alias Atlas.Audit.Activity
  alias Atlas.Documents.Document
  alias Atlas.Documents.DocumentPage
  alias Atlas.Inbox
  alias Atlas.Inbox.EmailParser
  alias Atlas.LLMs.Runner
  alias Atlas.MCP.ToolCase
  alias Atlas.MCP.Tools.GetSalesNudge
  alias Atlas.MCP.Tools.GetShadowObligations
  alias Atlas.Slack

  setup_all do
    Mimic.copy(Config)
  end

  # Customers have no open sale unless a test gives them a stage, so each test sees only its own checks.
  defp insert_account!(attrs \\ %{}), do: ToolCase.insert_account!(Map.put_new(attrs, :segment, :customer))

  defp report(account) do
    assert {:ok, report} = execute_tool(GetShadowObligations, nil, %{"account_id" => account.id})
    report
  end

  defp sweep(account) do
    {root, members} = Enum.find(SalesReview.groups(), fn {_, group} -> Enum.any?(group, &(&1.id == account.id)) end)
    assert :ok = perform_job(SuperviseObligations, %{root: root, members: Enum.map(members, & &1.id)})
    report(account)
  end

  defp detect(account, thread, extract, review \\ &confirm/2) do
    assert "conversation_unverified" in sweep(account).gaps
    args = %{"account_id" => account.id, "thread" => thread}
    assert_enqueued(worker: DetectConversation, args: args)
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Sessions, :run, fn ConversationAgent, _, opts ->
      assert opts[:max_turns] == 1
      assert opts[:load_project_instructions] == false
      assert ConversationAgent.tools() == []

      case opts[:input] do
        %{messages: messages, candidates: items} -> review.(messages, items)
        %{messages: messages} -> extract.(messages)
      end
    end)

    perform_job(DetectConversation, args)
  end

  defp confirm(messages, items) do
    reviewed = Enum.with_index(items, fn item, index -> Map.put(item, "candidate", index + 1) end)
    {:ok, %{"items" => reviewed, "complete" => true, "reviewed_through" => List.last(messages).id}}
  end

  defp proposal(anchor, source, label, timing, number \\ 1) do
    %{
      "anchor_id" => anchor.id,
      "anchor_quote" => anchor.text,
      "source_id" => source.id,
      "quote" => source.text,
      "deliverable" => label,
      "timing" => timing,
      "number" => number,
      "date" => "",
      "uncertain" => false
    }
  end

  defp mail(account, id, parent, days, text, buyer \\ "buyer@example.org") do
    insert_event!(account, %{
      source: "email",
      kind: "email",
      occurred_at: DateTime.add(DateTime.utc_now(), -days, :day),
      metadata: %{
        "from" => [%{"email" => "sales@tuist.dev"}],
        "to" => [%{"email" => buyer}],
        "message_id" => id,
        "in_reply_to" => parent,
        "conversation_text" => text
      }
    })
  end

  test "agreement between empty reviews cannot hide an explicit promise" do
    account = insert_account!()
    first = mail(account, "first", nil, 0, "I will send invoice #1 tomorrow.")
    empty = fn _ -> {:ok, %{"items" => []}} end
    assert {:error, :conversation_unverified} = detect(account, "email:#{first.id}", empty)
    assert "conversation_unverified" in sweep(account).gaps
    assert report(account).obligations == []
  end

  test "an unrelated date cannot postpone the check even when both sentences are quoted" do
    account = insert_account!()
    date = Date.to_iso8601(Date.add(Date.utc_today(), 40))
    workshop = "The workshop starts on #{date}."
    first = mail(account, "first", nil, 0, "I'll send the quote. #{workshop}")
    thread = "email:#{first.id}"

    for quote <- [workshop, "I'll send the quote. #{workshop}"] do
      assert {:error, :conversation_unverified} =
               detect(account, thread, fn [a] ->
                 {:ok, %{"items" => [%{proposal(a, a, "quote", "explicit") | "quote" => quote, "date" => date}]}}
               end)

      assert report(account).obligations == []
    end

    mail(account, "second", "first", 0, "I'll send the quote by #{date}.")

    assert :ok =
             detect(account, thread, fn [a, b] ->
               {:ok, %{"items" => [%{proposal(a, b, "quote", "explicit") | "date" => date}]}}
             end)

    assert [%{check_on: check}] = report(account).obligations
    assert check == Date.add(Date.utc_today(), 39)
  end

  test "provisional dates do not constrain a verified retry" do
    account = insert_account!()
    first = mail(account, "first", nil, 0, "I'll send the renewal quote tomorrow.")
    thread = "email:#{first.id}"

    assert {:error, :conversation_unverified} =
             detect(
               account,
               thread,
               fn [a] ->
                 {:ok, %{"items" => [proposal(a, a, "renewal quote", "unspecified")]}}
               end,
               fn messages, items ->
                 {:ok, r} = confirm(messages, items)
                 {:ok, %{r | "complete" => false}}
               end
             )

    assert [%{id: id, check_on: nil, check_due: false}] = sweep(account).obligations

    assert :ok =
             detect(account, thread, fn [a] -> {:ok, %{"items" => [proposal(a, a, "renewal quote", "tomorrow")]}} end)

    assert [%{id: ^id, state: "waiting", check_on: date}] = report(account).obligations
    assert date == Date.add(Date.utc_today(), 1)
  end

  test "a shorter reference to the same deliverable reuses the original check" do
    account = insert_account!()
    first = mail(account, "first", nil, 2, "I'll send the renewal quote tomorrow.")
    thread = "email:#{first.id}"

    assert :ok =
             detect(account, thread, fn [a] -> {:ok, %{"items" => [proposal(a, a, "renewal quote", "tomorrow")]}} end)

    assert [%{id: id}] = report(account).obligations
    mail(account, "reply", "first", 1, "Thanks!")
    assert :ok = detect(account, thread, fn [a, _] -> {:ok, %{"items" => [proposal(a, a, "quote", "tomorrow")]}} end)
    assert [%{id: ^id, state: "ready"}] = report(account).obligations
  end

  test "an uncited retraction or delivery by reference blocks ready work without closing it" do
    for reply <- [
          "Ignore my previous message. I already sent it.",
          "I've sent it.",
          "Please disregard my earlier email."
        ] do
      account = insert_account!()
      first = mail(account, "first", nil, 2, "I'll send the renewal quote tomorrow.")
      mail(account, "reply", "first", 1, reply)

      assert :ok =
               detect(account, "email:#{first.id}", fn [a, _] ->
                 {:ok, %{"items" => [proposal(a, a, "renewal quote", "tomorrow")]}}
               end)

      assert [%{state: "unknown", reason: "conversation_uncertain", check_due: true}] = report(account).obligations
    end
  end

  test "partial review preserves prior checks, isolates collisions and retries without duplicating work" do
    account = insert_account!()
    first = mail(account, "first", nil, 2, "I'll send the agreement.")
    thread = "email:#{first.id}"

    assert :ok =
             detect(account, thread, fn [a] -> {:ok, %{"items" => [proposal(a, a, "agreement", "unspecified")]}} end)

    assert [prior] = report(account).obligations
    mail(account, "reply", "first", 1, "I'll send invoice #1 and invoice #2 and the team's Q&A.")

    extract = fn [a, b] ->
      {:ok,
       %{
         "items" => [
           proposal(a, a, "agreement", "unspecified"),
           proposal(b, b, "invoice #1", "unspecified"),
           proposal(b, b, "invoice #2", "unspecified", 2),
           proposal(b, b, "team's Q&A", "unspecified", 3)
         ]
       }}
    end

    for collision <- [:number, :label, :omitted] do
      assert {:error, :conversation_unverified} =
               detect(account, thread, extract, fn messages, [old, a, b, c] ->
                 old = %{old | "uncertain" => true}

                 case collision do
                   :number ->
                     confirm(messages, [old, a, %{b | "number" => 1}, c])

                   :label ->
                     confirm(messages, [old, a, %{b | "deliverable" => "invoice 1"}, c])

                   :omitted ->
                     confirm(messages, [old, a, b, c])
                     |> then(fn {:ok, r} -> {:ok, Map.update!(r, "items", &Enum.drop(&1, 3))} end)
                 end
               end)

      assert "conversation_unverified" in report(account).gaps

      assert [^prior, %{state: "unknown", reason: "conversation_partial", action: "Check team's Q&A promise"}] =
               sweep(account).obligations
    end

    assert :ok = detect(account, thread, extract)
    refute "conversation_unverified" in sweep(account).gaps
    assert [^prior, %{state: "ready"}, %{state: "ready"}, %{state: "ready"}] = report(account).obligations
    refute Repo.exists?(Atlas.Tasks.Task)
  end

  test "review repairs a label, reads later corrections and finds missed work even after empty extraction" do
    account = insert_account!()
    first = mail(account, "first", nil, 2, "I'll send the supplier forms.")
    thread = "email:#{first.id}"

    assert :ok =
             detect(
               account,
               thread,
               fn [a] -> {:ok, %{"items" => [proposal(a, a, "vendor forms", "unspecified")]}} end,
               fn [a], [item] -> confirm([a], [%{item | "deliverable" => "supplier forms"}]) end
             )

    assert [%{state: "ready", id: id}] = report(account).obligations
    mail(account, "second", "first", 1, "Scratch that. The forms were already sent.")

    assert :ok =
             detect(account, thread, fn _ -> {:ok, %{"items" => []}} end, fn [a, b], [] ->
               item = Map.put(proposal(a, a, "supplier forms", "unspecified", 2), "candidate", 0)
               {:ok, %{"items" => [item], "complete" => true, "reviewed_through" => b.id}}
             end)

    assert [%{id: ^id, state: "unknown", reason: "conversation_uncertain"}] = report(account).obligations
  end

  test "a reviewer cannot substitute invoice numbers or treat an unrelated delivery as resolution" do
    account = insert_account!()
    first = mail(account, "first", nil, 2, "I'll send invoice #10 tomorrow.")
    mail(account, "reply", "first", 1, "The agreement was delivered.")
    thread = "email:#{first.id}"
    extract = fn [a, _] -> {:ok, %{"items" => [proposal(a, a, "invoice #10", "tomorrow")]}} end

    for bad <- [:swapped, :prefix, :stale, :partial] do
      assert {:error, :conversation_unverified} =
               detect(account, thread, extract, fn [a, b], [item] ->
                 {:ok, review} = confirm([a, b], [item])

                 case bad do
                   :swapped ->
                     confirm([a, b], [%{item | "deliverable" => "invoice #1"}])

                   :prefix ->
                     {:ok, %{review | "items" => [Map.merge(item, %{"candidate" => 0, "deliverable" => "invoice #1"})]}}

                   :stale ->
                     {:ok, %{review | "reviewed_through" => a.id}}

                   :partial ->
                     {:ok, %{review | "complete" => false, "items" => []}}
                 end
               end)

      assert report(account).obligations == []
    end

    assert :ok = detect(account, thread, extract)
    assert [%{state: "ready", action: "Check invoice #10 promise"}] = report(account).obligations
  end

  test "a late parent does not duplicate the same promise or lose its identity" do
    account = insert_account!()
    reply = mail(account, "reply", "parent", 1, "I'll send the quote.")

    extract = fn messages ->
      promise = List.last(messages)
      {:ok, %{"items" => [proposal(promise, promise, "quote", "unspecified")]}}
    end

    assert :ok = detect(account, "email:#{reply.id}", extract)
    assert [%{id: id, check_on: date}] = report(account).obligations
    parent = mail(account, "parent", nil, 2, "Thanks for your time.")
    assert :ok = detect(account, "email:#{parent.id}", extract)
    assert [%{id: ^id, check_on: ^date, state: "ready"}] = sweep(account).obligations
  end

  test "only an explicit reply with a common buyer in the current group can update another account's promise" do
    account = insert_account!()
    child = insert_account!(%{parent_account_id: account.id})
    first = mail(account, "first", nil, 2, "I'll send the quote.")
    reply = mail(child, "reply", "first", 1, "The quote is attached. I'll send the agreement.")
    mail(child, "other", "first", 1, "Another buyer", "other@example.org")
    mail(child, "separate", nil, 1, "Unrelated purchase")
    mail(insert_account!(), "foreign", "first", 1, "Outside group")

    assert :ok =
             detect(account, "email:#{first.id}", fn [a, b] ->
               assert b.id == reply.id

               {:ok,
                %{
                  "items" => [
                    Map.put(proposal(a, b, "quote", "unspecified"), "uncertain", true),
                    proposal(b, b, "agreement", "unspecified")
                  ]
                }}
             end)

    assert [%{action: "Check quote promise", state: "unknown"}] = sweep(account).obligations
    assert [%{action: "Check agreement promise"}] = report(child).obligations
  end

  test "regrouping during inference rejects the shared result and a stale sweep cannot reconnect the accounts" do
    account = insert_account!()
    child = insert_account!(%{parent_account_id: account.id})
    first = mail(account, "first", nil, 2, "I'll send the quote.")
    reply = mail(child, "reply", "first", 1, "Here is the quote.")

    assert {:snooze, 5} =
             detect(account, "email:#{first.id}", fn [a, b] ->
               Repo.update!(Ecto.Changeset.change(child, parent_account_id: nil))
               {:ok, %{"items" => [proposal(a, b, "quote", "unspecified")]}}
             end)

    assert report(account).obligations == []
    assert report(child).obligations == []

    assert :ok =
             detect(child, "email:#{reply.id}", fn [only] ->
               assert only.id == reply.id
               {:ok, %{"items" => []}}
             end)

    assert :ok = perform_job(SuperviseObligations, %{root: account.id, members: [account.id, child.id]})
    refute "conversation_unverified" in report(child).gaps
  end

  test "old threads backfill in bounded sweeps and missing originals remain visible" do
    account = insert_account!()
    recent = mail(account, "recent", nil, 30, "Hello")
    older = mail(account, "older", nil, 31, "I'll send the quote next quarter.")
    oldest = mail(account, "oldest", nil, 60, "Thanks")
    insert_event!(account, %{source: "email", kind: "email", metadata: %{"summary" => "Historical summary"}})
    empty = fn _ -> {:ok, %{"items" => []}} end
    assert :ok = detect(account, "email:#{recent.id}", empty)
    assert "conversation_backlog" in report(account).gaps
    refute_enqueued(worker: DetectConversation, args: %{account_id: account.id, thread: "email:#{oldest.id}"})

    assert :ok =
             detect(account, "email:#{older.id}", fn [m] ->
               {:ok, %{"items" => [proposal(m, m, "quote", "unspecified")]}}
             end)

    assert [%{state: "unknown", reason: "stale_conversation"}] = report(account).obligations
    assert :ok = detect(account, "email:#{oldest.id}", empty)
    result = sweep(account)
    refute "conversation_backlog" in result.gaps
    refute "conversation_unverified" in result.gaps
    assert "conversation_missing_original" in result.gaps
    assert [%{action: "Check quote promise", reason: "stale_conversation"}] = result.obligations
  end

  test "a later buyer request cannot postpone a seller promise even before the first sweep" do
    for incremental <- [false, true] do
      account = insert_account!()
      today = Date.utc_today()
      at = DateTime.new!(today, ~T[09:00:00])
      seller = [%{"email" => "sales@tuist.dev"}]
      buyer = [%{"email" => "buyer@example.org"}]

      promise =
        insert_event!(account, %{
          source: "email",
          kind: "email",
          occurred_at: at,
          metadata: %{
            "from" => seller,
            "to" => buyer,
            "message_id" => "first",
            "conversation_text" => "I'll send the quote today."
          }
        })

      thread = "email:#{promise.id}"

      if incremental do
        assert :ok =
                 detect(account, thread, fn [first] ->
                   {:ok, %{"items" => [proposal(first, first, "quote", "today")]}}
                 end)
      end

      insert_event!(account, %{
        source: "email",
        kind: "email",
        occurred_at: DateTime.add(at, 60),
        metadata: %{
          "from" => buyer,
          "to" => seller,
          "in_reply_to" => "first",
          "conversation_text" => "Could you send the quote tomorrow?"
        }
      })

      assert :ok =
               detect(account, thread, fn [first, second] ->
                 {:ok, %{"items" => [proposal(first, second, "quote", "tomorrow")]}}
               end)

      assert [%{action: "Check quote promise", check_on: ^today, state: "ready", evidence: evidence}] =
               report(account).obligations

      assert evidence["source_id"] == promise.id
      assert evidence["timing"] == "today"
    end
  end

  test "original mail and an explicit reply link establish a promise without a sales review" do
    account = insert_account!()
    today = Date.utc_today()
    at = DateTime.new!(today, ~T[10:00:00])
    buyer = "buyer@example.org"
    seller = "sales@tuist.dev"

    mail = fn from, to, parent, body, offset ->
      email =
        EmailParser.parse("""
        Message-ID: <#{System.unique_integer([:positive])}@example.org>
        From: #{from}
        To: #{to}
        Subject: Pricing
        In-Reply-To: <#{parent}>

        #{body}
        """)

      assert {:ok, event} =
               Inbox.store_email_event(email, %{
                 "account_id" => account.id,
                 "occurred_at" => DateTime.to_iso8601(DateTime.add(at, offset)),
                 "summary" => "Please send the agreement.",
                 "markdown" => "We will send the agreement."
               })

      event
    end

    request = mail.(buyer, seller, "unseen", "Could you send us a quote?", 0)
    mail.(seller, seller, "internal", "I'll send the invoice.", 2)
    thread = "email:#{request.id}"

    assert :ok =
             detect(account, thread, fn [ask] ->
               assert ask.text == "Could you send us a quote?"
               assert ask.speaker == "customer"
               {:ok, %{"items" => [proposal(ask, ask, "quote", "unspecified")]}}
             end)

    refute "conversation_unverified" in report(account).gaps
    assert [%{id: id, action: "Check quote request"}] = sweep(account).obligations

    reply =
      mail.(
        seller,
        buyer,
        request.metadata["message_id"],
        "I'll send it by #{Date.add(today, 5)}.\nOn Friday someone wrote:\nPlease share the proposal.",
        5
      )

    assert :ok =
             detect(account, thread, fn [ask, answer] ->
               assert answer.speaker == "seller"
               refute answer.text =~ "proposal"
               item = proposal(ask, answer, "quote", "explicit")
               {:ok, %{"items" => [%{item | "date" => Date.to_iso8601(Date.add(today, 5))}]}}
             end)

    assert [%{id: ^id, action: "Check quote promise", deadline: nil, state: "waiting"} = check] =
             sweep(account).obligations

    assert check.check_on == Date.add(today, 4)
    assert check.evidence["anchor_id"] == request.id
    assert check.evidence["source_id"] == reply.id
    assert sweep(account).obligations == [check]

    first = mail.(buyer, seller, "invoices", "Please send invoice #1 today and invoice #2 tomorrow.", 6)

    assert :ok =
             detect(account, "email:#{first.id}", fn [ask] ->
               {:ok,
                %{"items" => [proposal(ask, ask, "invoice 1", "today"), proposal(ask, ask, "invoice 2", "tomorrow", 2)]}}
             end)

    assert [%{action: "Check invoice 1 request", check_on: ^today}, %{action: "Check invoice 2 request"}, ^check] =
             sweep(account).obligations

    refute Repo.exists?(Atlas.Tasks.Task)
  end

  test "Slack replies absent from the timeline update only the matching thread and never prove delivery" do
    account = insert_account!()
    unique = System.unique_integer([:positive])

    channel =
      Repo.insert!(%Slack.Channel{
        channel_id: "C#{unique}",
        channel_name: "sales",
        account_id: account.id,
        is_ext_shared: true
      })

    buyer = Repo.insert!(%Slack.User{slack_user_id: "B#{unique}", is_external: true})
    seller = Repo.insert!(%Slack.User{slack_user_id: "S#{unique}", email: "sales@tuist.dev"})
    at = DateTime.utc_now() |> DateTime.truncate(:second)

    message = fn user, ts, parent, text ->
      event = if is_nil(parent), do: insert_event!(account, %{source: "slack", kind: "slack_message", body: text})

      assert {:ok, m} =
               Slack.insert_message(channel, user, event, %{
                 slack_ts: to_string(ts),
                 thread_ts: parent,
                 text: text,
                 posted_at: DateTime.add(at, ts - 5)
               })

      m
    end

    root = message.(buyer, 1, nil, "Please share the security questionnaire.")
    message.(buyer, 2, nil, "We'll send the agreement.")
    message.(seller, 3, "2", "I'll do that tomorrow.")
    reply = message.(seller, 4, "1", "I'll do that today.")
    thread = "slack:#{root.id}"

    assert :ok =
             detect(account, thread, fn [ask, answer] ->
               assert answer.id == reply.id
               {:ok, %{"items" => [proposal(ask, answer, "security questionnaire", "today")]}}
             end)

    assert [%{id: id, action: "Check security questionnaire promise", state: "ready", evidence: evidence}] =
             sweep(account).obligations

    assert evidence["source_id"] == reply.id
    message.(seller, 5, "1", "Sent an internal draft.")
    assert {:error, :conversation_unverified} = detect(account, thread, fn _ -> {:error, :timeout} end)
    assert [%{id: ^id, state: "ready", check_due: true}] = report(account).obligations
    assert "conversation_unverified" in report(account).gaps

    assert {:error, :conversation_unverified} =
             detect(account, thread, fn [ask, answer, _] ->
               item = proposal(ask, answer, "security questionnaire", "today")
               {:ok, %{"items" => [%{item | "quote" => "not in this thread"}]}}
             end)

    assert {:snooze, 5} =
             detect(account, thread, fn [ask, answer, _] ->
               message.(buyer, 6, "1", "Please wait for approval.")
               {:ok, %{"items" => [proposal(ask, answer, "security questionnaire", "today")]}}
             end)

    assert {:error, :conversation_unverified} = detect(account, thread, fn _ -> {:ok, %{"items" => []}} end)
    assert "conversation_unverified" in sweep(account).gaps
    assert [%{id: ^id, state: "ready", check_due: true}] = report(account).obligations
    refute Repo.exists?(Atlas.Tasks.Task)
  end

  test "the hourly sweep isolates linked accounts and repeated checks only advance the heartbeat" do
    parent = insert_account!()
    child = insert_account!(%{parent_account_id: parent.id})
    insert_invoice!(child, %{source: "manual", due_date: Date.utc_today()})
    assert report(child).gaps == ["not_checked"]
    assert :ok = perform_job(SuperviseObligations, %{})
    assert [%{args: args}] = all_enqueued(worker: SuperviseObligations)
    assert :ok = perform_job(SuperviseObligations, args)
    assert report(parent).obligations == []
    assert [%{id: id, state: "ready", check_due: true}] = report(child).obligations
    assert :ok = perform_job(SuperviseObligations, args)
    assert [_] = Repo.all(from a in Activity, where: a.target_id == ^id and a.action == "shadow_obligation.changed")
    refute Repo.exists?(Atlas.Tasks.Task)
    assert [_] = all_enqueued()
    Repo.update_all(ShadowObligationCheck, set: [checked_at: DateTime.add(DateTime.utc_now(), -2, :hour)])
    assert "supervisor_late" in report(child).gaps
  end

  test "each installment needs its own outcome and payment dates never authorize sending" do
    account = insert_account!()
    today = Date.utc_today()
    first = insert_invoice!(account, %{source: "manual", due_date: today})
    second = insert_invoice!(account, %{source: "manual", status: "draft", due_date: today})

    assert [%{id: a, state: "ready"}, %{id: b, reason: "send_date_unverified", deadline: nil, check_on: nil}] =
             sweep(account).obligations

    Repo.update!(Ecto.Changeset.change(first, status: "paid"))
    second = Repo.update!(Ecto.Changeset.change(second, status: "open", due_date: Date.add(today, 1)))
    assert [%{id: ^b, state: "waiting"}, %{id: ^a, state: "completed", check_due: false}] = sweep(account).obligations
    Repo.update!(Ecto.Changeset.change(second, status: "void"))
    assert Enum.any?(sweep(account).obligations, &(&1.id == b and &1.state == "cancelled"))
    assert [] = all_enqueued()
  end

  test "access, a zero invoice and agreed pricing cannot settle a pending buyer approval" do
    account = insert_account!(%{plan_tier: "enterprise"})

    poc =
      Repo.insert!(%POC{
        account_id: account.id,
        title: "Evaluation",
        status: "active",
        ends_on: Date.add(Date.utc_today(), -20)
      })

    insert_invoice!(account, %{source: "manual", status: "paid", amount_value: Decimal.new(0)})
    note = insert_event!(account, %{body: "Annual terms agreed. Order still in draft."})

    form =
      insert_event!(account, %{
        body: "Procurement form assigned",
        occurred_at: DateTime.add(DateTime.utc_now(), -12, :day)
      })

    buyer = mail(account, "privacy", nil, 10, "Waiting for privacy approval before signing.")
    assert Enum.any?(sweep(account).obligations, &(&1.reason == "trial_review_pending"))
    args = %{account_id: account.id, poc_id: poc.id}
    assert_enqueued(worker: ReviewTrial, args: args)
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Sessions, :run, fn ConversationAgent, _, opts ->
      assert Enum.any?(opts[:input].sources, &(&1.id == buyer.id))

      {:ok,
       %{
         "findings" => [
           %{"value" => "buying", "source_id" => buyer.id, "quote" => "Waiting for privacy approval"},
           %{"value" => "agreed", "source_id" => note.id, "quote" => "Annual terms agreed"},
           %{"value" => "draft", "source_id" => note.id, "quote" => "Order still in draft"},
           %{"value" => "privacy", "source_id" => buyer.id, "quote" => "Waiting for privacy approval"},
           %{"value" => "procurement", "source_id" => form.id, "quote" => "Procurement form assigned"}
         ]
       }}
    end)

    assert :ok = perform_job(ReviewTrial, args)
    assert [trial, invoice] = sweep(account).obligations
    assert trial.action == "Check privacy review before signing"
    assert trial.check_due and trial.state == "unknown"
    # The trial check passed before the buyer replied, so the reply dates the follow-up.
    assert trial.check_on == Date.add(Date.utc_today(), -3)
    assert [%{"value" => "procurement"}] = trial.evidence["findings"]["earlier_blockers"]
    assert trial.evidence["account_plan"] == "enterprise"
    assert trial.evidence["findings"]["terms"]["value"] == "agreed"
    assert trial.evidence["findings"]["order"]["value"] == "draft"
    assert invoice.evidence["positive_amount"] == false
    assert Repo.get!(POC, poc.id).status == "active"
    refute Repo.exists?(Atlas.Tasks.Task)

    insert_event!(account, %{body: "Privacy approved"})
    assert pending = Enum.find(sweep(account).obligations, &(&1.reason == "trial_review_pending"))
    assert pending.check_on == trial.check_on
  end

  test "a quote without a buyer step stays quiet and a reported signature asks for the contract" do
    account = insert_account!()
    poc = Repo.insert!(%POC{account_id: account.id, title: "Evaluation", status: "active"})
    args = %{account_id: account.id, poc_id: poc.id}
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    review = fn event, values ->
      sweep(account)

      stub(Sessions, :run, fn ConversationAgent, _, _ ->
        {:ok, %{"findings" => for(v <- values, do: %{"value" => v, "source_id" => event.id, "quote" => event.body})}}
      end)

      assert :ok = perform_job(ReviewTrial, args)
      [trial] = sweep(account).obligations
      trial
    end

    quoted = insert_event!(account, %{body: "We sent pricing. They will review it with procurement."})
    trial = review.(quoted, ~w(proposed procurement))
    assert trial.action == "Check trial conversion"
    refute trial.check_due

    asked = insert_event!(account, %{body: "Buyer returned the contract with procurement questions."})
    sweep(account)
    expect(Sessions, :run, fn ConversationAgent, _, _ -> {:ok, %{"findings" => []}} end)

    expect(Sessions, :run, fn ConversationAgent, _, _ ->
      {:ok,
       %{"findings" => for(v <- ~w(buying legal), do: %{"value" => v, "source_id" => asked.id, "quote" => asked.body})}}
    end)

    assert :ok = perform_job(ReviewTrial, args)
    assert [%{action: "Check legal review before signing"}] = sweep(account).obligations
    older = insert_event!(account, %{body: "Procurement review open", occurred_at: ~U[2024-12-20 10:00:00Z]})

    assert review.(asked, ~w(buying procurement)).action == "Check procurement review before signing"

    stub(Sessions, :run, fn ConversationAgent, _, _ ->
      {:ok,
       %{
         "findings" => [
           %{"value" => "buying", "source_id" => asked.id, "quote" => asked.body},
           %{"value" => "procurement", "source_id" => older.id, "quote" => older.body},
           %{"value" => "sent", "source_id" => asked.id, "quote" => asked.body}
         ]
       }}
    end)

    sweep(account)
    assert :ok = perform_job(ReviewTrial, args)
    assert [%{action: "Check commercial signature status"}] = sweep(account).obligations

    self_serve = insert_event!(account, %{body: "Buyer picked the monthly plan and added a card."})
    assert review.(self_serve, ~w(buying agreed self_serve)).action == "Check trial conversion"

    closed = insert_event!(account, %{body: "Closed won. Both parties signed. Vendor setup still open."})
    trial = review.(closed, ~w(buying reported_signed procurement))
    assert trial.action == "File the signed contract and verify it"
    assert trial.reason == "signature_unverified" and trial.check_due
    assert Repo.get!(POC, poc.id).status == "active"
  end

  test "a promise we owe is flagged beside the purchase check until a review stops finding it" do
    account = insert_account!()
    poc = Repo.insert!(%POC{account_id: account.id, title: "Evaluation", status: "active"})
    args = %{account_id: account.id, poc_id: poc.id}
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)
    promise = "Next steps: we send the pricing proposal."
    four_days_ago = DateTime.add(DateTime.utc_now(), -4, :day)

    meeting =
      insert_event!(account, %{body: String.duplicate("Discussion. ", 400) <> promise, occurred_at: four_days_ago})

    old = insert_event!(account, %{body: "We will send a license.", occurred_at: ~U[2024-12-20 10:00:00Z]})
    sweep(account)

    stub(Sessions, :run, fn ConversationAgent, _, opts ->
      # Next steps close a long note and must still reach the review.
      assert Enum.any?(opts[:input].sources, &(&1.id == meeting.id and String.ends_with?(&1.text, promise)))

      {:ok,
       %{
         "findings" => [
           %{"value" => "owe_terms", "source_id" => meeting.id, "quote" => promise},
           %{"value" => "owe_access", "source_id" => old.id, "quote" => old.body},
           %{"value" => "owe_answer", "source_id" => old.id, "quote" => "Not in the record"}
         ]
       }}
    end)

    assert :ok = perform_job(ReviewTrial, args)
    owed = fn -> for o <- sweep(account).obligations, o.source_key =~ "owed:", into: %{}, do: {o.action, o} end

    assert %{
             "Check that we sent the promised pricing or contract" => %{state: "ready", check_due: true},
             "Check that we delivered the promised license, access or fix" => %{reason: "stale_promise"}
           } = rows = owed.()

    assert map_size(rows) == 2
    assert Enum.any?(report(account).obligations, &(&1.action == "Check trial conversion"))

    # New evidence reopens the review. The promise stays until that review finishes.
    insert_event!(account, %{body: "Pricing proposal sent."})
    assert owed.()["Check that we sent the promised pricing or contract"].state == "ready"
    stub(Sessions, :run, fn ConversationAgent, _, _ -> {:ok, %{"findings" => []}} end)
    assert :ok = perform_job(ReviewTrial, args)
    assert Enum.all?(owed.(), fn {_, row} -> row.state == "cancelled" and not row.check_due end)
  end

  test "an open sale without a trial is reviewed until it closes, goes quiet or gets a POC" do
    account = insert_account!(%{segment: :prospect})
    won = insert_account!(%{segment: :customer})
    lost = insert_account!(%{segment: :lead, deal_stage: "closed_lost"})
    dormant = insert_account!(%{segment: :lead})
    days_ago = &DateTime.add(DateTime.utc_now(), -&1, :day)
    asked = insert_event!(account, %{body: "Buyer sent our contract to legal.", occurred_at: days_ago.(8)})
    promise = insert_event!(account, %{body: "We will send the license.", occurred_at: days_ago.(4)})
    for other <- [won, lost], do: insert_event!(other, %{body: asked.body})
    insert_event!(dormant, %{body: asked.body, occurred_at: days_ago.(91)})
    for other <- [won, lost, dormant], do: assert(sweep(other).obligations == [])
    assert all_enqueued(worker: ReviewTrial) == []

    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)
    args = %{account_id: account.id}

    review = fn findings ->
      stub(Sessions, :run, fn ConversationAgent, prompt, opts ->
        assert prompt =~ "no purchase has started"
        refute Map.has_key?(opts[:input], :trial)
        {:ok, %{"findings" => for({v, e} <- findings, do: %{"value" => v, "source_id" => e.id, "quote" => e.body})}}
      end)

      assert :ok = perform_job(ReviewTrial, args)
      sweep(account).obligations |> Enum.reject(&(&1.state == "cancelled")) |> Enum.map(&{&1.action, &1.check_due})
    end

    assert [%{reason: "sale_review_pending", check_due: false}] = sweep(account).obligations
    assert_enqueued(worker: ReviewTrial, args: args)
    legal = {"Check legal review before signing", true}
    license = {"Check that we delivered the promised license, access or fix", true}
    open = [{"buying", asked}, {"legal", asked}, {"owe_access", promise}]
    assert Enum.sort(review.(open)) == [legal, license]

    # New evidence reopens the review without dropping work that is already due.
    insert_event!(account, %{body: "Legal approved. License sent. They will think about it."})
    assert Enum.count(sweep(account).obligations, & &1.check_due) == 2
    assert review.([]) == []
    assert Enum.all?(sweep(account).obligations, &(not &1.check_due))

    insert_event!(account, %{body: "Buyer asked again."})
    assert review.([{"buying", asked}, {"legal", asked}]) == [legal]
    poc = Repo.insert!(%POC{account_id: account.id, title: "Evaluation", status: "active"})
    rows = sweep(account).obligations
    assert Enum.all?(rows, &(&1.state == "cancelled" or &1.source_key == "trial:#{poc.id}"))
    assert :ok = perform_job(ReviewTrial, args)
    assert sweep(account).obligations == rows
  end

  test "a customer is reviewed from 180 days before its last term ends until the next term is recorded" do
    today = Date.utc_today()
    account = insert_account!(%{deal_stage: "closed_won"})

    term = fn account, start, finish ->
      Repo.insert!(%Term{
        account_id: account.id,
        source: "manual",
        payment: "yearly",
        total: Decimal.new(100),
        start_date: Date.add(today, start),
        end_date: Date.add(today, finish)
      })
    end

    early = insert_account!(%{deal_stage: "closed_won"})
    insert_event!(early, %{body: "We sent the quote."})
    term.(early, -184, 181)
    reviews = fn account -> for %{source_key: "sale:" <> _} = row <- sweep(account).obligations, do: row end
    assert reviews.(early) == []

    term.(account, -265, 100)
    days_ago = &DateTime.add(DateTime.utc_now(), -&1, :day)
    insert_event!(account, %{body: "Both parties signed the current order.", occurred_at: days_ago.(81)})
    quote = insert_event!(account, %{body: "Buyer asked for the renewal quote.", occurred_at: days_ago.(10)})
    assert [%{reason: "sale_review_pending"}] = reviews.(account)
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Sessions, :run, fn ConversationAgent, _, opts ->
      assert [%{id: id}] = opts[:input].sources
      assert id == quote.id

      {:ok,
       %{"findings" => for(v <- ~w(buying proposed), do: %{"value" => v, "source_id" => id, "quote" => quote.body})}}
    end)

    assert :ok = perform_job(ReviewTrial, %{account_id: account.id})
    assert [%{action: "Check buyer response to commercial terms", check_due: true}] = reviews.(account)
    term.(account, 101, 466)
    assert [%{state: "cancelled", check_due: false}] = reviews.(account)
  end

  test "a recorded renewal retires the old notice check while a parallel contract keeps one" do
    today = Date.utc_today()

    term = fn account, start, finish ->
      Repo.insert!(%Term{
        account_id: account.id,
        source: "manual",
        payment: "yearly",
        total: Decimal.new(100),
        start_date: Date.add(today, start),
        end_date: Date.add(today, finish),
        renewal_notice_weeks: 4
      })
    end

    ends = fn account ->
      for %{action: "Check renewal notice"} = row <- sweep(account).obligations,
          row.state != "completed",
          do: row.evidence["term_end"]
    end

    day = &Date.to_iso8601(Date.add(today, &1))
    account = insert_account!(%{deal_stage: "closed_won"})
    term.(account, -355, 10)
    assert ends.(account) == [day.(10)]
    term.(account, 10, 375)
    assert ends.(account) == [day.(375)]

    parallel = insert_account!(%{deal_stage: "closed_won"})
    term.(parallel, -355, 10)
    term.(parallel, -60, 9)
    term.(parallel, 10, 375)
    assert Enum.sort(ends.(parallel)) == Enum.sort([day.(9), day.(10), day.(375)])
  end

  test "each due check is raised once, again after a week or when rescheduled, and never after it closes" do
    monday = ~D[2026-11-02]
    account = insert_account!(%{name: "Due account"})
    other = insert_account!(%{name: "Quiet account"})
    churned = insert_account!(%{status: "churned"})

    row = fn account, key, attrs ->
      Repo.insert!(
        struct!(
          %ShadowObligation{
            account_id: account.id,
            source_key: key,
            action: "Check commercial signature status",
            evidence: %{"quote" => "private"},
            check_on: monday,
            state: "unknown"
          },
          attrs
        )
      )
    end

    sale = row.(account, "sale:#{account.id}", %{})
    later = row.(account, "owed:#{account.id}:owe_terms", %{action: "Check terms", check_on: Date.add(monday, 2)})
    row.(account, "term:done", %{state: "completed"})
    row.(other, "proposal:1", %{})
    row.(other, "conversation:1", %{})
    row.(other, "invoice:1", %{})
    row.(churned, "sale:#{churned.id}", %{})

    Repo.insert!(%ShadowObligationCheck{
      account_id: other.id,
      checked_at: DateTime.utc_now(),
      gaps: ["review_missing", "missing_term"]
    })

    read = fn date ->
      assert {:ok, nudge} = execute_tool(GetSalesNudge, nil, %{"date" => Date.to_iso8601(date)})
      nudge
    end

    jobs = fn -> all_enqueued(worker: SalesAlert) |> Enum.map(& &1.args["date"]) |> Enum.sort() end
    stub(Config, :url, fn -> nil end)
    stub(Config, :secret, fn -> String.duplicate("a", 64) end)
    assert {:ok, 1} = ShadowObligation.nudge(monday)
    assert read.(monday).accounts == []
    stub(Config, :url, fn -> "https://example.invalid/opaque" end)

    for _ <- 1..2, do: ShadowObligation.nudge(monday)
    assert jobs.() == ["2026-11-02"]
    id = account.id
    assert %{accounts: [%{account_id: ^id, name: "Due account", steps: [step]}], data_gaps: [gap]} = read.(monday)
    assert step == %{action: "Check commercial signature status", since: monday}
    assert gap == %{account_id: other.id, name: "Quiet account", gaps: ["missing_term"]}

    assert {:ok, 0} = ShadowObligation.nudge(Date.add(monday, 1))
    assert {:ok, 1} = ShadowObligation.nudge(Date.add(monday, 2))
    assert %{accounts: [%{steps: [%{action: "Check terms"}]}], data_gaps: []} = read.(Date.add(monday, 2))

    Repo.update!(Ecto.Changeset.change(Repo.reload!(sale), check_on: Date.add(monday, 3)))
    assert {:ok, 1} = ShadowObligation.nudge(Date.add(monday, 3))
    assert {:ok, 1} = ShadowObligation.nudge(Date.add(monday, 9))
    assert jobs.() == ["2026-11-02", "2026-11-04", "2026-11-05", "2026-11-11"]
    Repo.update!(Ecto.Changeset.change(Repo.reload!(later), state: "completed"))
    assert read.(Date.add(monday, 9)).accounts == []
  end

  test "contract data that disagrees is reported until it is corrected" do
    today = Date.utc_today()
    finish = Date.add(today, 100)
    data = &(sweep(&1).gaps -- ["billing_unverified", "conversation_unverified"])

    account =
      insert_account!(%{
        name: "Example",
        primary_domain: "example.org",
        deal_stage: "closed_won",
        next_renewal_date: Date.add(finish, 365)
      })

    assert "missing_term" in data.(account)
    start = finish |> Date.add(1) |> Date.shift(month: -12)

    term =
      Repo.insert!(%Term{
        account_id: account.id,
        source: "manual",
        payment: "yearly",
        total: Decimal.new(100),
        start_date: start,
        end_date: finish
      })

    gaps = data.(account)
    assert "conflicting_renewal_date" in gaps
    refute "missing_term" in gaps

    due =
      for %{action: "Check renewal notice", state: s} = row when s != "cancelled" <- report(account).obligations,
          do: row

    assert [%{evidence: %{"source" => "term"}}] = due

    Repo.update!(Ecto.Changeset.change(account, next_renewal_date: finish))
    refute "conflicting_renewal_date" in data.(account)

    doc =
      Repo.insert!(%Document{
        title: "Order Form",
        original_filename: "order.pdf",
        content_type: "application/pdf",
        storage_key: Ecto.UUID.generate(),
        storage_bucket: "test",
        byte_size: 100,
        status: "ready",
        account_id: account.id
      })

    form = fn start, signature ->
      """
      Order Form
      Customer: Example
      The Customer orders from Tuist the Tuist Services.
      Start Date #{start}
      Initial Term 12 months
      Total: USD 100
      CUSTOMER
      Signature:
      Print name: Alex Smith
      Print title: Director
      Company: Example
      Date: #{signature}
      Tuist GmbH
      Signature:
      Print name: Taylor Lee
      Print title: CEO
      Date: 12/22/2026
      """
    end

    signed = "21 December 2026 | 10:20:30 GMT"
    wrong = Calendar.strftime(Date.add(start, 31), "%d-%b-%Y")
    page = Repo.insert!(%DocumentPage{document_id: doc.id, page_number: 1, content: form.(wrong, signed)})
    assert "order_term_mismatch" in data.(account)
    Repo.update!(Ecto.Changeset.change(page, content: form.(wrong, "")))
    refute "order_term_mismatch" in data.(account)

    for format <- ["%d-%b-%Y", "%d-%m-%Y", "%d.%m.%Y", "%d %B %Y", "%B %-d, %Y"] do
      page = Repo.get!(DocumentPage, page.id)
      Repo.update!(Ecto.Changeset.change(page, content: form.(Calendar.strftime(start, format), signed)))
      refute "order_term_mismatch" in data.(account), format
    end

    # A two-year order can be recorded as two yearly terms.
    page = Repo.get!(DocumentPage, page.id)
    content = String.replace(form.(Calendar.strftime(start, "%d-%b-%Y"), signed), "12 months", "24 months")
    Repo.update!(Ecto.Changeset.change(page, content: content))
    assert "order_term_mismatch" in data.(account)

    Repo.insert!(%Term{
      account_id: account.id,
      source: "manual",
      payment: "yearly",
      total: term.total,
      start_date: Date.add(finish, 1),
      end_date: Date.shift(start, month: 24)
    })

    refute "order_term_mismatch" in data.(account)
  end

  test "an unrelated account's approval and a review racing a correction cannot change the trial" do
    account = insert_account!()
    poc = Repo.insert!(%POC{account_id: account.id, title: "Trial", status: "active"})
    note = insert_event!(account, %{body: "Legal review pending"})
    other = insert_event!(insert_account!(), %{body: note.body})
    args = %{account_id: account.id, poc_id: poc.id}
    sweep(account)
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Sessions, :run, fn ConversationAgent, _, _ ->
      {:ok, %{"findings" => [%{"value" => "legal", "source_id" => other.id, "quote" => note.body}]}}
    end)

    assert {:error, :trial_unverified} = perform_job(ReviewTrial, args)

    stub(Sessions, :run, fn ConversationAgent, _, _ ->
      insert_event!(account, %{body: "Legal approved the order"})
      {:ok, %{"findings" => [%{"value" => "legal", "source_id" => note.id, "quote" => note.body}]}}
    end)

    assert {:snooze, _} = perform_job(ReviewTrial, args)
    assert [%{evidence: %{"pending" => true}}] = report(account).obligations
  end

  test "only executed commercial orders replace the conversion prompt and MSA checks survive payment" do
    account = insert_account!(%{name: "Example", primary_domain: "example.org"})
    poc = Repo.insert!(%POC{account_id: account.id, title: "Evaluation", status: "active"})
    insert_invoice!(account, %{source: "manual", status: "paid"})

    doc =
      Repo.insert!(%Document{
        title: "Order Form",
        original_filename: "order.pdf",
        content_type: "application/pdf",
        storage_key: Ecto.UUID.generate(),
        storage_bucket: "test",
        byte_size: 100,
        status: "ready",
        account_id: account.id
      })

    text = """
    Order Form
    Customer: Example
    The Customer orders from Tuist the Tuist Services.
    CUSTOMER
    Signature:
    Print name: Alex Smith
    Print title: Director
    Company: Example
    Date: 21 December 2026 | 10:20:30 GMT
    Tuist GmbH
    Signature:
    Print name: Taylor Lee
    Print title: CEO
    Date: 12/22/2026
    """

    page = Repo.insert!(%DocumentPage{document_id: doc.id, page_number: 1, content: text <> "Services Fees: Free"})
    note = insert_event!(account, %{body: "MSA countersignature missing"})
    sweep(account)
    stub(Runner, :fetch_config, fn -> {:ok, %{mode: :local}} end)

    stub(Sessions, :run, fn ConversationAgent, _, _ ->
      {:ok,
       %{
         "findings" => [
           %{"value" => "signed", "source_id" => doc.id, "quote" => doc.title},
           %{"value" => "verify_msa", "source_id" => note.id, "quote" => note.body}
         ]
       }}
    end)

    assert :ok = perform_job(ReviewTrial, %{account_id: account.id, poc_id: poc.id})
    assert Enum.any?(report(account).obligations, &(&1.reason == "signature_unverified"))
    Repo.update!(Ecto.Changeset.change(page, content: text <> "Total: USD 100"))
    rows = sweep(account).obligations
    assert Enum.any?(rows, &(&1.reason == "verify_purchase_link" and &1.check_due))
    assert Enum.any?(rows, &(&1.reason == "agreement_unverified" and &1.check_due))
    assert Enum.any?(rows, &(&1.state == "completed" and &1.evidence["positive_amount"]))
    refute Enum.any?(rows, &(&1.action == "Check trial conversion"))

    # Atlas proved this order itself, so a review that overlooks it cannot hide it.
    stub(Sessions, :run, fn ConversationAgent, _, _ -> {:ok, %{"findings" => []}} end)
    poc = Repo.update!(Ecto.Changeset.change(poc, starts_on: Date.add(Date.utc_today(), -30)))
    sweep(account)
    assert :ok = perform_job(ReviewTrial, %{account_id: account.id, poc_id: poc.id})
    assert Enum.any?(sweep(account).obligations, &(&1.reason == "verify_purchase_link" and &1.check_due))

    Repo.update!(Ecto.Changeset.change(poc, status: "closed_won"))

    assert Enum.any?(
             sweep(account).obligations,
             &(&1.action == "Verify the final master agreement is archived" and &1.check_due)
           )
  end

  test "trial extensions and conflicting expiries do not retire a notice deadline" do
    today = Date.utc_today()
    expiry = Date.add(today, 10)
    account = insert_account!(%{deal_stage: "poc", poc_end_date: expiry})
    poc = Repo.insert!(%POC{account_id: account.id, title: "Trial", status: "active", ends_on: expiry})

    term =
      Repo.insert!(%Term{
        account_id: account.id,
        source: "manual",
        payment: "yearly",
        total: Decimal.new(100),
        start_date: Date.add(today, -300),
        end_date: Date.add(today, 42),
        renewal_notice_weeks: 6
      })

    rows = sweep(account).obligations
    assert [%{id: trial, state: "ready"}] = Enum.filter(rows, &(&1.deadline == expiry))
    assert [%{id: notice, check_due: true}] = Enum.filter(rows, &(&1.deadline == today))
    later = Date.add(today, 60)
    poc = Repo.update!(Ecto.Changeset.change(poc, ends_on: later))

    assert [%{id: ^trial, reason: "conflicting_expiry", state: "unknown", check_due: true}] =
             Enum.filter(sweep(account).obligations, &(&1.id != notice))

    Repo.update!(Ecto.Changeset.change(account, poc_end_date: later))
    assert Enum.any?(sweep(account).obligations, &(&1.id == trial and &1.state == "waiting"))
    Repo.update!(Ecto.Changeset.change(poc, status: "closed_won"))
    Repo.delete!(term)
    rows = sweep(account).obligations
    assert Enum.any?(rows, &(&1.id == trial and &1.state == "completed"))
    assert Enum.any?(rows, &(&1.id == notice and &1.state == "unknown" and &1.deadline == today and &1.check_due))
  end

  test "scheduled checks distinguish a kickoff from a conflicting trial, a duplicate renewal and stale work" do
    account = insert_account!(%{deal_stage: "poc", poc_end_date: ~D[2027-03-22], next_renewal_date: ~D[2027-04-30]})

    cases = [
      {"We will start in February 2027.", "Confirm kickoff", "month", "2027-02-01"},
      {"The trial expires on 2027-03-25.", "Check trial conversion", "trial_end", "2027-03-25"},
      {"The agreement renews 2027-04-30.", "Prepare renewal", "renewal", "2027-04-30"},
      {"We will send the quote.", "Send the quote", "unknown", ""}
    ]

    actions =
      for {body, action, timing, due} <- cases do
        event = insert_event!(account, %{body: body, occurred_at: ~U[2026-12-01 00:00:00Z]})

        %{
          "anchor_id" => event.id,
          "event_id" => event.id,
          "number" => 1,
          "quote" => body,
          "action" => action,
          "timing" => timing,
          "due" => due,
          "resolved" => false
        }
      end

    insert_event!(account, %{body: "Later activity", occurred_at: ~U[2026-12-10 00:00:00Z]})

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => actions}}
             end)

    rows = sweep(account).obligations |> Map.new(&{&1.evidence["source_id"], &1})

    assert [
             %{reason: nil, deadline: nil, check_on: ~D[2027-02-01]},
             %{reason: "conflicting_expiry"},
             %{reason: "renewal_already_tracked"},
             %{reason: "stale_proposal"}
           ] = Enum.map(actions, &rows[&1["event_id"]])
  end

  test "only a supported seller action can become a scheduled check, never a payment date or another installment" do
    account = insert_account!()
    future = Date.add(Date.utc_today(), 45)
    paid = Date.add(future, 30)
    instruction = "Finalize and send around #{future}."
    context = "Invoice 2 (draft, not sent), payment due #{paid}. #{instruction}"

    cases = [
      {context, Date.to_iso8601(future), "Send second invoice", future},
      {context, instruction, "Send first invoice", future},
      {"Send invoice 2 for internal review on #{future}.", "invoice 2 for internal review on #{future}",
       "Send invoice 2", future},
      {context, "payment due #{paid}", "Send second invoice", paid},
      {"Do not send the second invoice on #{future}.", "send the second invoice on #{future}", "Send second invoice",
       future},
      {"Existing task: send second invoice on #{future}.", "send second invoice on #{future}", "Send second invoice",
       future},
      {"We will send the quote on #{future}.", "send the quote on #{future}", "Send the quote", future},
      {"We will send the quote on #{future}.", "send the quote on #{future}", "Send the contract", future},
      {"The buyer will send the quote on #{future}.", "send the quote on #{future}", "Send the quote", future}
    ]

    actions =
      for {body, quote, action, due} <- cases do
        event = insert_event!(account, %{body: body})

        %{
          "anchor_id" => event.id,
          "event_id" => event.id,
          "number" => 1,
          "quote" => quote,
          "action" => action,
          "timing" => "agreed",
          "due" => Date.to_iso8601(due),
          "resolved" => false
        }
      end

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => actions}}
             end)

    rows = sweep(account).obligations |> Map.new(&{&1.evidence["source_id"], &1})

    assert [
             %{state: "waiting", check_on: ^future, deadline: nil, action: "Check readiness to send invoice 2"},
             %{state: "unknown"},
             %{state: "unknown"},
             %{state: "unknown"},
             %{state: "unknown"},
             %{state: "unknown"},
             %{state: "waiting", deadline: ^future},
             %{state: "unknown"},
             %{state: "unknown"}
           ] = Enum.map(actions, &rows[&1["event_id"]])

    assert Enum.all?(rows, fn {_, row} -> row.state != "unknown" or is_nil(row.deadline) end)
    assert [] = all_enqueued()
  end

  test "an agent dropping an item after an internal draft or failing later cannot close it" do
    account = insert_account!()
    event = insert_event!(account, %{body: "We will send the second invoice."})

    action = %{
      "anchor_id" => event.id,
      "event_id" => event.id,
      "number" => 1,
      "quote" => event.body,
      "action" => "Send second invoice",
      "timing" => "unknown",
      "due" => "",
      "resolved" => false
    }

    extract = fn actions -> fn _ -> {:ok, %{"deals" => [], "question" => "", "commitments" => actions}} end end
    assert :ok = SalesReview.reconcile(account.id, extract.([action]))
    assert [%{id: id, state: "ready", deadline: nil, check_on: date}] = sweep(account).obligations

    insert_event!(account, %{
      body: "Second invoice draft sent for internal review.",
      occurred_at: DateTime.add(event.occurred_at, 60)
    })

    assert "review_outdated" in sweep(account).gaps
    assert :ok = SalesReview.reconcile(account.id, extract.([]))
    assert [%{id: ^id, state: "unknown", reason: "source_unconfirmed", check_on: ^date}] = sweep(account).obligations
    insert_event!(account, %{body: "Billing address confirmed.", occurred_at: DateTime.add(event.occurred_at, 120)})
    assert {:error, :timeout} = SalesReview.reconcile(account.id, fn _ -> {:error, :timeout} end, true)
    assert %{gaps: ["missing_term", "review_failed"], obligations: [%{id: ^id, state: "unknown"}]} = sweep(account)
  end
end
