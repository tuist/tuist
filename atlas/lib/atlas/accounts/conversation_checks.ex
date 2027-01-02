defmodule Atlas.Accounts.ConversationChecks do
  @moduledoc "Buying-group conversation snapshots and account-scoped evidence checks for the shadow ledger."
  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Agents.ConversationAgent
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.EventRouting
  alias Atlas.Accounts.Workers.DetectConversation
  alias Atlas.Repo
  alias Atlas.Slack.Message

  def gaps(revisions, gaps) do
    others = List.delete(gaps, "conversation_unverified")
    if nil in Map.values(revisions), do: ["conversation_unverified" | others], else: others
  end

  def schedule(previous, today) do
    ids = Map.keys(previous)
    {threads, missing} = snapshot(ids)
    known = previous |> Map.values() |> Enum.flat_map(&Map.keys/1) |> MapSet.new()

    {active, history} =
      Enum.split_with(threads, fn {key, messages} ->
        MapSet.member?(known, key) or Date.diff(today, List.last(messages).date) <= 30
      end)

    # Admit one unseen historical thread per group per sweep, newest first.
    {batch, deferred} =
      history
      |> Enum.sort_by(fn {key, messages} -> {Date.to_gregorian_days(List.last(messages).date), key} end, :desc)
      |> Enum.split(1)

    backlog = MapSet.new(for {_, messages} <- deferred, m <- messages, do: m.account_id)
    scheduled = Enum.flat_map(active ++ batch, &enqueue(&1, previous)) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for id <- ids, into: %{} do
      revisions = Map.new(Map.get(scheduled, id, []))
      gaps = if MapSet.member?(backlog, id), do: ["conversation_backlog"], else: []
      gaps = if MapSet.member?(missing, id), do: ["conversation_missing_original" | gaps], else: gaps
      {id, {revisions, gaps(revisions, gaps)}}
    end
  end

  defp enqueue({key, messages}, previous) do
    ids = Enum.uniq(Enum.map(messages, & &1.account_id))
    hash = revision(messages)
    pending = Enum.any?(ids, &(previous[&1][key] != hash))
    if pending, do: Oban.insert!(DetectConversation.new(%{account_id: hd(ids), thread: key}))
    for id <- ids, do: {id, {key, if(!pending, do: hash)}}
  end

  def revision(messages) do
    input = {2, ConversationAgent.system_prompt(), ConversationAgent.review_prompt(), messages}
    :sha256 |> :crypto.hash(:erlang.term_to_binary(input, [:deterministic])) |> Base.encode16()
  end

  # Re-read live membership before inference and again under the same ordered locks as the sweep.
  def group_ids(id) do
    base =
      from a in Account, where: a.id == ^id and is_nil(a.not_an_account_at), select: map(a, [:id, :parent_account_id])

    linked =
      from a in Account,
        join: g in "members",
        on: a.parent_account_id == g.id or a.id == g.parent_account_id,
        where: is_nil(a.not_an_account_at),
        select: map(a, [:id, :parent_account_id])

    members = union(base, ^linked)
    query = from g in "members", order_by: g.id, select: type(g.id, :binary_id)
    query |> recursive_ctes(true) |> with_cte("members", as: ^members) |> Repo.all()
  end

  def thread(ids, key) do
    {threads, _} = snapshot(ids)
    threads[key]
  end

  def account_messages(id) do
    {threads, _} = snapshot([id])
    threads |> Map.values() |> List.flatten()
  end

  defp snapshot(ids) do
    {emails, missing} = emails(ids)

    threads =
      (emails ++ slack(ids))
      |> Enum.reject(fn {_, message} -> is_nil(message.speaker) or message.text == "" end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {threads, missing}
  end

  def original_text(body) do
    (body || "")
    |> String.split(~r/^\s*(?:>|On .+ wrote:|From:|--+\s*(?:Forwarded|Original) message)/im, parts: 2)
    |> hd()
    |> String.trim()
  end

  defp message(account_id, id, at, speaker, text) do
    %{account_id: account_id, id: id, date: DateTime.to_date(at), speaker: speaker, text: text}
  end

  defp emails(ids) do
    events =
      Repo.all(
        from e in Event,
          where: e.account_id in ^ids and e.source == "email" and e.kind == "email",
          order_by: [e.occurred_at, e.id],
          select: {e.account_id, e.id, e.occurred_at, fragment("? - 'markdown' - 'summary'", e.metadata)}
      )

    counts = Enum.frequencies_by(events, fn {_, _, _, meta} -> meta["message_id"] end)

    {events, missing} =
      Enum.split_with(events, fn {_, _, _, meta} ->
        is_binary(meta["conversation_text"]) and meta["conversation_text"] != ""
      end)

    {messages, _} =
      Enum.map_reduce(events, %{}, fn {id, event, at, meta}, threads ->
        role = email_role(meta)
        buyers = buyers(meta, role)
        key = reply_thread(threads[meta["in_reply_to"]], id, buyers) || "email:#{event}"
        mid = meta["message_id"]

        threads =
          if is_binary(mid) and mid != "" and counts[mid] == 1 and not is_nil(role),
            do: Map.put(threads, mid, {key, id, buyers}),
            else: threads

        {{key, message(id, event, at, role, meta["conversation_text"])}, threads}
      end)

    {messages, MapSet.new(missing, &elem(&1, 0))}
  end

  defp reply_thread({key, id, _}, id, _), do: key
  defp reply_thread({key, _, previous}, _, buyers), do: if(!MapSet.disjoint?(previous, buyers), do: key)
  defp reply_thread(nil, _, _), do: nil

  defp buyers(_, nil), do: MapSet.new()

  defp buyers(meta, role) do
    participants = if role == "seller", do: meta["to"], else: meta["from"]

    for p <- participants,
        email = EventRouting.normalize_email(p["email"]),
        EventRouting.email_domain(email),
        not EventRouting.internal_email?(email),
        into: MapSet.new(),
        do: email
  end

  defp email_role(%{"from" => [%{"email" => sender}], "to" => to}) when is_list(to) do
    internal = EventRouting.internal_email?(sender)
    external_recipient = fn recipient -> EventRouting.internal_email?(recipient["email"]) != internal end

    if EventRouting.email_domain(sender) && Enum.any?(to, external_recipient),
      do: if(internal, do: "seller", else: "customer")
  end

  defp email_role(_), do: nil

  defp slack(ids) do
    messages =
      Repo.all(
        from m in Message,
          join: c in assoc(m, :slack_channel),
          join: u in assoc(m, :slack_user),
          join: root in Message,
          on: root.slack_channel_id == c.id and root.slack_ts == coalesce(m.thread_ts, m.slack_ts),
          join: e in assoc(root, :account_event),
          where: c.account_id in ^ids and e.account_id == c.account_id,
          where: c.slack_app == :company and c.is_ext_shared and not u.is_bot,
          order_by: [m.posted_at, m.slack_ts],
          select: {c.account_id, root.id, m.id, m.posted_at, m.text, u.is_external, u.email}
      )

    for {id, root, source, at, text, external, email} <- messages do
      {"slack:#{root}", message(id, source, at, slack_role(external, email), original_text(text))}
    end
  end

  defp slack_role(true, _), do: "customer"
  defp slack_role(_, email), do: if(EventRouting.internal_email?(email), do: "seller")

  def verify(thread, messages, candidates, %{"items" => items, "reviewed_through" => last, "complete" => complete})
      when is_list(items) and is_boolean(complete) do
    if List.last(messages).id == last and Enum.all?(items, &is_map/1) do
      verify_items(thread, messages, candidates, items, complete)
    else
      :invalid
    end
  end

  def verify(_, _, _, _), do: :invalid

  defp verify_items(thread, messages, candidates, items, complete) do
    sources = messages |> Enum.with_index() |> Map.new(fn {m, index} -> {m.id, Map.put(m, :index, index)} end)
    indexed = candidates |> Enum.with_index(1) |> Map.new(fn {item, i} -> {i, item} end)
    counts = Enum.frequencies_by(items, & &1["candidate"])
    slots = Enum.frequencies_by(items, &{&1["anchor_id"], &1["number"]})
    identities = Enum.frequencies_by(items, &identity/1)

    observations =
      for item <- items,
          slots[{item["anchor_id"], item["number"]}] == 1,
          identities[identity(item)] == 1,
          accounted?(item, indexed, counts),
          {key, attrs} <- [observation(thread, item, sources)] do
        {key, attrs}
      end

    # Two labels may point to the same phrase. Never let enumeration order choose a winner.
    checks = for {key, [attrs]} <- Enum.group_by(observations, &elem(&1, 0), &elem(&1, 1)), into: %{}, do: {key, attrs}

    covered =
      complete and map_size(checks) == length(items) and Enum.all?(Map.keys(indexed), &(counts[&1] == 1)) and
        evidence_covered?(messages, items)

    {:ok, checks, covered}
  end

  # These signals can veto coverage, never manufacture an obligation or authorize an action.
  defp evidence_covered?(messages, items) do
    for message <- messages, clause <- clauses(message.text), explicit_work?(%{message | text: clause}) do
      Enum.any?(items, fn item ->
        message.id in [item["anchor_id"], item["source_id"]] and
          (supported_label?(item["deliverable"], clause) or acceptance?(clause))
      end)
    end
    |> Enum.all?()
  end

  defp clauses(text) do
    String.split(text, ~r/[.!?;\n]|,?\s+(?:but|while|and|whereas)\s+/i)
  end

  defp explicit_work?(%{speaker: "seller", text: text}) do
    text =~
      ~r/\b(?:i|we)(?:['’]ll| will| can commit to)\s+(?:send|share|provide|prepare|issue|deliver|submit|schedule|follow up)\b/i
  end

  defp explicit_work?(%{speaker: "customer", text: text}) do
    text =~
      ~r/\b(?:please|(?:can|could|would) you(?: please)?)\s+(?:send|share|provide|prepare|issue|deliver|submit|schedule|follow up)\b/i
  end

  defp accounted?(%{"candidate" => 0}, _, _), do: true

  defp accounted?(item, indexed, counts) do
    index = item["candidate"]
    original = indexed[index]

    is_map(original) and counts[index] == 1 and original["anchor_id"] == item["anchor_id"] and
      original["number"] == item["number"] and same_deliverable?(original, item)
  end

  defp same_deliverable?(%{"deliverable" => old, "anchor_quote" => quote} = original, %{"deliverable" => label} = item)
       when is_binary(old) and is_binary(label) and is_binary(quote) do
    if supported_label?(old, quote) do
      identity(original) == identity(item)
    else
      words = fn text -> text |> String.downcase() |> String.split(~r/[^\p{L}]+/u, trim: true) |> MapSet.new() end
      Regex.scan(~r/\d+/, old) == Regex.scan(~r/\d+/, label) and not MapSet.disjoint?(words.(old), words.(label))
    end
  end

  defp same_deliverable?(_, _), do: false

  defp identity(%{"anchor_id" => id, "deliverable" => label}) when is_binary(label) do
    {id, label |> String.downcase() |> String.replace(~r/[\s#]+/u, "")}
  end

  defp identity(_), do: nil

  defp observation(thread, %{"number" => number, "deliverable" => label, "uncertain" => uncertain} = item, sources)
       when is_integer(number) and number > 0 and is_binary(label) and is_boolean(uncertain) do
    with %{} = anchor <- citation(sources[item["anchor_id"]], item["anchor_quote"]),
         %{} = source <- citation(sources[item["source_id"]], item["quote"]),
         true <- anchor.index <= source.index,
         true <- supported_label?(label, item["anchor_quote"]),
         {:ok, position} <- deliverable_position(label, anchor.text),
         true <- timing_supported?(item, anchor, source),
         {:ok, date} <- check_date(item, source) do
      {cited, timing, date} = earliest_check(anchor, source, item, date)
      role = if cited.speaker == "seller", do: "promise", else: "request"

      evidence = %{
        "thread" => thread,
        "deliverable" => String.downcase(label),
        "anchor_id" => anchor.id,
        "source_id" => cited.id,
        "timing" => timing,
        "role" => role
      }

      reason =
        if uncertain or ambiguous?(anchor, source, label) or possible_resolution?(sources, source, label),
          do: "conversation_uncertain"

      {"conversation:#{anchor.id}:#{position}",
       %{action: "Check #{label} #{role}", check_on: date, deadline: nil, evidence: evidence, reason: reason}}
    else
      _ -> :invalid
    end
  end

  defp observation(_, _, _), do: :invalid

  # Both messages may arrive before the ledger has ever seen the seller's promise.
  defp earliest_check(%{speaker: "seller"} = anchor, %{speaker: "customer"} = source, item, date) do
    quote = Enum.find(clauses(item["anchor_quote"]), "", &supported_label?(item["deliverable"], &1))

    original =
      cond do
        quote =~ ~r/\b(today|asap|eod|end of day)\b/i -> {"today", anchor.date}
        quote =~ ~r/\btomorrow\b/i -> {"tomorrow", Date.add(anchor.date, 1)}
        true -> explicit_anchor(quote, anchor)
      end

    case original do
      {timing, promised} ->
        if Date.after?(promised, date), do: {source, item["timing"], date}, else: {anchor, timing, promised}

      nil ->
        {source, item["timing"], date}
    end
  end

  defp earliest_check(_, source, item, date), do: {source, item["timing"], date}

  defp explicit_anchor(quote, anchor) do
    with [date] <- Regex.run(~r/\b\d{4}-\d\d-\d\d\b/, quote),
         {:ok, check} <- check_date(%{"timing" => "explicit", "date" => date, "quote" => quote}, anchor) do
      {"explicit", check}
    else
      _ -> nil
    end
  end

  defp supported_label?(label, quote) do
    label =~ ~r/\A[\p{L}\d][\p{L}\d .#&'’-]{0,79}\z/u and
      Regex.match?(label_pattern(label), String.replace(quote, "#", ""))
  end

  defp label_pattern(label) do
    ~r/(?<![\p{L}\d])#{Regex.escape(String.replace(label, "#", ""))}(?![\p{L}\d])/iu
  end

  # A shorter noun phrase still ends at the same word in the immutable anchor.
  defp deliverable_position(label, text) do
    case Regex.scan(label_pattern(label), String.replace(text, "#", ""), return: :index) do
      [[{start, size}]] -> {:ok, start + size}
      _ -> :ambiguous
    end
  end

  defp timing_supported?(%{"timing" => timing} = item, anchor, source) when timing in ["explicit", "tomorrow"] do
    item["quote"]
    |> clauses()
    |> Enum.any?(fn clause ->
      (supported_label?(item["deliverable"], clause) or (anchor.id != source.id and acceptance?(clause))) and
        match?({:ok, _}, check_date(%{item | "quote" => clause}, source))
    end)
  end

  defp timing_supported?(_, _, _), do: true

  defp possible_resolution?(sources, source, label) do
    Enum.any?(sources, fn {_, message} ->
      message.index >= source.index and
        (message.text =~
           ~r/\b(?:scratch that|sent both|both .{1,40} already sent|(?:ignore|disregard|retract) (?:that|(?:my |our |the )?(?:previous|earlier|last) (?:message|email|request|note))|(?:sent|delivered|submitted|shared|completed) (?:it|them|that))\b/i or
           (message.text =~ ~r/\b(?:sent|no longer needed|cancelled|canceled|withdrawn|delivered|completed)\b/i and
              supported_label?(label, message.text)))
    end)
  end

  defp ambiguous?(anchor, source, label) do
    caveat = ~r/\b(?:if|unless|pending|disregard|retract\w*|cancel\w*|not|internal draft|reminder)\b|n['’]t\b/i

    anchor.text =~ caveat or source.text =~ caveat or
      (anchor.id != source.id and not supported_label?(label, source.text) and not acceptance?(source.text))
  end

  defp acceptance?(text) do
    String.trim(text) =~
      ~r/^(?:yes[,! ]+)?(?:i|we)(?: will|['’]ll) (?:do that|take care of it|(?:send|share|provide) (?:it|that|them))\b/i
  end

  defp citation(%{text: text} = source, quote) when is_binary(quote) do
    if String.trim(quote) != "" and String.contains?(text, quote), do: source
  end

  defp citation(_, _), do: nil

  defp check_date(%{"timing" => "explicit", "date" => date, "quote" => quote}, source) when is_binary(date) do
    with {:ok, target} <- Date.from_iso8601(date),
         [[^date]] <- Regex.scan(~r/\b\d{4}-\d\d-\d\d\b/, quote),
         true <- quote =~ ~r/\b(?:by|on|before)\s+\d{4}-\d\d-\d\d\b/i,
         false <- source.text =~ ~r/\b(?:period|payment|settlement|asap|today|eod|end of day)\b/i do
      {:ok, Enum.max([source.date, Date.add(target, -1)], Date)}
    else
      _ -> :invalid
    end
  end

  defp check_date(%{"timing" => "tomorrow", "date" => "", "quote" => quote}, source) do
    if quote =~ ~r/\btomorrow\b/i, do: {:ok, Date.add(source.date, 1)}
  end

  defp check_date(%{"timing" => timing, "date" => ""}, source) when timing in ["today", "unspecified"],
    do: {:ok, source.date}

  defp check_date(_, _), do: :invalid
end
