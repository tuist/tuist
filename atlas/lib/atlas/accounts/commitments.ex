defmodule Atlas.Accounts.Commitments do
  @moduledoc "Evidence-backed seller actions, independent of a purchase's stage or outcome."

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Term
  alias Atlas.Repo
  alias Atlas.Tasks.Task

  def apply_changes(open, changes, sources, accounts) when is_list(changes) do
    current = Map.new(open, &{&1["id"], &1})
    members = Map.new(accounts, &{&1.id, &1})

    changes
    |> Enum.reduce_while({current, MapSet.new()}, fn change, {items, seen} ->
      with {:ok, id, item} <- validate(change, current, sources, members),
           false <- MapSet.member?(seen, id) do
        items = if item, do: Map.put(items, id, item), else: Map.delete(items, id)
        {:cont, {items, MapSet.put(seen, id)}}
      else
        _ -> {:halt, :invalid}
      end
    end)
    |> case do
      :invalid -> {:error, :unsupported_sales_evidence}
      {items, _} -> {:ok, Enum.sort_by(Map.values(items), & &1["id"])}
    end
  end

  def apply_changes(_, _, _, _), do: {:error, :invalid_sales_result}

  defguardp valid_fields(anchor, n, quote, resolved, action, due)
            when is_binary(anchor) and is_integer(n) and n > 0 and is_binary(quote) and is_boolean(resolved) and
                   is_binary(action) and is_binary(due)

  defp validate(
         %{
           "anchor_id" => anchor,
           "number" => n,
           "event_id" => source,
           "quote" => quote,
           "resolved" => resolved,
           "action" => action,
           "due" => due
         } = change,
         current,
         sources,
         members
       )
       when valid_fields(anchor, n, quote, resolved, action, due) do
    id = "#{anchor}/#{n}"
    prior = current[id]

    with %{date: date, title: title, body: body, account_id: account_id} <- sources[source],
         true <- String.trim(quote) != "",
         text = title <> "\n" <> (body || ""),
         true <- String.contains?(text, quote),
         true <- not is_nil(prior) or {anchor, resolved} == {source, false},
         true <- due == "" or match?({:ok, _}, Date.from_iso8601(due)),
         true <- resolved or String.length(String.trim(action)) in 1..255 do
      sentences = String.split(text, ~r/\n|(?<=[.!?])\s+/, trim: true)
      statements = Enum.filter(sentences, &(String.contains?(&1, quote) or String.contains?(quote, &1)))

      item =
        cond do
          match?(%{"account_id" => other} when other != account_id, prior) ->
            prior

          resolved ->
            resolve(prior, quote, statements)

          true ->
            {schedule, inferred, timing, milestone} = schedule(change, quote, date, statements, members[account_id])
            check = verified_check(change, timing, statements, sentences, sources[source].kind)

            %{
              "id" => id,
              "anchor_id" => anchor,
              "number" => n,
              "source_id" => source,
              "account_id" => account_id,
              "source_at" => DateTime.to_iso8601(date),
              "verified_check" => check,
              "action" => seller_action(String.trim(action), inferred, statements),
              "timing" => timing,
              "milestone" => milestone,
              "due" => schedule,
              "inferred" => inferred
            }
        end

      {:ok, id, item}
    end
  end

  defp validate(_, _, _, _), do: :invalid

  # Verify the internal check, not the model's free-form instructions. Require an
  # unambiguous citation and keep the full sentence, including any negation.
  defp verified_check(change, timing, [sentence], sentences, kind) do
    with false <- manual_reference?(sentence),
         false <-
           Regex.match?(
             ~r/\b(not|never|unless|if|might|could|cancelled|canceled|instead|reminder|except|pending|after|once approved)\b|n['’]t\b|\?/i,
             sentence
           ),
         true <- if(timing == "unknown", do: change["due"] == "", else: change["due"] != ""),
         true <- kind in ~w(note message_sent) or timing in ~w(trial_end renewal month quarter),
         false <- ambiguous_date?(sentence) do
      check_for(timing, String.trim(change["action"]), String.trim(sentence), sentences)
    else
      _ -> nil
    end
  end

  defp verified_check(_, _, _, _, _), do: nil

  defp ambiguous_date?(sentence) do
    dates =
      ~r/\b(?:\d{4}-\d\d-\d\d|tomorrow|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b/i

    length(Regex.scan(dates, sentence)) > 1
  end

  defp check_for("trial_end", action, sentence, _) do
    if sentence =~ ~r/\b(trial|poc|licen[cs]e)\b.*\b(expir\w*|ends?|until|through|extended)\b/i and
         action =~ ~r/\b(trial|poc|conversion|convert|paid plan)\b/i,
       do: "Check trial conversion"
  end

  defp check_for("renewal", action, sentence, _) do
    if sentence =~ ~r/\b(renewal date|term ends?|renews)\b/i and action =~ ~r/\brenew\w*\b/i,
      do: "Check renewal preparation"
  end

  defp check_for(timing, action, sentence, _) when timing in ~w(month quarter) do
    cond do
      sentence =~ ~r/\bprocurement\b.*\b(restart|resume|start)\b/i and action =~ ~r/\bprocurement\b/i ->
        "Check procurement restart"

      sentence =~ ~r/\b(kick[ -]?off|start in|start date)\b/i and action =~ ~r/\b(kick[ -]?off|start date)\b/i ->
        "Check the planned start date"

      true ->
        nil
    end
  end

  defp check_for(timing, action, sentence, sentences) when timing in ~w(agreed unknown) do
    directive = String.replace(sentence, ~r/^(?:we will|we'll|I will|I'll|Tuist will)\s+/i, "")
    literal = String.downcase(String.trim_trailing(action, "."))

    cond do
      action =~ ~r/\binvoice\b/i ->
        invoice_check(action, directive, sentences, sentence)

      literal =~ ~r/^(send|share|provide|follow up|check|confirm|prepare|review|investigate)\s+\S/ and
          String.downcase(directive) =~ ~r/^#{Regex.escape(literal)}(?:[.!]?$| (?:on|by|around|tomorrow)\b)/ ->
        "Check: " <> action

      true ->
        nil
    end
  end

  defp check_for(_, _, _, _), do: nil

  defp invoice_check(action, directive, sentences, sentence) do
    # A bare send instruction may refer to the immediately preceding invoice,
    # but its payment terms must never supply the send date.
    subject =
      if directive =~ ~r/^(?:finalize and )?send (?:around|on|by|tomorrow)\b/i do
        sentences |> Enum.take_while(&(String.trim(&1) != sentence)) |> List.last("")
      else
        directive
      end

    with true <- directive =~ ~r/^(?:finalize and )?(send|issue|submit)\b/i,
         true <- action =~ ~r/^(?:finalize and )?(send|issue|submit)\b/i,
         false <- directive =~ ~r/\b(draft|internal|review|approval|preview|copy|example)\b/i,
         false <- manual_reference?(subject),
         false <- subject =~ ~r/\b(void(?:ed)?|cancelled|canceled|paid|already sent|do not send|reminder)\b/i,
         [number] <- installments(subject),
         [^number] <- installments(action) do
      "Check readiness to send invoice #{number}"
    else
      _ -> nil
    end
  end

  defp installments(text) do
    ~r/\b(?:invoice\s*#?([1-9]\d{0,2})|(first|second|third|fourth)\s+(?:(?:semi-annual|monthly|annual|quarterly)\s+)?(?:invoice|installment))\b/i
    |> Regex.scan(String.downcase(text), capture: :all_but_first)
    |> Enum.map(fn
      ["", ordinal] -> Enum.find_index(~w(first second third fourth), &(&1 == ordinal)) + 1
      [number] -> String.to_integer(number)
    end)
  end

  defp seller_action(action, inferred, statements) do
    if inferred and action =~ ~r/^(send|issue|submit|finalize)\b.*\binvoic/i and
         not Enum.any?(statements, &Regex.match?(~r/\b(send|issue|submit|finalize)\b.*\binvoic/i, &1)) do
      "Check invoice timing and billing instructions before sending"
    else
      action
    end
  end

  defp resolve(prior, quote, statements) do
    outcome =
      ~r/\b(sent|delivered|issued|signed|submitted|completed|done|resolved|confirmed|cancelled|canceled|paid|fixed|shared|provided|followed up|no longer needed|replied|responded|answered|received|approved|declined|superseded|replaced)\b/i

    uncertain = ~r/\b(not|never|if|once|when|will|would|could|should|pending)\b|n['’]t\b|\?/i

    action = subjects(prior["action"])
    evidence = subjects(quote)
    qualifiers = MapSet.filter(action, &Regex.match?(~r/^(first|second|third|fourth|final|\d+(st|nd|rd|th))$/, &1))

    if statements == [] or not Regex.match?(outcome, quote) or Enum.any?(statements, &Regex.match?(uncertain, &1)) or
         not MapSet.subset?(qualifiers, evidence) or MapSet.disjoint?(MapSet.difference(action, qualifiers), evidence),
       do: prior
  end

  defp subjects(text) do
    ~r/\b[\p{L}\d]+\b/u
    |> Regex.scan(String.downcase(text))
    |> List.flatten()
    |> Enum.reject(
      &(&1 in ~w(a an the and for with to on in of by from our their we they it is was has been check confirm follow up send sent get share shared provide provided review update updated))
    )
    |> MapSet.new()
  end

  def account_milestone(_, %{status: "churned"}), do: nil
  def account_milestone(_, %{deal_stage: "closed_lost"}), do: nil
  def account_milestone("renewal", account), do: account.next_renewal_date

  def account_milestone("trial_end", account)
      when account.deal_stage in ~w(poc negotiation legal_review security_review), do: account.poc_end_date

  def account_milestone(_, _), do: nil

  defp target_date("", timing, _, source, account) do
    with %Date{} = target <- account_milestone(timing, account),
         false <- Date.before?(target, source),
         do: {:ok, target}
  end

  defp target_date(due, timing, quote, source, _) do
    with {:ok, target} <- Date.from_iso8601(due), true <- supported?(timing, target, quote, source), do: {:ok, target}
  end

  defp schedule(%{"due" => due} = change, quote, date, statements, account) do
    source = DateTime.to_date(date)
    timing = change["timing"]

    with false <- Enum.any?(statements, &manual_reference?/1),
         false <- timing == "agreed" and billing_boundary?(change["action"], statements),
         {:ok, target} <- target_date(due, timing, quote, source, account) do
      {scheduled, inferred} = plan(timing, target, source, quote, statements)
      {scheduled, inferred, timing, Date.to_iso8601(target)}
    else
      _ ->
        {if(due != "" and due < check_in(date), do: Date.to_iso8601(source), else: check_in(date)), true, "unknown",
         nil}
    end
  end

  defp billing_boundary?(action, statements) do
    Enum.any?(statements, fn sentence ->
      sentence =~ ~r/\b(payment due|payment deadline|due date pre-set|payable by)\b/i or
        (action =~ ~r/\binvoic/i and sentence =~ ~r/\b(period|term|Q[1-4]|start date|through)\b/i and
           not Regex.match?(~r/\b(send|issue|submit|finalize)\b/i, sentence))
    end)
  end

  defp plan("agreed", target, _, quote, statements) do
    approximate =
      Enum.any?([quote | statements], &Regex.match?(~r/\b(around|approximately|tentatively|roughly)\b/i, &1))

    {Date.to_iso8601(target), approximate}
  end

  defp plan("month", target, source, _, _), do: check_date(target, source, 1)
  defp plan("trial_end", target, source, _, _), do: check_date(Date.add(target, -21), source, -1)

  defp plan(kind, target, source, _, statements) do
    notice = if kind == "renewal", do: notice_days(statements), else: 0
    renewal_check(target, source, notice)
  end

  defp notice_days(statements) do
    for sentence <- statements,
        sentence =~ ~r/\bnotice\b/i,
        [_, count, unit] <- Regex.scan(~r/\b(\d{1,3})[ -](day|week)s?\b/i, sentence),
        reduce: 0 do
      longest -> max(longest, String.to_integer(count) * if(String.downcase(unit) == "week", do: 7, else: 1))
    end
  end

  defp renewal_check(target, source, notice) do
    default = Date.shift(Date.beginning_of_month(target), month: -1)
    deadline = Date.add(target, -notice - 7)

    min(check_date(default, source, 1), check_date(deadline, source, -1))
  end

  defp manual_reference?(sentence) do
    sentence =~
      ~r/\b(tasks?|(?:existing|active|scheduled|set|created|updated|approved)\b[^.!?]*\breminders?|reminders? (?:set|created|updated|due))\b/i
  end

  defp supported?("quarter", %{day: 1, month: month, year: year}, quote, _) when month in [1, 4, 7, 10] do
    quarter = div(month - 1, 3) + 1
    quote =~ ~r/\bQ#{quarter}\s+#{year}\b/i
  end

  defp supported?("month", %{day: 1} = target, quote, source) do
    month = Calendar.strftime(target, "%B")
    next_year = source.year + if(target.month < source.month, do: 1, else: 0)

    quote =~ ~r/\b#{month}\s+#{target.year}\b/i or
      (next_year == target.year and quote =~ ~r/\b#{month}\b/i and not Regex.match?(~r/\b20\d\d\b/, quote))
  end

  defp supported?(kind, target, quote, source) when kind in ~w(agreed trial_end renewal) do
    month = Calendar.strftime(target, "%B")
    name = "(#{month}|#{String.slice(month, 0, 3)})"
    next_year = source.year + if({target.month, target.day} < {source.month, source.day}, do: 1, else: 0)
    year = if next_year == target.year and not Regex.match?(~r/\b20\d\d\b/, quote), do: "", else: ",?\\s+#{target.year}"

    quote =~ ~r/\b#{Date.to_iso8601(target)}\b/ or
      quote =~ ~r/\b(?:#{name}\s+0?#{target.day}|0?#{target.day}\s+#{name})#{year}\b/i or
      (Date.diff(target, source) == 1 and quote =~ ~r/\btomorrow\b/i)
  end

  defp supported?(_, _, _, _), do: false

  defp check_date(target, source, direction) do
    weekday = Date.day_of_week(target)
    offset = if direction == 1, do: 8 - weekday, else: 5 - weekday
    target = if weekday > 5, do: Date.add(target, offset), else: target
    {Date.to_iso8601(if(source && Date.before?(target, source), do: source, else: target)), true}
  end

  defp check_in(date), do: date |> DateTime.to_date() |> Date.add(7) |> Date.to_iso8601()

  # Account fields can be set without an event. Refresh them even on a cached review.
  defp account_checks(members, inferred, events) do
    accounts =
      Repo.all(
        from a in Account,
          left_join: t in Term,
          on: t.account_id == a.id and t.end_date == a.next_renewal_date,
          where: a.id in ^members and (is_nil(a.status) or a.status != "churned"),
          group_by: a.id,
          select:
            {map(a, [:id, :deal_stage, :poc_end_date, :next_renewal_date, :updated_at]), max(t.renewal_notice_weeks)}
      )

    for {account, weeks} <- accounts,
        id = account.id,
        {kind, action} <- [{"trial_end", "Check trial conversion"}, {"renewal", "Check renewal notice"}],
        target = account_milestone(kind, account),
        target != nil,
        {due, _} = account_date(kind, target, id, weeks, events),
        not covered?(inferred, id, kind, target, due) do
      %{
        "id" => "#{id}/#{kind}/#{target}",
        "account_id" => id,
        "source_at" => account.updated_at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601(),
        "action" => action,
        "timing" => kind,
        "milestone" => Date.to_iso8601(target),
        "due" => due,
        "inferred" => true
      }
    end
  end

  def account_date("trial_end", target, _, _, _), do: check_date(Date.add(target, -21), nil, -1)

  def account_date("renewal", target, id, weeks, events) do
    statements =
      for event <- events,
          event.account_id == id,
          sentence <- String.split(event.body || "", ~r/\n|(?<=[.!?])\s+/),
          sentence =~ ~r/\bnotice\b/i,
          not manual_reference?(sentence),
          supported?("renewal", target, sentence, DateTime.to_date(event.date)),
          do: sentence

    renewal_check(target, nil, max((weeks || 0) * 7, notice_days(statements)))
  end

  defp covered?(items, id, kind, target, due) do
    Enum.any?(items, fn item ->
      item["account_id"] == id and item["timing"] == kind and item["milestone"] == Date.to_iso8601(target) and
        item["due"] <= due and covers_milestone?(kind, item["action"])
    end)
  end

  defp covers_milestone?("renewal", action), do: action =~ ~r/\bnotice\b|^(check|review|prepare) (the )?renewal$/i
  defp covers_milestone?("trial_end", action), do: action =~ ~r/\b(conversion|convert|paid plan|paid transition)\b/i

  # Read tasks on every sweep, including cached reviews. Never send task text to the model.
  def reminders(members, inferred, events) do
    tasks =
      Repo.all(
        from t in Task,
          where: t.account_id in ^members,
          order_by: t.id,
          select: map(t, [:id, :account_id, :title, :due_on, :inserted_at, :status, :completed_at])
      )

    manual =
      for task <- tasks, task.status == "open" do
        %{
          "id" => task.id,
          "task_id" => task.id,
          "account_id" => task.account_id,
          "action" => task.title,
          "due" => if(task.due_on, do: Date.to_iso8601(task.due_on), else: check_in(task.inserted_at)),
          "inferred" => is_nil(task.due_on)
        }
      end

    remaining =
      Enum.reject(inferred ++ account_checks(members, inferred, events), fn item ->
        Enum.any?(tasks, fn task ->
          task.account_id == item["account_id"] and String.downcase(task.title) == String.downcase(item["action"]) and
            (task.status == "open" or
               (not is_nil(task.completed_at) and DateTime.to_iso8601(task.completed_at) >= item["source_at"]))
        end)
      end)

    # A later interaction can supersede an undated follow-up. Keep it visible for
    # review, but never treat elapsed time alone as evidence of completion.
    latest = Map.new(events, &{&1.account_id, Date.to_iso8601(DateTime.to_date(&1.date))})

    (manual ++ remaining)
    |> Enum.map(&mark_stale(&1, latest))
    |> Enum.sort_by(&{&1["stale"] == true, &1["due"], &1["id"]})
  end

  def mark_stale(item, latest) do
    if item["timing"] == "unknown" and latest[item["account_id"]] > item["due"] do
      Map.put(item, "stale", true)
    else
      item
    end
  end

  def alerts(reminders, today) do
    for item <- reminders, days = Date.diff(Date.from_iso8601!(item["due"]), today), days <= 1 do
      phase =
        cond do
          days == 1 -> "tomorrow"
          days == 0 -> "today"
          true -> "overdue"
        end

      "commitment:#{phase}:#{item["id"]}:#{item["due"]}"
    end
  end
end
