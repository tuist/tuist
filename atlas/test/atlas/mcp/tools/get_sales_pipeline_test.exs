defmodule Atlas.MCP.Tools.GetSalesPipelineTest do
  use Atlas.MCP.ToolCase
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  import Atlas.OrbitFixtures, only: [client_opts: 1, tool_call: 2]

  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.Term
  alias Atlas.Accounts.Workers.ReconcileSales
  alias Atlas.Agents.Sessions.Event
  alias Atlas.Agents.Sessions.Session
  alias Atlas.LLMs.Runner
  alias Atlas.MCP.Tools.GetSalesPipeline
  alias Atlas.Tasks
  alias Ecto.Adapters.SQL.Sandbox

  defp stub_provider(plug) do
    caller = self()
    session_id = Condukt.SessionID.generate()

    :telemetry.attach_many(
      session_id,
      [[:condukt, :agent, :start], [:condukt, :llm_turn, :start], [:condukt, :tool_call, :start]],
      fn _, _, metadata, _ ->
        if metadata[:session_id] == session_id, do: Sandbox.allow(Repo, caller, self())
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(session_id) end)
    stub(Runner, :fetch_config, fn -> {:ok, %{}} end)
    stub(Runner, :client_opts, fn _ -> [id: session_id] ++ client_opts(plug) end)
  end

  test "a failed commitment backfill preserves a verified purchase and retries unchanged history" do
    account = insert_account!()
    event = insert_event!(account, %{body: "Testing started. Legal review started."})
    extract = fn _ -> result(account, event) end
    assert :ok = SalesReview.reconcile(account.id, extract)
    review = Repo.one!(SalesReview)
    Repo.update!(Ecto.Changeset.change(review, result: Map.drop(review.result, ~w(commitments reminders))))

    assert {:error, :timeout} = SalesReview.reconcile(account.id, fn _ -> {:error, :timeout} end, true)

    assert {:ok, %{accounts: [%{commitments_pending: true}], deals: [%{stage: "evaluating"}]}} =
             execute_tool(GetSalesPipeline, nil, %{})

    assert :ok = SalesReview.reconcile(account.id, extract)

    assert {:ok, %{accounts: [%{commitments_pending: false, failure_reason: nil}]}} =
             execute_tool(GetSalesPipeline, nil, %{})
  end

  test "outages refresh tasks and retain check-ins only while the verified timeline is intact" do
    account = insert_account!()
    user = insert_user!()
    event = insert_event!(account, %{body: "We will confirm capacity."})

    {:ok, _} =
      Tasks.create_task(
        %{title: "Send invoice", due_on: Date.utc_today(), account_id: account.id, assignee_id: user.id},
        user
      )

    outage = fn _ -> {:error, :llm_not_configured} end
    assert {:error, :llm_not_configured} = SalesReview.reconcile(account.id, outage)
    assert [%{"action" => "Send invoice"}] = SalesReview.follow_ups(account.id).reminders

    action = %{
      "anchor_id" => event.id,
      "event_id" => event.id,
      "number" => 1,
      "quote" => event.body,
      "action" => "Confirm capacity",
      "timing" => "unknown",
      "due" => "",
      "resolved" => false
    }

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => [action]}}
             end)

    insert_event!(account, %{body: "Unrelated update", occurred_at: DateTime.add(event.occurred_at, 60)})
    assert {:error, :timeout} = SalesReview.reconcile(account.id, fn _ -> {:error, :timeout} end, true)

    assert {:ok, %{accounts: [%{failed: true, commitments_pending: true, reminders: items}]}} =
             execute_tool(GetSalesPipeline, nil, %{})

    assert Enum.any?(items, &(&1["action"] == "Confirm capacity" and &1["stale"] == true))
    Repo.delete!(event)
    assert {:error, :llm_not_configured} = SalesReview.reconcile(account.id, outage)
    assert [%{"action" => "Send invoice"}] = SalesReview.follow_ups(account.id).reminders
  end

  test "independent promises survive a split and only cited completion retires an action" do
    account = insert_account!()
    promise = "We will send the first and second invoices and check the cache."
    first = insert_event!(account, %{body: String.duplicate("Background. ", 65) <> promise})
    last = insert_event!(account, %{body: "First invoice sent.", occurred_at: DateTime.add(first.occurred_at, 60)})

    invoice = %{
      "anchor_id" => first.id,
      "event_id" => first.id,
      "number" => 1,
      "quote" => promise,
      "action" => "Send first invoice",
      "resolved" => false,
      "due" => "2025-01-03"
    }

    check = %{invoice | "number" => 2, "action" => "Check cache", "due" => ""}
    second = %{invoice | "number" => 3, "action" => "Send second invoice", "due" => ""}

    extract = fn quote ->
      fn
        %{events: [_, _]} ->
          {:error, :no_result_submitted}

        %{open_commitments: []} ->
          {:ok, %{"deals" => [], "question" => "", "commitments" => [invoice, check, second]}}

        %{open_commitments: [_, _, _]} = input ->
          completed = %{invoice | "event_id" => last.id, "quote" => quote, "resolved" => true}
          unsupported = %{check | "event_id" => last.id, "quote" => last.body, "resolved" => true}
          assert Enum.map(input.commitment_context, & &1.body) == [first.body]
          premature = %{second | "event_id" => last.id, "quote" => last.body, "resolved" => true}
          {:ok, %{"deals" => [], "question" => "", "commitments" => [completed, unsupported, premature]}}
      end
    end

    assert {:error, :unsupported_sales_evidence} = SalesReview.reconcile(account.id, extract.(first.body))
    assert :ok = SalesReview.reconcile(account.id, extract.(last.body))
    assert {:ok, %{accounts: [group], deals: []}} = execute_tool(GetSalesPipeline, nil, %{})

    assert [
             %{"action" => "Check cache", "inferred" => true, "due" => "2025-01-08"},
             %{"action" => "Send second invoice"}
           ] = group.reminders

    refute inspect(Repo.one!(SalesReview).result) =~ first.body
  end

  test "standing billing instructions trigger preparation without authorizing a send or hiding notice review" do
    account = insert_account!(%{next_renewal_date: ~D[2027-05-10]})
    event = insert_event!(account, %{body: "Include the purchase order and updated recipients on future invoices."})

    change = %{
      "anchor_id" => event.id,
      "event_id" => event.id,
      "number" => 1,
      "quote" => event.body,
      "action" => "Prepare invoice with current recipients and purchase order",
      "resolved" => false,
      "timing" => "renewal",
      "due" => ""
    }

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => [change]}}
             end)

    assert [_, _] = items = SalesReview.follow_ups(account.id).reminders
    assert Enum.all?(items, &(&1["due"] == "2027-04-01" and &1["inferred"]))
    assert Enum.any?(items, &(&1["action"] == change["action"]))
    assert Enum.any?(items, &(&1["action"] == "Check renewal notice"))
  end

  test "account milestones work without events and honor only the current term's notice" do
    account =
      insert_account!(%{deal_stage: "negotiation", poc_end_date: ~D[2027-01-31], next_renewal_date: ~D[2027-05-10]})

    assert :ok = SalesReview.reconcile(account.id)
    assert [%{"due" => "2027-01-08"}, %{"due" => "2027-04-01"}] = SalesReview.follow_ups(account.id).reminders

    for {year, weeks} <- [{2026, 26}, {2027, 12}] do
      Repo.insert!(%Term{
        account_id: account.id,
        source: "manual",
        payment: "yearly",
        total: Decimal.new(100),
        start_date: Date.new!(year - 1, 5, 10),
        end_date: Date.new!(year, 5, 10),
        renewal_notice_weeks: weeks
      })
    end

    assert :ok = SalesReview.reconcile(account.id)

    assert [%{"timing" => "trial_end"}, %{"timing" => "renewal", "due" => "2027-02-08"}] =
             SalesReview.follow_ups(account.id).reminders

    Repo.update!(Ecto.Changeset.change(account, status: "churned"))
    assert :ok = SalesReview.reconcile(account.id)
    assert [] = SalesReview.follow_ups(account.id).reminders
  end

  test "explicit notice overrides default renewal preparation and service periods do not date invoice sends" do
    account = insert_account!(%{next_renewal_date: ~D[2027-05-10]})

    event =
      insert_event!(account, %{
        body: "Renewal notice at least 90 days before May 10, 2027. First invoice (Q1: 11 Dec 2026 to 10 Mar 2027).",
        occurred_at: ~U[2026-12-10 00:00:00Z]
      })

    renewal = %{
      "event_id" => event.id,
      "anchor_id" => event.id,
      "number" => 1,
      "action" => "Check renewal",
      "timing" => "renewal",
      "due" => "2027-05-10",
      "quote" => "May 10, 2027",
      "resolved" => false
    }

    invoice = %{
      renewal
      | "number" => 2,
        "action" => "Send first invoice",
        "timing" => "agreed",
        "due" => "2026-12-11",
        "quote" => "11 Dec 2026"
    }

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => [renewal, invoice]}}
             end)

    assert [
             %{
               "action" => "Check invoice timing and billing instructions before sending",
               "inferred" => true,
               "due" => "2026-12-10"
             },
             %{"inferred" => true, "due" => "2027-02-02"}
           ] =
             SalesReview.follow_ups(account.id).reminders
  end

  test "milestones drive internal check-ins without tasks and agreed dates stay exact" do
    account = insert_account!()

    cases = [
      {"month", "Start in January", "2027-01-01", "2027-01-01", true},
      {"trial_end", "Trial expires 2027-01-31", "2027-01-31", "2027-01-08", true},
      {"quarter", "Pilot planned Q2 2027", "2027-04-01", "2027-03-01", true},
      {"renewal", "Term ends 5 Oct 2027", "2027-10-05", "2027-09-01", true},
      {"agreed", "Send on May 5, 2027", "2027-05-05", "2027-05-05", false},
      {"trial_end", "Trial expires 2026-12-28", "2026-12-28", "2026-12-20", true},
      {"agreed", "Existing task due 2027-02-01", "2027-02-01", "2026-12-27", true},
      {"agreed", "Reminder: we will send tomorrow", "2026-12-21", "2026-12-21", false},
      {"agreed", "We will send on January 5", "2027-01-05", "2027-01-05", false},
      {"agreed", "Payment due 2027-06-04. Send on May 5, 2027", "2027-06-04", "2026-12-27", true}
    ]

    changes =
      for {timing, body, due, _, _} <- cases do
        event = insert_event!(account, %{body: body, occurred_at: ~U[2026-12-20 12:00:00Z]})

        %{
          "anchor_id" => event.id,
          "event_id" => event.id,
          "number" => 1,
          "quote" => body,
          "action" => "Check #{event.id}",
          "timing" => timing,
          "due" => due,
          "resolved" => false
        }
      end

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => changes}}
             end)

    assert {:ok, %{accounts: [group]}} = execute_tool(GetSalesPipeline, nil, %{})
    assert length(group.reminders) == length(cases)

    for {change, {_, _, _, expected, inferred}} <- Enum.zip(changes, cases) do
      item = Enum.find(group.reminders, &(&1["source_id"] == change["event_id"]))
      assert {item["due"], item["inferred"]} == {expected, inferred}
    end
  end

  test "linked tasks override inferred dates and early completion suppresses cached reminders" do
    account = insert_account!()
    user = insert_user!()
    event = insert_event!(account, %{body: "We will send the invoice."})
    due = Date.add(Date.utc_today(), 1)

    {:ok, task} =
      Tasks.create_task(%{title: "Send invoice", due_on: due, account_id: account.id, assignee_id: user.id}, user)

    action = %{
      "anchor_id" => event.id,
      "number" => 1,
      "event_id" => event.id,
      "quote" => event.body,
      "action" => "Send invoice",
      "due" => Date.to_iso8601(Date.add(due, 1)),
      "resolved" => false
    }

    assert :ok =
             SalesReview.reconcile(account.id, fn _ ->
               {:ok, %{"deals" => [], "question" => "", "commitments" => [action]}}
             end)

    assert {:ok, %{accounts: [group]}} = execute_tool(GetSalesPipeline, nil, %{})
    assert ["commitment:tomorrow:" <> _] = group.scheduled
    assert group.attention == []
    assert [reminder] = group.reminders
    assert reminder["task_id"] == task.id
    assert reminder["due"] == Date.to_iso8601(due)

    cached = fn _ -> flunk("unchanged timeline") end
    {:ok, task} = Tasks.update_task(task, %{due_on: Date.utc_today()}, user)
    assert :ok = SalesReview.reconcile(account.id, cached)

    assert {:ok, %{accounts: [%{scheduled: ["commitment:today:" <> _], attention: []}]}} =
             execute_tool(GetSalesPipeline, nil, %{})

    {:ok, _} = Tasks.complete_task(task, user)
    assert :ok = SalesReview.reconcile(account.id, cached)
    assert {:ok, %{accounts: [%{attention: [], reminders: []}]}} = execute_tool(GetSalesPipeline, nil, %{})
  end

  test "persistent provider throttling costs only two requests per attempt" do
    account = insert_account!()
    insert_event!(account, %{body: "Testing started"})
    caller = self()

    stub_provider(fn conn ->
      send(caller, :request)
      Req.Test.json(Plug.Conn.put_status(conn, 429), %{error: %{message: "Throttled"}})
    end)

    assert {:error, %{status: 429}} = SalesReview.reconcile(account.id)
    assert_received :request
    assert_received :request
    refute_received :request
  end

  test "structured inference keeps evidence outside instructions and distinguishes purchases in one meeting" do
    account = insert_account!()
    event = insert_event!(account, %{body: "Separate renewal and expansion evaluations started."})
    {:ok, %{"deals" => [renewal]}} = result(account, event)
    expansion = %{renewal | "kind" => "expansion", "decision_number" => 2}
    caller = self()

    stub_provider(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = JSON.decode!(body)
      messages = request["messages"]
      send(caller, {:messages, request["tool_choice"], messages})

      if Enum.any?(messages, &(&1["role"] == "tool")) do
        Req.Test.json(Plug.Conn.put_status(conn, 400), %{error: %{message: "Unexpected follow-up"}})
      else
        Req.Test.json(
          conn,
          tool_call("submit_result", %{"deals" => [renewal, expansion], "question" => "", "commitments" => []})
        )
      end
    end)

    assert :ok = SalesReview.reconcile(account.id)
    assert_receive {:messages, "required", messages}
    system = Enum.find(messages, &(&1["role"] == "system"))
    assert system["content"] =~ "binding commercial order"
    refute system["content"] =~ event.body
    assert Enum.any?(messages, &(&1["role"] == "user" and &1["content"] =~ event.body))
    session = Repo.get_by!(Session, account_id: account.id)
    refute inspect(session) =~ event.body
    audit = Repo.all(from e in Event, where: e.agent_session_id == ^session.id)
    assert audit != []
    refute inspect(audit) =~ event.body
    assert {:ok, report} = execute_tool(GetSalesPipeline, nil, %{})
    assert [%{id: a}, %{id: b}] = report.deals
    assert a != b
    assert [%{scheduled: [first, second], attention: []}] = report.accounts
    assert first != second
  end

  test "sweeps every real group, keeps linked evidence together and counts a shared renewal once" do
    parent = insert_account!(%{segment: :customer})
    child = insert_account!(%{parent_account_id: parent.id, deal_stage: "poc"})
    empty = insert_account!()
    event = insert_event!(child, %{body: "Testing started. Legal review started."})
    assert :ok = perform_job(ReconcileSales, %{})
    assert length(all_enqueued(worker: ReconcileSales)) == 2
    assert :ok = perform_job(ReconcileSales, %{account_id: empty.id})
    assert :ok = SalesReview.reconcile(child.id, fn _ -> result(parent, event) end)
    assert :ok = SalesReview.reconcile(parent.id, fn _ -> flunk("duplicate extraction") end)
    assert Repo.reload!(child).deal_stage == "poc"
    assert {:ok, report} = execute_tool(GetSalesPipeline, nil, %{"from" => "2025-01-01", "to" => "2025-01-04"})
    assert %{accounts: 3, groups: 2, no_evidence_groups: 1, pending_groups: 0} = report.quality
    assert report.metrics.overlap_days == 4
    assert [%{kind: "renewal", stage: "evaluating"}] = report.deals
    assert {:ok, detail} = execute_tool(GetSalesPipeline, nil, %{"account_id" => child.id})
    assert [%{"events" => events}] = detail.deals
    assert Enum.all?(events, &(&1["source_id"] == event.id))
    refute inspect(detail) =~ event.body
    assert {:ok, past} = execute_tool(GetSalesPipeline, nil, %{"as_of" => "2025-01-01"})
    assert past.deals == []

    Repo.update!(Ecto.Changeset.change(child, parent_account_id: empty.id))
    assert {:ok, regrouped} = execute_tool(GetSalesPipeline, nil, %{})
    assert regrouped.quality.pending_groups == 2
    assert regrouped.deals == []
  end

  test "rejects unrelated evidence and discards an extraction overtaken by a new event" do
    account = insert_account!()
    event = insert_event!(account, %{body: "Testing started. Legal review started."})
    other = insert_event!(insert_account!(), %{body: event.body})
    assert {:error, :unsupported_sales_evidence} = SalesReview.reconcile(account.id, fn _ -> result(account, other) end)

    assert {:error, :evidence_changed} =
             SalesReview.reconcile(account.id, fn _ ->
               insert_event!(account, %{body: "Actually, testing was postponed."})
               result(account, event)
             end)

    assert Repo.aggregate(SalesReview, :count) == 0
  end

  test "an unsupported quotation surfaces a failure and can be reconciled again without new evidence" do
    account = insert_account!()
    event = insert_event!(account, %{body: "Testing started. Legal review started."})
    invented = %{event | body: "The contract was signed."}

    assert {:error, :unsupported_sales_evidence} =
             SalesReview.reconcile(account.id, fn _ -> result(account, invented) end, true)

    assert {:ok, failed} = execute_tool(GetSalesPipeline, nil, %{})
    assert failed.quality.failed_groups == 1
    assert [%{attention: ["reconciliation_failed"], failure_reason: "unsupported_sales_evidence"}] = failed.accounts
    assert failed.deals == []
    assert :ok = SalesReview.reconcile(account.id, fn _ -> result(account, event) end)
    assert {:ok, recovered} = execute_tool(GetSalesPipeline, nil, %{})
    assert recovered.quality.failed_groups == 0
    assert [%{scheduled: ["overdue:" <> _], attention: []}] = recovered.accounts
  end

  test "recovers a long failed timeline, retrying only the rejected batch and joining the same purchase" do
    account = insert_account!()

    events =
      for n <- 1..91 do
        insert_event!(account, %{body: "Progress #{n}", occurred_at: DateTime.add(~U[2025-01-01 00:00:00Z], n)})
      end

    first = hd(events)
    last = List.last(events)
    assert {:error, _} = SalesReview.reconcile(account.id, fn _ -> {:error, {:provider, "private"}} end, true)
    assert {:ok, failed} = execute_tool(GetSalesPipeline, nil, %{})
    assert [%{failure_reason: "extraction_failed"}] = failed.accounts

    extract = fn input ->
      assert length(input.events) <= 10
      send(self(), {:batch, hd(input.events).id})

      cond do
        hd(input.events).id == first.id ->
          result(account, first)

        List.last(input.events).id != last.id ->
          {:ok, %{"deals" => [], "question" => ""}}

        !Map.has_key?(input, :retry_reason) ->
          result(account, first)

        true ->
          assert [%{"anchor_id" => anchor}] = input.current
          assert anchor == first.id
          {:ok, response} = result(account, last)
          {:ok, put_in(response, ["deals", Access.at(0), "anchor_id"], anchor)}
      end
    end

    assert :ok = SalesReview.reconcile(account.id, extract)
    assert_receive {:batch, id} when id == first.id
    refute_received {:batch, ^id}
    assert {:ok, report} = execute_tool(GetSalesPipeline, nil, %{"account_id" => account.id})
    assert report.quality.failed_groups == 0
    assert [%{"events" => facts}] = report.deals
    assert Enum.uniq(Enum.map(facts, & &1["source_id"])) == [first.id, last.id]
  end

  test "a rejected batch can recover in halves without allowing citations from the other half" do
    account = insert_account!()
    first = insert_event!(account, %{body: "Testing started"})
    last = insert_event!(account, %{body: "Legal review started", occurred_at: DateTime.add(first.occurred_at, 1)})

    extract = fn
      %{events: [_, _]} -> {:error, :no_result_submitted}
      %{events: [_], current: []} -> result(account, first)
      %{events: [_], current: [_]} -> result(account, first)
    end

    assert {:error, :unsupported_sales_evidence} = SalesReview.reconcile(account.id, extract, true)
    assert {:ok, %{deals: []}} = execute_tool(GetSalesPipeline, nil, %{})

    assert :ok =
             SalesReview.reconcile(account.id, fn
               %{events: [_], current: [%{"anchor_id" => anchor}]} ->
                 {:ok, raw} = result(account, last)
                 {:ok, put_in(raw, ["deals", Access.at(0), "anchor_id"], anchor)}

               input ->
                 extract.(input)
             end)

    assert {:ok, %{deals: [%{"events" => facts}]}} = execute_tool(GetSalesPipeline, nil, %{"account_id" => account.id})
    assert Enum.uniq(Enum.map(facts, & &1["source_id"])) == [first.id, last.id]
  end

  test "a timed-out batch resumes in smaller pieces without replaying its prefix or splitting later batches" do
    account = insert_account!()

    for n <- 1..23, do: insert_event!(account, %{occurred_at: DateTime.add(~U[2025-01-01 00:00:00Z], n)})

    ok = {:ok, %{"deals" => [], "question" => ""}}

    assert {:error, :timeout} =
             SalesReview.reconcile(
               account.id,
               fn batch ->
                 if hd(batch.events).date.second == 1, do: ok, else: {:error, :timeout}
               end,
               true
             )

    assert :ok =
             SalesReview.reconcile(account.id, fn batch ->
               send(self(), {:chunk, hd(batch.events).date.second, length(batch.events)})
               ok
             end)

    assert_received {:chunk, 11, 5}
    assert_received {:chunk, 16, 5}
    assert_received {:chunk, 21, 3}
    refute_received {:chunk, _, _}
  end

  test "a failed batch resumes without publishing partial deals or reusing changed evidence" do
    account = insert_account!()
    first = insert_event!(account, %{body: "Testing started"})
    for n <- 1..10, do: insert_event!(account, %{occurred_at: DateTime.add(first.occurred_at, n)})

    fail_last = fn
      %{current: []} -> result(account, first)
      _ -> {:error, {:session_exit, :timeout}}
    end

    assert {:error, {:session_exit, :timeout}} = SalesReview.reconcile(account.id, fail_last, true)

    assert {:ok, %{deals: [], accounts: [%{failure_reason: "timeout", failed_batch: 2, total_batches: 2}]}} =
             execute_tool(GetSalesPipeline, nil, %{})

    assert {:error, _} =
             SalesReview.reconcile(
               account.id,
               fn %{events: [_], current: [_]} ->
                 {:error, %{status: 429, reason: "private"}}
               end,
               true
             )

    assert {:ok, %{accounts: [%{failure_reason: "provider_http_429"}]}} = execute_tool(GetSalesPipeline, nil, %{})
    insert_event!(account, %{occurred_at: DateTime.add(first.occurred_at, 11)})

    assert {:error, _} =
             SalesReview.reconcile(account.id, fn input ->
               if input.current == [], do: send(self(), :restarted)
               fail_last.(input)
             end)

    assert_received :restarted

    assert :ok =
             SalesReview.reconcile(account.id, fn %{events: [_, _], current: [_]} ->
               {:ok, %{"deals" => [], "question" => ""}}
             end)

    assert {:ok, %{deals: [%{stage: "evaluating"}], quality: %{failed_groups: 0}}} =
             execute_tool(GetSalesPipeline, nil, %{})
  end

  test "a later batch cannot reopen a closed purchase and a retry retains its last verified identity" do
    account = insert_account!()
    first = insert_event!(account, %{body: "Order signed"})
    {:ok, raw} = result(account, first)
    won = put_in(raw, ["deals", Access.at(0), "events", Access.at(0), "value"], "won")
    assert :ok = SalesReview.reconcile(account.id, fn _ -> {:ok, won} end)

    for n <- 1..9, do: insert_event!(account, %{occurred_at: DateTime.add(first.occurred_at, n)})
    last = insert_event!(account, %{body: "Testing again", occurred_at: DateTime.add(first.occurred_at, 10)})
    {:ok, later} = result(account, last)
    reopened = put_in(later, ["deals", Access.at(0), "anchor_id"], first.id)

    assert {:error, :inconsistent_purchase} =
             SalesReview.reconcile(
               account.id,
               fn
                 %{current: []} -> {:ok, won}
                 _ -> {:ok, reopened}
               end,
               true
             )

    assert {:ok, %{deals: [], accounts: [%{failure_reason: "inconsistent_purchase"}]}} =
             execute_tool(GetSalesPipeline, nil, %{})

    assert :ok =
             SalesReview.reconcile(account.id, fn input ->
               assert [%{"anchor_id" => anchor}] = input.previous
               assert anchor == first.id
               if input.current == [], do: {:ok, won}, else: result(account, last)
             end)

    assert {:ok, %{deals: [%{stage: "won"}, %{stage: "evaluating"}]}} = execute_tool(GetSalesPipeline, nil, %{})
  end

  test "legal review alone cannot advance a purchase to signature, even on a cached review" do
    account = insert_account!()
    event = insert_event!(account, %{body: "The buyer is evaluating. Legal now has the MSA for review."})
    {:ok, raw} = result(account, event)

    ready = %{
      "type" => "stage",
      "value" => "ready_to_sign",
      "date" => "2025-01-02",
      "event_id" => event.id,
      "quote" => "Legal now has the MSA for review."
    }

    selected = %{ready | "value" => "selected"}
    proposed = update_in(raw, ["deals", Access.at(0), "events"], &(&1 ++ [selected, ready]))
    assert :ok = SalesReview.reconcile(account.id, fn _ -> {:ok, proposed} end)
    assert {:ok, %{deals: [%{stage: "evaluating"}]}} = execute_tool(GetSalesPipeline, nil, %{})

    review = Repo.one!(SalesReview)
    stale = ready |> Map.drop(["quote", "event_id"]) |> Map.put("source_id", event.id)

    old =
      update_in(review.result, ["deals", Access.at(0), "events"], &(&1 ++ [%{stale | "value" => "selected"}, stale]))

    Repo.update!(Ecto.Changeset.change(review, result: old))
    assert :ok = SalesReview.reconcile(account.id, fn _ -> flunk("unchanged evidence") end)
    assert {:ok, %{deals: [%{stage: "evaluating"}]}} = execute_tool(GetSalesPipeline, nil, %{})
    assert Repo.aggregate(SalesReview, :count) == 2
  end

  test "signature readiness requires approval and actual routing" do
    for {body, stage} <- [
          {"Legal approved the agreement.", "evaluating"},
          {"Security approved the integration.", "evaluating"},
          {"Finance approval was secured. Security is still reviewing.", "selected"},
          {"The buyer chose us pending legal approval.", "selected"},
          {"The order was not approved or sent for signature.", "evaluating"},
          {"The order was approved and sent for signature.", "ready_to_sign"}
        ] do
      account = insert_account!()
      event = insert_event!(account, %{body: body})
      {:ok, raw} = result(account, event)

      proposed =
        update_in(raw, ["deals", Access.at(0), "events"], fn [fact | _] ->
          [
            fact,
            %{fact | "value" => "selected", "date" => "2025-01-02"},
            %{fact | "value" => "ready_to_sign", "date" => "2025-01-03"}
          ]
        end)

      assert :ok = SalesReview.reconcile(account.id, fn _ -> {:ok, proposed} end)
      assert {:ok, %{deals: [%{stage: ^stage}]}} = execute_tool(GetSalesPipeline, nil, %{"account_id" => account.id})
    end
  end

  defp result(account, event) do
    events =
      for {type, value} <- [{"stage", "evaluating"}, {"start", "poc"}, {"start", "legal"}] do
        %{"type" => type, "value" => value, "date" => "2025-01-01", "quote" => event.body, "event_id" => event.id}
      end

    {:ok,
     %{
       "question" => "",
       "deals" => [
         %{
           "account_id" => account.id,
           "anchor_id" => event.id,
           "decision_number" => 1,
           "kind" => "renewal",
           "product" => "Cache",
           "events" => events,
           "due" => "2025-02-01"
         }
       ]
     }}
  end
end
