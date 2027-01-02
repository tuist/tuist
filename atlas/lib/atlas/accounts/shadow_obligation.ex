defmodule Atlas.Accounts.ShadowObligation do
  @moduledoc "Read-only supervision of sales work. It writes its own records and audit entries and raises due checks, never customer actions."
  use Atlas.Schema

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Commitments
  alias Atlas.Accounts.ContractValue
  alias Atlas.Accounts.ConversationChecks
  alias Atlas.Accounts.Invoices
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.ShadowObligationCheck
  alias Atlas.Accounts.Workers.ReviewTrial
  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Audit
  alias Atlas.Audit.Activity
  alias Atlas.Licenses.License
  alias Atlas.Repo

  schema "shadow_obligations" do
    belongs_to :account, Account
    field :source_key, :string
    field :action, :string
    field :evidence, :map
    field :deadline, :date
    field :check_on, :date
    field :state, :string
    field :reason, :string
    field :nudged_on, :date
    timestamps(type: :utc_datetime_usec)
  end

  def report(id) do
    check = Repo.get(ShadowObligationCheck, id)
    now = DateTime.utc_now()

    gaps =
      cond do
        is_nil(check) -> ["not_checked"]
        DateTime.diff(now, check.checked_at, :hour) >= 2 -> ["supervisor_late" | check.gaps]
        true -> check.gaps
      end

    rows =
      Repo.all(
        from o in __MODULE__,
          where: o.account_id == ^id,
          order_by: [o.check_on, o.source_key],
          select: map(o, [:id, :source_key, :action, :evidence, :deadline, :check_on, :state, :reason])
      )

    today = DateTime.to_date(now)

    obligations =
      for row <- rows do
        due =
          row.state not in ~w(completed cancelled) and not is_nil(row.check_on) and not Date.after?(row.check_on, today)

        Map.put(row, :check_due, due)
      end

    %{
      account_id: id,
      mode: "shadow",
      owner: "sales",
      checked_at: check && check.checked_at,
      gaps: gaps,
      obligations: obligations
    }
  end

  # Invoices settle in Stripe, and single messages or proposals alone were too unreliable to raise.
  @nudged ~w(trial sale owed msa term renewal)
  @contract_gaps ~w(missing_term conflicting_renewal_date order_term_mismatch)

  defp due(today) do
    from o in __MODULE__,
      join: a in assoc(o, :account),
      as: :account,
      where: o.state not in ["completed", "cancelled"] and o.check_on <= ^today,
      where: fragment("split_part(?, ':', 1)", o.source_key) in ^@nudged,
      where: is_nil(a.not_an_account_at) and (is_nil(a.status) or a.status != "churned")
  end

  @doc "Returns the due checks of one account that Atlas raises by itself."
  def due_checks(account_id) do
    Repo.all(from o in due(Date.utc_today()), where: o.account_id == ^account_id, order_by: [o.check_on, o.source_key])
  end

  @doc "Raises checks that became due, and repeats the ones still open after a week."
  def nudge(today) do
    Repo.transact(fn ->
      week = Date.add(today, -7)

      ids =
        Repo.all(
          from o in due(today),
            where: is_nil(o.nudged_on) or o.nudged_on < o.check_on or o.nudged_on <= ^week,
            select: o.id
        )

      # Without a destination the checks stay unraised, so enabling delivery does not lose them.
      if ids != [] and SalesAlert.enqueue_nudge(today) == :queued do
        Repo.update_all(from(o in __MODULE__, where: o.id in ^ids), set: [nudged_on: today])
      end

      {:ok, length(ids)}
    end)
  end

  @doc "Returns what one day's nudge still has open: fixed labels and dates, never evidence text."
  def nudged(date) do
    rows =
      Repo.all(
        from [o, account: a] in due(date),
          where: o.nudged_on == ^date,
          order_by: [a.name, a.id, o.check_on, o.source_key],
          select: {%{account_id: a.id, name: a.name}, %{action: o.action, since: o.check_on}}
      )

    accounts =
      for chunk <- Enum.chunk_by(rows, &elem(&1, 0)),
          do: chunk |> hd() |> elem(0) |> Map.put(:steps, Enum.map(chunk, &elem(&1, 1)))

    %{accounts: accounts, data_gaps: if(Date.day_of_week(date) == 1, do: data_gaps(), else: [])}
  end

  defp data_gaps do
    exceptions = SalesReview.exceptions()

    rows =
      Repo.all(
        from a in Account,
          left_join: c in ShadowObligationCheck,
          on: a.id == c.account_id,
          where: fragment("? && ?", c.gaps, ^@contract_gaps) or a.id in ^Map.keys(exceptions),
          where: is_nil(a.not_an_account_at),
          order_by: [a.name, a.id],
          select: %{account_id: a.id, name: a.name, gaps: c.gaps}
      )

    for row <- rows do
      contract = Enum.filter(row.gaps || [], &(&1 in @contract_gaps))
      %{row | gaps: contract ++ Map.get(exceptions, row.account_id, [])}
    end
  end

  def check(root, ids) do
    Repo.transact(fn ->
      # Serialize overlapping groups in the same order even after reparenting.
      accounts =
        Repo.all(
          from a in Account, where: a.id in ^ids and is_nil(a.not_an_account_at), order_by: a.id, lock: "FOR UPDATE"
        )

      if ConversationChecks.group_ids(root) == Enum.map(accounts, & &1.id) do
        supervise_group(root, accounts, DateTime.utc_now())
        {:ok, :checked}
      else
        {:ok, :regrouped}
      end
    end)
  end

  defp supervise_group(root, accounts, now) do
    {proposals, gaps} =
      case SalesReview.shadow_proposals(root, accounts) do
        {:ok, items} -> {Enum.group_by(items, & &1["account_id"]), []}
        {:error, gap} -> {%{}, [gap]}
      end

    ids = Enum.map(accounts, & &1.id)
    existing = Map.new(Repo.all(from c in ShadowObligationCheck, where: c.account_id in ^ids), &{&1.account_id, &1})
    checks = Map.new(ids, fn id -> {id, existing[id] || %ShadowObligationCheck{account_id: id}} end)
    previous = Map.new(checks, fn {id, check} -> {id, check.conversation_revisions} end)
    scheduled = ConversationChecks.schedule(previous, DateTime.to_date(now))

    for account <- Repo.preload(accounts, [:invoices, :terms]) do
      {revisions, coverage} = scheduled[account.id]
      supervise(account, Map.get(proposals, account.id, []), coverage ++ gaps, now, checks[account.id], revisions)
    end
  end

  defp supervise(account, proposals, gaps, now, check, revisions) do
    id = account.id
    today = DateTime.to_date(now)
    previous = Repo.all(from o in __MODULE__, where: o.account_id == ^id) |> Map.new(&{&1.source_key, &1})
    billing = billing_gap(account, now)
    gaps = contract_gaps(account, today) ++ if(billing, do: [billing | gaps], else: gaps)

    milestones = trials(account, previous) ++ renewals(account, previous, today)

    conversations =
      for {"conversation:" <> _ = key, row} <- previous, Map.has_key?(revisions, row.evidence["thread"]) do
        {key, %{reason: row.reason, check_on: row.check_on}}
      end

    observations =
      milestones ++
        sale_checks(account, previous, today) ++
        conversations ++
        Enum.map(account.invoices, &invoice(&1, billing)) ++ Enum.map(proposals, &proposal(&1, milestones))

    reconcile(id, previous, observations, today)

    check
    |> Ecto.Changeset.change(checked_at: now, gaps: gaps, conversation_revisions: revisions)
    |> Repo.insert_or_update!()
  end

  def record_conversation(id, thread, messages, observations, complete) do
    Repo.transact(fn ->
      ids = ConversationChecks.group_ids(id)
      Repo.all(from a in Account, where: a.id in ^ids, order_by: a.id, select: a.id, lock: "FOR UPDATE")
      owners = Map.new(messages, &{&1.id, &1.account_id})
      participants = owners |> Map.values() |> Enum.uniq()
      checks = Repo.all(from c in ShadowObligationCheck, where: c.account_id in ^participants)

      with ^ids <- ConversationChecks.group_ids(id),
           ^messages <- ConversationChecks.thread(ids, thread),
           true <- length(checks) == length(participants),
           true <- Enum.all?(checks, &match?(%{^thread => nil}, &1.conversation_revisions)) do
        hash = if complete, do: ConversationChecks.revision(messages)
        grouped = Enum.group_by(observations, fn {_, attrs} -> Map.fetch!(owners, attrs.evidence["anchor_id"]) end)
        for check <- checks, do: save_conversation(check, thread, hash, Map.get(grouped, check.account_id, []))
        {:ok, if(complete, do: :saved, else: :partial)}
      else
        _ -> {:error, :changed}
      end
    end)
  end

  defp save_conversation(check, thread, hash, observations) do
    id = check.account_id
    keys = Enum.map(observations, &elem(&1, 0))

    previous =
      Repo.all(
        from o in __MODULE__, where: o.account_id == ^id and (o.evidence["thread"] == ^thread or o.source_key in ^keys)
      )
      |> Map.new(&{&1.source_key, &1})

    if hash do
      reconcile(id, previous, observations, Date.utc_today())
    else
      # A partial review may discover work, but cannot revise or displace an existing check.
      new =
        for {key, attrs} <- observations,
            not Map.has_key?(previous, key),
            do: {key, %{attrs | reason: "conversation_partial", check_on: nil}}

      reconcile(id, %{}, new, Date.utc_today())
    end

    revisions = Map.put(check.conversation_revisions, thread, hash)
    gaps = ConversationChecks.gaps(revisions, check.gaps)
    Repo.update!(Ecto.Changeset.change(check, conversation_revisions: revisions, gaps: gaps))
  end

  defp reconcile(id, previous, observations, today) do
    remaining =
      Enum.reduce(observations, previous, fn {key, attrs}, unmatched ->
        {old, rest} = Map.pop(unmatched, key)
        row = old || %__MODULE__{account_id: id, source_key: key}
        attrs = preserve_check(row, attrs)
        save(row, mark_stale(key, attrs, today), today)
        rest
      end)

    # Disappearance, including an agent reporting resolution, is not proof of completion.
    # A promise the latest review no longer finds open would nag forever, so it is withdrawn.
    # So is the check on a sale that closed, went quiet or gained a POC of its own, and the one
    # on an account date once recorded terms take over.
    for {key, row} <- remaining, row.state not in ~w(completed cancelled) do
      withdrawn = if String.starts_with?(key, ["owed:", "sale:", "renewal:"]), do: %{state: "cancelled"}, else: %{}
      save(row, Map.put(withdrawn, :reason, "source_unconfirmed"), today)
    end
  end

  defp mark_stale("owed:" <> _, attrs, today) do
    if Date.diff(today, attrs.check_on) > 30, do: %{attrs | reason: "stale_promise"}, else: attrs
  end

  defp mark_stale("conversation:" <> _, %{check_on: %Date{} = date} = attrs, today) do
    if Date.diff(today, date) > 30, do: %{attrs | reason: "stale_conversation"}, else: attrs
  end

  defp mark_stale(_, attrs, _), do: attrs

  defp preserve_check(
         %{source_key: "conversation:" <> _, check_on: %Date{} = date} = row,
         %{evidence: evidence} = attrs
       ) do
    if row.evidence["timing"] == "unspecified" and evidence["timing"] == "explicit" and is_nil(attrs.reason) do
      attrs
    else
      %{attrs | check_on: Enum.min([date, attrs.check_on], Date)}
    end
  end

  defp preserve_check(%{source_key: "trial:" <> _, check_on: %Date{} = date}, %{evidence: %{"pending" => true}} = attrs) do
    %{attrs | check_on: earliest_check(date, attrs.check_on, Date.utc_today())}
  end

  defp preserve_check(_, attrs), do: attrs

  defp observation_state(%{state: state}, _, _) when not is_nil(state), do: state
  defp observation_state(%{reason: reason}, _, _) when not is_nil(reason), do: "unknown"

  defp observation_state(_, check_on, today) do
    if Date.after?(check_on, today), do: "waiting", else: "ready"
  end

  defp save(row, attrs, today) do
    attrs =
      if attrs[:reason] && (is_nil(attrs[:check_on]) or (row.deadline != nil and is_nil(attrs[:deadline]))) do
        Map.drop(attrs, [:deadline, :check_on])
      else
        attrs
      end

    check_on = Map.get(attrs, :check_on, row.check_on)
    state = observation_state(attrs, check_on, today)
    changeset = Ecto.Changeset.change(row, Map.put(attrs, :state, state))

    if map_size(changeset.changes) > 0 do
      saved = Repo.insert_or_update!(changeset)

      Audit.record(
        "shadow_obligation.changed",
        %{
          target_type: "shadow_obligation",
          target_id: saved.id,
          metadata: %{
            "account_id" => saved.account_id,
            "from" => row.state,
            "to" => state,
            "reason" => saved.reason,
            "deadline" => saved.deadline,
            "check_on" => saved.check_on
          }
        },
        interface: "worker"
      )
    end
  end

  defp trials(account, previous) do
    pocs =
      Repo.all(
        from p in POC,
          where: p.account_id == ^account.id and p.status != "draft",
          select: map(p, [:id, :account_id, :title, :starts_on, :ends_on, :status])
      )

    expiry = Commitments.account_milestone("trial_end", account)
    active = Enum.filter(pocs, &(&1.status == "active"))
    conflict = if not Enum.any?(active, &(&1.ends_on == expiry)), do: expiry

    rows =
      Enum.flat_map(pocs, fn
        %{status: "active"} = p ->
          {key, attrs} = trial(p.id, p.ends_on, nil, conflict)
          input = ReviewTrial.snapshot(p)
          revision = ReviewTrial.revision(input)

          evidence =
            case previous[key] do
              %{evidence: %{"revision" => ^revision} = saved} ->
                saved

              _ when input.sources == [] ->
                %{}

              _ ->
                Oban.insert!(ReviewTrial.new(%{account_id: account.id, poc_id: p.id}))
                %{"pending" => true}
            end

          trial_checks(account, key, attrs, evidence) ++ open_promises(previous, p.id, evidence)

        p ->
          [trial(p.id, p.ends_on, "completed", nil)]
      end)

    if expiry && active == [] && not Enum.any?(pocs, &(&1.ends_on == expiry)) do
      [trial(account.id, expiry, nil, nil) | rows]
    else
      rows
    end
  end

  # A review in progress says nothing about promises the last one found.
  defp open_promises(previous, poc_id, %{"pending" => true}) do
    for {"owed:" <> rest = key, row} <- previous,
        String.starts_with?(rest, poc_id),
        row.state != "cancelled",
        do: {key, %{reason: row.reason, check_on: row.check_on, evidence: row.evidence}}
  end

  defp open_promises(_, _, _), do: []

  # Most sales never get a POC record. Review those with sales activity in the last 90 days.
  defp sale_checks(account, previous, today) do
    with %{} = sale <- ReviewTrial.subject(account, nil),
         input = ReviewTrial.snapshot(sale),
         true <- Enum.any?(input.sources, &(&1[:kind] != "document" and Date.diff(today, &1.date) <= 90)) do
      {key, attrs} = sale(account.id)
      revision = ReviewTrial.revision(input)

      case previous[key] do
        %{evidence: %{"revision" => ^revision} = saved} ->
          trial_checks(account, key, attrs, saved)

        row ->
          Oban.insert!(ReviewTrial.new(%{account_id: account.id}))
          [{key, pending_sale(row, attrs)} | open_promises(previous, account.id, %{"pending" => true})]
      end
    else
      _ -> []
    end
  end

  defp pending_sale(nil, attrs), do: %{attrs | reason: "sale_review_pending"}

  # The last check stands, and a quiet sale stays quiet, until the new review finishes.
  defp pending_sale(row, _) do
    %{
      reason: "sale_review_pending",
      check_on: row.check_on,
      evidence: row.evidence,
      state: if(row.state == "cancelled", do: "cancelled")
    }
  end

  defp sale(id) do
    {"sale:#{id}",
     %{
       action: "Check the next step in this sale",
       evidence: %{"source_id" => id},
       state: nil,
       deadline: nil,
       check_on: nil,
       reason: nil
     }}
  end

  def record_trial(id, poc_id, revision, facts) do
    Repo.transact(fn ->
      account = Repo.one(from a in Account, where: a.id == ^id and is_nil(a.not_an_account_at), lock: "FOR UPDATE")
      key = if poc_id, do: "trial:#{poc_id}", else: "sale:#{id}"

      with %Account{} <- account,
           %{} = poc <- ReviewTrial.subject(account, poc_id),
           ^revision <- ReviewTrial.revision(ReviewTrial.snapshot(poc)),
           %__MODULE__{} = row <- Repo.get_by(__MODULE__, account_id: id, source_key: key) do
        {_, attrs} = if poc_id, do: reviewed_trial(poc, row.evidence["conflicting_expiry"]), else: sale(id)
        evidence = %{"revision" => revision, "findings" => facts}
        observations = trial_checks(Repo.preload(account, :terms), key, attrs, evidence)
        keys = Enum.map(observations, &elem(&1, 0))
        existing = Repo.all(from o in __MODULE__, where: o.account_id == ^id and o.source_key in ^keys)
        reconcile(id, Map.new(existing, &{&1.source_key, &1}), observations, Date.utc_today())
        {:ok, :saved}
      else
        _ -> {:error, :changed}
      end
    end)
  end

  defp reviewed_trial(poc, conflict), do: trial(poc.id, poc.ends_on, nil, conflict && Date.from_iso8601!(conflict))

  defp trial_checks(account, key, attrs, review) do
    expires = Repo.one(from l in License, where: l.account_id == ^account.id, select: max(l.expires_on))

    evidence =
      attrs.evidence
      |> Map.merge(Map.take(review, ~w(revision findings pending)))
      |> Map.merge(%{"account_plan" => account.plan_tier, "license_expires_on" => expires && Date.to_iso8601(expires)})

    facts = evidence["findings"] || %{}
    attrs = account |> commercial_check(%{attrs | evidence: evidence}, facts) |> quiet_sale(key)
    rows = [{key, attrs} | owed_checks(key, facts["owed"] || [])]

    case facts["agreement"] do
      nil ->
        rows

      source ->
        archive = %{
          action: "Verify the final master agreement is archived",
          evidence: source,
          reason: "agreement_unverified",
          deadline: nil,
          check_on: Date.from_iso8601!(source["date"])
        }

        rows ++ [{"msa:#{attrs.evidence["source_id"]}", archive}]
    end
  end

  # Without a trial there is no expiry to fall back on, so a sale with no open step has no check.
  defp quiet_sale(%{check_on: nil} = attrs, "sale:" <> _), do: %{attrs | state: "cancelled", reason: "no_open_step"}
  defp quiet_sale(attrs, _), do: attrs

  # The next move is ours, whatever stage the purchase is in.
  defp owed_checks(key, owed) do
    [_, id] = String.split(key, ":", parts: 2)

    for %{"value" => value, "date" => date} = source <- owed do
      {"owed:#{id}:#{value}",
       %{
         action: owed_action(value),
         evidence: source,
         reason: nil,
         deadline: nil,
         check_on: Date.add(Date.from_iso8601!(date), 3)
       }}
    end
  end

  defp owed_action("owe_terms"), do: "Check that we sent the promised pricing or contract"
  defp owed_action("owe_access"), do: "Check that we delivered the promised license, access or fix"
  defp owed_action("owe_answer"), do: "Check that we sent the promised documents or answer"

  defp commercial_check(account, attrs, %{"order" => %{"value" => "signed", "source_id" => id}} = facts) do
    order = ReviewTrial.signed_order(account, id)
    signal = if order, do: NaiveDateTime.to_date(order.inserted_at), else: Date.from_iso8601!(facts["order"]["date"])

    attrs = %{
      attrs
      | evidence: Map.put(attrs.evidence, "commercial_order_verified", not is_nil(order)),
        check_on: signal
    }

    if order && is_nil(facts["blocker"]) do
      %{attrs | action: "Reconcile the signed commercial order with this sale", reason: "verify_purchase_link"}
    else
      %{attrs | action: "Verify commercial signature and outstanding approvals", reason: "signature_unverified"}
    end
  end

  defp commercial_check(_, attrs, %{"order" => %{"value" => "reported_signed", "date" => date}}) do
    %{
      attrs
      | action: "File the signed contract and verify it",
        check_on: Date.from_iso8601!(date),
        reason: "signature_unverified"
    }
  end

  # A self-serve plan has no order to chase, so the trial check stands.
  defp commercial_check(_, attrs, %{"order" => %{"value" => "self_serve"}}), do: attrs

  defp commercial_check(_, attrs, facts) do
    source = commercial_signal(facts)

    cond do
      source ->
        signal = Date.from_iso8601!(source["date"])

        %{
          attrs
          | action: commercial_action(source["value"]),
            check_on: earliest_check(Date.add(signal, 7), attrs.check_on, signal),
            reason: attrs.reason || "verify_commercial_progress"
        }

      attrs.evidence["pending"] ->
        %{attrs | reason: attrs.reason || "trial_review_pending"}

      true ->
        attrs
    end
  end

  # Sending an order for signature supersedes reviews reported before it.
  defp commercial_signal(%{
         "buyer" => _,
         "blocker" => %{"date" => blocker},
         "order" => %{"value" => "sent", "date" => sent} = order
       })
       when sent > blocker, do: order

  # Our own quote or a planned review says nothing about the purchase until the buyer takes a step.
  defp commercial_signal(%{"buyer" => _} = facts), do: facts["blocker"] || facts["order"] || facts["terms"]
  defp commercial_signal(%{"order" => order}), do: order
  defp commercial_signal(%{"terms" => %{"value" => "agreed"} = terms}), do: terms
  defp commercial_signal(_), do: nil

  # A trial check that fell before the signal cannot date work the signal created.
  defp earliest_check(date, trial, signal) do
    if trial && not Date.before?(trial, signal), do: Enum.min([date, trial], Date), else: date
  end

  defp commercial_action(stage) when stage in ~w(privacy legal procurement), do: "Check #{stage} review before signing"
  defp commercial_action("sent"), do: "Check commercial signature status"
  defp commercial_action("proposed"), do: "Check buyer response to commercial terms"
  defp commercial_action(_), do: "Check approval and signing status of the commercial order"

  defp trial(id, ends_on, state, conflict) do
    earliest = [ends_on, conflict] |> Enum.reject(&is_nil/1) |> Enum.min(Date, fn -> nil end)

    check_on =
      if earliest do
        {date, _} = Commitments.account_date("trial_end", earliest, id, nil, [])
        Date.from_iso8601!(date)
      end

    {"trial:#{id}",
     %{
       action: "Check trial conversion",
       evidence: %{"source_id" => id, "conflicting_expiry" => conflict && Date.to_iso8601(conflict)},
       state: state,
       deadline: ends_on,
       check_on: check_on,
       reason:
         cond do
           conflict -> "conflicting_expiry"
           is_nil(ends_on) and is_nil(state) -> "missing_expiry"
           true -> nil
         end
     }}
  end

  defp renewals(%{status: "churned"}, _, _), do: []
  defp renewals(%{deal_stage: "closed_lost"}, _, _), do: []

  defp renewals(account, previous, today) do
    terms =
      for term <- account.terms, term.end_date, check = term_renewal(term, account.terms, previous, today), do: check

    target = account.next_renewal_date

    # Recorded terms carry their own checks. A disagreeing account date is a gap, not a second renewal.
    if target && terms == [] do
      [renewal("renewal:#{account.id}", target, nil, renewal_source(account.id, target)) | terms]
    else
      terms
    end
  end

  # A later term proves the renewal happened, so it closes a check already on record.
  defp term_renewal(term, terms, previous, today) do
    key = "term:#{term.id}"
    renewed = ContractValue.renewal(term, terms) != nil

    if Map.has_key?(previous, key) or not (renewed or Date.before?(term.end_date, today)) do
      {key, check} = renewal(key, term.end_date, term.renewal_notice_weeks, %{"source" => "term"})
      {key, if(renewed, do: Map.put(check, :state, "completed"), else: check)}
    end
  end

  defp contract_gaps(%{status: "churned"}, _), do: []
  defp contract_gaps(%{deal_stage: "closed_lost"}, _), do: []

  defp contract_gaps(%{terms: []} = account, _) do
    if account.segment == :customer, do: ["missing_term"], else: []
  end

  defp contract_gaps(%{terms: terms} = account, today) do
    ends = for term <- terms, is_nil(ContractValue.renewal(term, terms)), do: term.end_date
    mismatch = Enum.any?(ReviewTrial.signed_periods(account), &(not recorded?(&1, terms, today)))

    if(account.next_renewal_date in ends, do: [], else: ["conflicting_renewal_date"]) ++
      if mismatch, do: ["order_term_mismatch"], else: []
  end

  # An order can span several yearly terms, and some terms end on the anniversary instead of
  # the day before. An expired order no longer affects a check.
  defp recorded?({start, finish}, terms, today) do
    Date.before?(finish, today) or
      (Enum.any?(terms, &(&1.start_date == start)) and
         Enum.any?(terms, &(&1.end_date in [finish, Date.add(finish, 1)])))
  end

  # An account date is a projection, never independent confirmation of a signature.
  defp renewal_source(id, target) do
    latest =
      Repo.one(
        from a in Activity,
          where: a.action == "account.updated" and a.target_id == ^id,
          where: not is_nil(fragment("? #> '{changed,next_renewal_date}'", a.metadata)),
          order_by: [desc: a.occurred_at, desc: a.id],
          limit: 1,
          select: a.metadata
      )

    date = Date.to_iso8601(target)

    case latest do
      %{"changed" => %{"next_renewal_date" => ^date}, "order_form_id" => doc} when is_binary(doc) ->
        %{"source" => "account", "order_form_id" => doc}

      _ ->
        %{"source" => "account"}
    end
  end

  defp renewal(key, target, weeks, source) do
    {date, _} = Commitments.account_date("renewal", target, nil, weeks, [])

    {key,
     %{
       action: "Check renewal notice",
       evidence: Map.merge(source, %{"term_end" => Date.to_iso8601(target), "notice_weeks" => weeks}),
       deadline: if(weeks, do: Date.add(target, -7 * weeks)),
       check_on: Date.from_iso8601!(date),
       reason: nil
     }}
  end

  defp invoice_state(%{status: "draft"}, _), do: {nil, "send_date_unverified"}
  defp invoice_state(%{source: "stripe"}, gap) when not is_nil(gap), do: {nil, gap}
  defp invoice_state(%{status: "paid"}, _), do: {"completed", nil}
  defp invoice_state(%{status: "void"}, _), do: {"cancelled", nil}
  defp invoice_state(%{status: "open", due_date: date}, _), do: {nil, if(is_nil(date), do: "missing_payment_date")}
  defp invoice_state(_, _), do: {nil, "unverified_status"}

  defp invoice(invoice, gap) do
    {state, reason} = invoice_state(invoice, gap)

    # Never convert a payment deadline to a send instruction.
    due = if invoice.status == "open", do: invoice.due_date

    {"invoice:#{invoice.id}",
     %{
       action: "Check invoice settlement",
       evidence: %{
         "status" => invoice.status,
         "source" => invoice.source,
         "positive_amount" => invoice.amount_value && Decimal.gt?(invoice.amount_value, 0)
       },
       deadline: due,
       check_on: due,
       state: state,
       reason: reason
     }}
  end

  defp proposal(item, milestones) do
    due = Date.from_iso8601!(item["due"])

    reason =
      cond do
        item["stale"] -> "stale_proposal"
        is_nil(item["verified_check"]) -> "agent_proposal"
        true -> milestone_gap(item, milestones)
      end

    {"proposal:#{item["id"]}",
     %{
       action: if(reason, do: item["action"], else: item["verified_check"]),
       evidence: Map.take(item, ~w(source_id anchor_id timing milestone)),
       deadline: if(is_nil(reason) and item["inferred"] == false, do: due),
       check_on: due,
       reason: reason
     }}
  end

  defp milestone_gap(%{"timing" => "trial_end", "milestone" => target}, milestones) do
    trials = for {"trial:" <> _, trial} <- milestones, do: trial

    cond do
      trials == [] -> nil
      Enum.any?(trials, &(to_string(&1.deadline) == target)) -> "trial_already_tracked"
      true -> "conflicting_expiry"
    end
  end

  defp milestone_gap(%{"timing" => "renewal", "milestone" => target, "due" => due}, milestones) do
    if Enum.any?(milestones, fn {_, row} ->
         row.evidence["term_end"] == target and Date.to_iso8601(row.check_on) <= due
       end),
       do: "renewal_already_tracked"
  end

  defp milestone_gap(_, _), do: nil

  defp billing_gap(%{stripe_customer_id: nil} = account, _) do
    if Enum.any?(account.invoices, &(&1.source == "stripe")), do: "billing_unverified"
  end

  defp billing_gap(account, now) do
    latest =
      Repo.one(
        from a in Activity,
          where: a.action == "account_invoice.stripe_reconciled" and a.target_id == ^account.id,
          order_by: [desc: a.occurred_at, desc: a.id],
          limit: 1,
          select: {a.occurred_at, a.metadata}
      )

    snapshot =
      Invoices.stripe_snapshot(account.stripe_customer_id, Enum.filter(account.invoices, &(&1.source == "stripe")))

    case latest do
      {at, %{"incomplete" => false, "snapshot" => ^snapshot}} ->
        if DateTime.diff(now, at, :hour) >= 26, do: "billing_stale"

      {_, %{"incomplete" => true}} ->
        "billing_incomplete"

      _ ->
        "billing_unverified"
    end
  end
end
