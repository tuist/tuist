defmodule Atlas.Accounts.Workers.ReviewTrial do
  @moduledoc "Propose purchase-specific internal checks for a POC or open sale. Inference cannot close either."
  use Oban.Worker,
    queue: :sales,
    priority: 3,
    max_attempts: 2,
    unique: [period: :infinity, states: [:available, :executing, :scheduled, :retryable]]

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.ConversationAgent
  alias Atlas.Accounts.ConversationChecks
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.OrderForms
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Accounts.POCs.TimelineEntry
  alias Atlas.Accounts.ShadowObligation
  alias Atlas.Accounts.Term
  alias Atlas.Documents.Document
  alias Atlas.Documents.DocumentPage
  alias Atlas.Repo

  @categories %{
    "terms" => ~w(proposed agreed),
    "buyer" => ~w(buying),
    "order" => ~w(draft sent signed reported_signed self_serve),
    "blocker" => ~w(privacy legal procurement),
    "agreement" => ~w(verify_msa),
    "owed" => ~w(owe_terms owe_access owe_answer)
  }

  @doc "The active POC to review or, without an ID, the account's open sale when no active POC covers it."
  def subject(account, nil) do
    with {:ok, starts_on} <- sale_start(account),
         false <- Repo.exists?(from p in POC, where: p.account_id == ^account.id and p.status == "active") do
      %{id: account.id, account_id: account.id, starts_on: starts_on}
    else
      _ -> nil
    end
  end

  def subject(account, poc_id), do: Repo.get_by(POC, id: poc_id, account_id: account.id, status: "active")

  defp sale_start(%{status: "churned"}), do: nil
  defp sale_start(%{deal_stage: "closed_lost"}), do: nil
  defp sale_start(%{deal_stage: "closed_won"} = account), do: renewal_start(account)
  defp sale_start(%{segment: :customer, deal_stage: nil} = account), do: renewal_start(account)
  defp sale_start(_), do: {:ok, nil}

  # A customer has an open sale while its last recorded term nears its end. Evidence from
  # before that window, including the current order, belongs to the purchase already made.
  defp renewal_start(account) do
    last_term = Repo.one(from t in Term, where: t.account_id == ^account.id, select: max(t.end_date))

    with %Date{} = ends_on <- last_term || account.next_renewal_date,
         starts_on = Date.add(ends_on, -180),
         false <- Date.after?(starts_on, Date.utc_today()) do
      {:ok, starts_on}
    end
  end

  def snapshot(poc) do
    notes =
      Repo.all(
        from e in Event,
          where: e.account_id == ^poc.account_id and e.kind in ["note", "meeting"],
          order_by: [desc: e.occurred_at, desc: e.id],
          limit: 40,
          select: %{
            id: e.id,
            date: type(e.occurred_at, :date),
            kind: e.kind,
            text: fragment("concat_ws(E'\\n', ?, ?)", e.title, e.body)
          }
      )
      |> Enum.map(&%{&1 | text: excerpt(&1.text)})

    timeline =
      Repo.all(
        from t in TimelineEntry,
          where: t.poc_id == ^poc.id,
          select: %{
            id: t.id,
            date: t.occurred_on,
            kind: "timeline",
            text: fragment("concat_ws(E'\\n', ?, ?)", t.title, t.body)
          }
      )

    documents =
      Repo.all(
        from d in Document,
          where: d.account_id == ^poc.account_id and d.status == "ready",
          select: %{
            id: d.id,
            date: coalesce(d.document_date, type(d.inserted_at, :date)),
            kind: "document",
            text: d.title,
            processed: d.processed_at
          }
      )

    messages = ConversationChecks.account_messages(poc.account_id)

    # Reserve space for documents and decisions even on high-volume support channels.
    sources =
      [{documents, 10_000}, {timeline, 8_000}, {notes, 18_000}, {messages, 24_000}]
      |> Enum.flat_map(fn {rows, budget} -> recent(rows, poc.starts_on, budget) end)
      |> Enum.sort_by(&{Date.to_gregorian_days(&1.date), &1.id})

    if poc.id == poc.account_id,
      do: %{sources: sources},
      else: %{trial: Map.take(poc, [:id, :title, :starts_on, :ends_on]), sources: sources}
  end

  # Meeting notes put next steps last, so keep both ends of a long one.
  defp excerpt(text) do
    if String.length(text) > 2400,
      do: String.slice(text, 0, 1400) <> "\n[truncated]\n" <> String.slice(text, -980, 980),
      else: text
  end

  defp recent(rows, start, budget) do
    rows
    |> Enum.filter(&(is_binary(&1.text) and (is_nil(start) or not Date.before?(&1.date, start))))
    |> Enum.sort_by(&{Date.to_gregorian_days(&1.date), &1.id}, :desc)
    |> Enum.reduce_while({[], budget}, fn row, {acc, left} ->
      text = if String.length(row.text) > 2400, do: String.slice(row.text, 0, 2400) <> "[truncated]", else: row.text
      row = %{row | text: text}
      remaining = left - byte_size(JSON.encode!(row)) - 1
      if remaining < 0, do: {:halt, {acc, left}}, else: {:cont, {[row | acc], remaining}}
    end)
    |> elem(0)
  end

  def revision(input) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary({ConversationAgent.trial_prompt(input), input}, [:deterministic]))
    |> Base.encode16()
  end

  @impl true
  def perform(%Oban.Job{args: %{"account_id" => id} = args}) do
    poc_id = args["poc_id"]

    with %Account{} = account <- Repo.one(from a in Account, where: a.id == ^id and is_nil(a.not_an_account_at)),
         %{} = poc <- subject(account, poc_id),
         %{sources: [_ | _]} = input <- snapshot(poc),
         true <- byte_size(JSON.encode!(input)) <= 64_000,
         orders = signed_orders(account, input.sources),
         {:ok, %{"findings" => findings}} when is_list(findings) <-
           review(id, Map.put(input, :commercial_order_ids, Enum.map(orders, & &1.id))),
         {:ok, facts} <- verify(findings, input.sources),
         facts = put_order(facts, orders, poc),
         {:ok, :saved} <- ShadowObligation.record_trial(id, poc_id, revision(input), facts) do
      :ok
    else
      nil -> :ok
      %{sources: []} -> :ok
      false -> {:cancel, :trial_too_large}
      {:error, :changed} -> {:snooze, 5}
      _ -> {:error, :trial_unverified}
    end
  end

  # Identical evidence sometimes yields an empty review. Silence hides work, so look once more.
  defp review(id, input) do
    with {:ok, %{"findings" => []}} <- ConversationAgent.review_trial(id, input),
         do: ConversationAgent.review_trial(id, input)
  end

  defp signed_orders(account, sources) do
    account = Repo.preload(account, :terms)
    for %{kind: "document", id: id} = source <- sources, signed_order(account, id), do: source
  end

  # Atlas proved this order itself. If it is the latest fact since the trial began,
  # a review that overlooked it cannot hide it.
  defp put_order(%{"order" => _} = facts, _, _), do: facts

  defp put_order(facts, [order], %{starts_on: %Date{}}) do
    date = Date.to_iso8601(order.date)
    dates = facts |> Map.delete("owed") |> Map.values() |> List.flatten() |> Enum.map(& &1["date"])

    if Enum.all?(dates, &(&1 <= date)),
      do: Map.put(facts, "order", %{"value" => "signed", "source_id" => order.id, "date" => date}),
      else: facts
  end

  defp put_order(facts, _, _), do: facts

  defp verify(findings, sources) do
    by_id = Map.new(sources, &{&1.id, &1})
    # A badly cited promise must not discard the purchase review.
    {owed, findings} = Enum.split_with(findings, &(&1["value"] in @categories["owed"]))
    cited = cite(findings, by_id)
    grouped = Enum.group_by(cited, &elem(&1, 0), &elem(&1, 1))
    {blockers, single} = Map.pop(grouped, "blocker", [])

    if length(cited) == length(findings) and Enum.all?(single, &match?({_, [_]}, &1)) do
      facts = Map.new(single, fn {category, [fact]} -> {category, fact} end)
      owed = for {_, fact} <- cite(owed, by_id), do: fact
      facts = if owed == [], do: facts, else: Map.put(facts, "owed", latest_of_each(owed))
      {:ok, put_blockers(facts, Enum.sort_by(blockers, &{&1["date"], &1["value"]}, :desc))}
    else
      :invalid
    end
  end

  defp latest_of_each(owed),
    do: owed |> Enum.sort_by(&{&1["date"], &1["source_id"]}, :desc) |> Enum.uniq_by(& &1["value"])

  defp cite(findings, by_id) do
    for %{"value" => value, "source_id" => id, "quote" => quote} <- findings,
        {category, values} <- @categories,
        value in values,
        source = by_id[id],
        is_binary(quote),
        String.trim(quote) != "",
        String.contains?(String.replace_suffix(source.text, "[truncated]", ""), quote),
        value != "signed" or (source[:kind] == "document" and quote == source.text),
        value != "reported_signed" or source[:kind] != "document" do
      {category, %{"value" => value, "source_id" => id, "date" => Date.to_iso8601(source.date)}}
    end
  end

  # Several approvals can be open at once. The latest signal leads, the rest stay visible.
  defp put_blockers(facts, []), do: facts
  defp put_blockers(facts, [latest]), do: Map.put(facts, "blocker", latest)

  defp put_blockers(facts, [latest | earlier]),
    do: Map.merge(facts, %{"blocker" => latest, "earlier_blockers" => earlier})

  @doc "Returns the period of every signed, paid order on file for this account that states one."
  def signed_periods(account) do
    ids =
      Repo.all(
        from d in Document,
          join: p in DocumentPage,
          on: p.document_id == d.id,
          where: d.account_id == ^account.id and d.status == "ready" and ilike(p.content, "%start%date%"),
          distinct: true,
          select: d.id
      )

    for id <- ids, order = signed_order(account, id), period = OrderForms.period(order), do: period
  end

  @doc "Returns the document only when its pages prove a signed, paid order for this account."
  def signed_order(account, id) do
    pages = from p in DocumentPage, order_by: p.page_number

    with %Document{} = doc <- Repo.get_by(Document, id: id, account_id: account.id, status: "ready"),
         doc = Repo.preload(doc, [:document_type, :tags, pages: pages]),
         true <- OrderForms.signed?(doc),
         %Document{} = matched <- OrderForms.for_account(doc, account),
         true <- OrderForms.paid?(matched) do
      doc
    else
      _ -> nil
    end
  end
end
