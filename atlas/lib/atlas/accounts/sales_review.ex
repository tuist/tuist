defmodule Atlas.Accounts.SalesReview do
  @moduledoc "Append-only internal sales projections. Never changes licenses, contracts or public POCs."
  use Ecto.Schema

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.SalesAgent
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.SalesReviewCheckpoint
  alias Atlas.Accounts.Workers.SalesAlert
  alias Atlas.Repo
  alias ReqLLM.Error.API.Timeout

  @batch_size 10
  @correctable ~w(no_result_submitted invalid_sales_result unsupported_sales_evidence inconsistent_purchase)

  schema "sales_reviews" do
    field :account_id, :binary_id
    field :revision, :binary
    field :result, :map
    field :attention, {:array, :string}
    field :recorded_at, :utc_datetime_usec
  end

  def groups do
    accounts =
      Repo.all(
        from a in Account,
          where: is_nil(a.not_an_account_at),
          order_by: a.id,
          select: map(a, [:id, :parent_account_id, :name, :segment, :deal_stage, :poc_end_date, :next_renewal_date])
      )

    parents = Map.new(accounts, &{&1.id, &1.parent_account_id})
    Enum.group_by(accounts, &root(&1.id, parents, []))
  end

  defp root(id, parents, seen) do
    cond do
      id in seen -> Enum.min(Enum.take_while(seen, &(&1 != id)) ++ [id])
      Map.has_key?(parents, parents[id]) -> root(parents[id], parents, [id | seen])
      true -> id
    end
  end

  def latest(cutoff) do
    __MODULE__
    |> where([r], r.recorded_at < ^cutoff)
    |> distinct([r], r.account_id)
    |> order_by([r], desc: r.id)
    |> Repo.all()
    |> Map.new(&{&1.account_id, &1})
  end

  def reconcile(account_id, extract \\ &SalesAgent.extract/1, final_attempt \\ false) do
    case Enum.find(groups(), fn {_, members} -> Enum.any?(members, &(&1.id == account_id)) end) do
      nil ->
        :ok

      {id, members} ->
        previous = current(id)
        input = evidence(id, members)
        revision = digest(input)

        case interpret(input, revision, previous, extract) do
          {:ok, result} ->
            persist(input, revision, previous, result)

          {:error, reason, completed, review} ->
            failure =
              if final_attempt do
                %{
                  "deals" => [],
                  "question" => "",
                  "failed" => true,
                  "failure_reason" => failure_reason(reason),
                  "failed_batch" => completed + 1,
                  "total_batches" => Integer.ceil_div(length(input.events), @batch_size)
                }
              end

            with :ok <- persist(input, revision, previous, failure, {completed, review}), do: {:error, reason}
        end
    end
  end

  defp current(id), do: Repo.one(from r in __MODULE__, where: r.account_id == ^id, order_by: [desc: r.id], limit: 1)

  defp failure_reason({:invalid_output, _}), do: "invalid_sales_result"
  defp failure_reason({:turn_crashed, _}), do: "turn_crashed"
  defp failure_reason({:session_exit, :timeout}), do: "timeout"
  defp failure_reason({:session_exit, _}), do: "session_exit"
  defp failure_reason(%Timeout{}), do: "timeout"
  defp failure_reason(%{status: status}) when status in 400..599, do: "provider_http_#{status}"
  defp failure_reason({:error, reason}), do: failure_reason(reason)
  defp failure_reason(%{cause: cause}) when not is_nil(cause), do: failure_reason(cause)
  defp failure_reason(%{reason: reason}), do: failure_reason(reason)
  defp failure_reason(:etimedout), do: "timeout"
  defp failure_reason(reason) when reason in [:closed, :nxdomain, :econnrefused, :econnreset], do: "transport_error"

  defp failure_reason(reason)
       when reason in [
              :no_result_submitted,
              :timeout,
              :invalid_sales_result,
              :unsupported_sales_evidence,
              :inconsistent_purchase,
              :llm_not_configured
            ], do: Atom.to_string(reason)

  defp failure_reason(_), do: "extraction_failed"

  defp evidence(id, members) do
    ids = Enum.map(members, & &1.id)

    events =
      Repo.all(
        from e in Event,
          where: e.account_id in ^ids,
          order_by: [e.occurred_at, e.id],
          select: %{
            id: e.id,
            account_id: e.account_id,
            date: e.occurred_at,
            kind: e.kind,
            source: e.source,
            title: e.title,
            body: fragment("left(?, 2400)", e.body)
          }
      )

    %{id: id, accounts: members, events: events}
  end

  defp digest(input), do: :crypto.hash(:sha256, :erlang.term_to_binary(input, [:deterministic]))

  defp interpret(input, revision, %{revision: revision, result: result}, _) when not is_map_key(result, "failed") do
    sources = Map.new(input.events, &{&1.id, &1})
    {:ok, update_in(result["deals"], &check_stages(&1, sources))}
  end

  defp interpret(%{events: []}, _, _, _), do: {:ok, %{"deals" => [], "question" => "", "no_evidence" => true}}

  defp interpret(input, revision, previous, extract) do
    input = Map.put(input, :previous, identities(previous, input))

    split_at =
      case previous do
        %{revision: ^revision, result: %{"failed_batch" => number, "failure_reason" => reason}}
        when reason in ~w(timeout extraction_failed) ->
          number

        _ ->
          nil
      end

    {completed, initial} =
      case Repo.get(SalesReviewCheckpoint, input.id) do
        %{revision: ^revision, completed: count, review: review} -> {count, review}
        _ -> {0, %{"deals" => [], "question" => ""}}
      end

    input.events
    |> Enum.drop(completed * @batch_size)
    |> Enum.chunk_every(@batch_size)
    |> Enum.with_index(completed)
    |> Enum.reduce_while({:ok, initial}, fn {events, index}, {:ok, review} ->
      batch = Map.merge(input, %{events: events, current: review["deals"], question: review["question"]})

      result =
        if index + 1 == split_at and length(events) > 1,
          do: split_batch(batch, extract),
          else: extract_batch(batch, extract)

      case result do
        {:ok, _} = result -> {:cont, result}
        {:error, reason} -> {:halt, {:error, reason, index, review}}
      end
    end)
  end

  defp identities(%{result: %{"failed" => true}}, input) do
    last_good =
      Repo.one(
        from r in __MODULE__,
          where: r.account_id == ^input.id and is_nil(r.result["failed"]),
          order_by: [desc: r.id],
          limit: 1
      )

    identities(last_good, input)
  end

  defp identities(nil, _), do: []

  defp identities(previous, input) do
    if previous.result["members"] == Enum.map(input.accounts, & &1.id) do
      Enum.map(previous.result["deals"], &Map.take(&1, ~w(anchor_id decision_number kind product account_id)))
    else
      []
    end
  end

  defp extract_and_validate(batch, extract) do
    with {:ok, raw} <- extract.(batch), do: validate(raw, batch)
  end

  defp extract_batch(batch, extract) do
    case extract_and_validate(batch, extract) do
      {:ok, _} = result ->
        result

      {:error, reason} = error ->
        category = failure_reason(reason)

        cond do
          category in @correctable and not Map.has_key?(batch, :retry_reason) ->
            extract_batch(Map.put(batch, :retry_reason, category), extract)

          length(batch.events) > 1 and (category in @correctable or Condukt.Retry.context_overflow?(reason)) ->
            split_batch(batch, extract)

          true ->
            error
        end
    end
  end

  defp split_batch(batch, extract) do
    {left, right} = Enum.split(batch.events, div(length(batch.events), 2))

    with {:ok, prefix} <- extract_and_validate(%{batch | events: left}, extract) do
      extract_and_validate(%{batch | events: right, current: prefix["deals"], question: prefix["question"]}, extract)
    end
  end

  defp validate(%{"deals" => deals, "question" => question}, input) when is_list(deals) and is_binary(question) do
    sources = Map.new(input.events, &{&1.id, &1})
    ids = Enum.map(input.accounts, & &1.id)

    current = Map.new(input.current, &{&1["id"], &1})

    if Enum.all?(deals, &valid_deal?(&1, ids, sources, current)) and Enum.uniq_by(deals, &deal_id/1) == deals do
      deals = check_stages(deals, sources)
      changes = Map.new(deals, &{deal_id(&1), normalize(&1)})

      merged =
        Map.merge(current, changes, fn _, old, new ->
          events = Enum.sort_by(old["events"] ++ new["events"], & &1["date"])
          old |> Map.merge(new) |> Map.put("events", events)
        end)

      if Enum.all?(merged, fn {_, deal} -> consistent_close?(deal["events"]) end) do
        order = Enum.map(input.current, & &1["id"]) ++ Enum.map(deals, &deal_id/1)

        {:ok,
         %{
           "deals" => Enum.map(Enum.uniq(order), &Map.fetch!(merged, &1)),
           "question" => String.slice(question, 0, 400)
         }}
      else
        {:error, :inconsistent_purchase}
      end
    else
      {:error, :unsupported_sales_evidence}
    end
  end

  defp validate(_, _), do: {:error, :invalid_sales_result}

  # Cached reviews retain source IDs, not quotes. Apply the same check to the cited
  # source on a sweep so earlier false promotions don't require new customer mail.
  defp check_stages(deals, sources) do
    for deal <- deals,
        facts = Enum.filter(deal["events"], &supported_stage?(&1, sources)),
        facts != [] do
      Map.put(deal, "events", facts)
    end
  end

  defp supported_stage?(%{"type" => "stage", "value" => stage} = fact, sources)
       when stage in ~w(selected ready_to_sign) do
    source = Map.fetch!(sources, fact["event_id"] || fact["source_id"])
    text = source.title <> "\n" <> (source.body || "")

    text
    |> String.split(~r/[.!?\n]/, trim: true)
    |> Enum.any?(fn statement ->
      quote = fact["quote"] || statement

      cited =
        String.contains?(statement, String.trim_trailing(quote, ".")) or String.contains?(quote, String.trim(statement))

      cited and not Regex.match?(~r/\b(no|not|never|if|once|when|will|would|could|should|nda)\b|n['’]t\b/i, statement) and
        stage_evidence?(stage, statement)
    end)
  end

  defp supported_stage?(_, _), do: true

  defp stage_evidence?("selected", statement) do
    Regex.match?(
      ~r/\b(selected|chose|chosen|decided to (proceed|move forward)|intent to (buy|purchase)|agreed to (buy|purchase))\b/i,
      statement
    ) or
      Regex.match?(
        ~r/\b(finance|budget|purchase)\b.{0,40}\bapproval (?:has been |was )?(secured|granted)\b/i,
        statement
      )
  end

  defp stage_evidence?("ready_to_sign", statement) do
    not Regex.match?(~r/\b(pending|awaiting)\b/i, statement) and
      Regex.match?(~r/\b(approved|cleared|signed off)\b/i, statement) and
      Regex.match?(
        ~r/\b(sent|routed|forwarded|submitted)\b.{0,80}\b(for signatures?|to signers?|to signatories)\b/i,
        statement
      )
  end

  defp valid_deal?(
         %{"events" => [_ | _] = events, "product" => product, "anchor_id" => anchor, "decision_number" => number} = d,
         ids,
         sources,
         current
       )
       when is_binary(anchor) and is_integer(number) and number > 0 do
    previous = current[deal_id(d)]
    identity = ~w(account_id kind product)

    valid_anchor =
      if previous,
        do: Map.take(previous, identity) == Map.take(d, identity),
        else: Map.has_key?(sources, anchor)

    d["account_id"] in ids and d["kind"] in ~w(new_business renewal expansion) and is_binary(product) and
      valid_anchor and optional_date?(d["due"]) and Enum.all?(events, &valid_fact?(&1, sources))
  end

  defp valid_deal?(_, _, _, _), do: false

  defp consistent_close?(events) do
    stages = for %{"type" => "stage", "value" => value} <- Enum.sort_by(events, & &1["date"]), do: value
    bookings = Enum.count(events, &(&1["type"] == "booking"))

    Enum.all?(Enum.drop(stages, -1), &(&1 not in ~w(won lost))) and
      (bookings == 0 or (bookings == 1 and List.last(stages) == "won"))
  end

  defp valid_fact?(%{"event_id" => id, "date" => date, "quote" => quote} = e, sources)
       when is_binary(quote) and is_binary(date) do
    with %{title: title, body: body} <- sources[id],
         {:ok, day} <- Date.from_iso8601(date),
         true <- valid_dependency?(e) do
      String.trim(quote) != "" and String.contains?(title <> "\n" <> (body || ""), quote) and
        not Date.after?(day, Date.utc_today()) and valid_type?(e["type"], e["value"]) and
        optional_date?(e["expected_close"]) and valid_amount?(e)
    else
      _ -> false
    end
  end

  defp valid_fact?(_, _), do: false

  defp valid_dependency?(%{"type" => type} = e) when type in ~w(blocked unblocked) do
    e["party"] in ~w(buyer seller third_party joint unknown) and is_binary(e["milestone"]) and
      String.trim(e["milestone"]) != ""
  end

  defp valid_dependency?(_), do: true
  defp optional_date?(d), do: d in [nil, ""] or (is_binary(d) and match?({:ok, _}, Date.from_iso8601(d)))

  defp valid_amount?(%{"amount" => a} = e) when a not in [nil, ""] do
    is_binary(a) and a =~ ~r/\A\d{1,15}(\.\d{1,6})?\z/ and is_binary(e["currency"]) and
      e["currency"] =~ ~r/\A[A-Z]{3}\z/
  end

  defp valid_amount?(_), do: true
  defp valid_type?("stage", v), do: v in ~w(discovery qualified evaluating selected ready_to_sign won lost)
  defp valid_type?("forecast", v), do: v in ~w(pipeline best_case commit)
  defp valid_type?("booking", v), do: v == "signed"

  defp valid_type?(t, v),
    do: t in ~w(start finish blocked unblocked) and v in ~w(poc proposal legal security procurement finance)

  defp deal_id(deal), do: "#{deal["anchor_id"]}/#{deal["decision_number"]}"

  defp normalize(deal) do
    events =
      deal["events"]
      |> Enum.sort_by(& &1["date"])
      |> Enum.map(fn e ->
        e
        |> Map.take(~w(date type value party milestone amount currency expected_close))
        |> Map.reject(fn {_, value} -> value in [nil, ""] end)
        |> Map.put("source_id", e["event_id"])
      end)
      |> Enum.uniq()

    deal
    |> Map.take(~w(anchor_id decision_number account_id product kind next_action due))
    |> Map.put("id", deal_id(deal))
    |> Map.put("events", events)
  end

  defp persist(input, revision, previous, result, progress \\ nil) do
    Repo.transact(fn ->
      id = input.id
      Repo.one!(from a in Account, where: a.id == ^id, lock: "FOR UPDATE")
      members = groups()[id]

      if current(id) != previous or members != input.accounts or digest(evidence(id, members)) != revision do
        {:error, :evidence_changed}
      else
        checkpoint(id, revision, progress)

        if result, do: save(input, revision, previous, result), else: {:ok, :retry}
      end
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp checkpoint(id, _, nil), do: Repo.delete_all(from c in SalesReviewCheckpoint, where: c.account_id == ^id)

  defp checkpoint(id, revision, {completed, review}) do
    # Concurrent retries may finish out of order. Never overwrite a longer validated prefix.
    existing = Repo.get(SalesReviewCheckpoint, id)
    if existing && existing.revision != revision, do: Repo.delete!(existing)

    if completed > 0 and (is_nil(existing) or existing.revision != revision or existing.completed < completed) do
      Repo.insert!(
        %SalesReviewCheckpoint{
          account_id: id,
          revision: revision,
          completed: completed,
          review: review,
          saved_at: DateTime.utc_now()
        },
        on_conflict: :replace_all,
        conflict_target: :account_id
      )
    end
  end

  defp save(input, revision, previous, result) do
    attention = alerts(result, Date.utc_today())
    result = Map.put(result, "members", Enum.map(input.accounts, & &1.id))

    if match?(%{revision: ^revision, attention: ^attention, result: ^result}, previous) do
      {:ok, :unchanged}
    else
      saved =
        Repo.insert!(%__MODULE__{
          account_id: input.id,
          revision: revision,
          result: result,
          attention: attention,
          recorded_at: DateTime.utc_now()
        })

      prior = if previous, do: previous.attention, else: []
      if attention -- prior != [], do: SalesAlert.enqueue(input.id, Atlas.UUIDv7.generate())
      {:ok, saved}
    end
  end

  defp alerts(%{"failed" => true}, _today), do: ["reconciliation_failed"]

  defp alerts(result, today) do
    questions = if result["question"] == "", do: [], else: ["conflicting_evidence"]

    questions ++ Enum.flat_map(result["deals"], &open_alerts(&1, Date.to_iso8601(today)))
  end

  defp open_alerts(deal, today) do
    facts = deal["events"]

    if Enum.any?(facts, &(&1["type"] == "stage" and &1["value"] in ~w(won lost))) do
      []
    else
      forecast = Enum.find(Enum.reverse(facts), &(&1["type"] == "forecast"))
      dates = [{"overdue", deal["due"]}, {"missed_close", forecast && forecast["expected_close"]}]
      for {reason, date} <- dates, date not in [nil, ""], date < today, do: "#{reason}:#{deal["id"]}:#{date}"
    end
  end
end
