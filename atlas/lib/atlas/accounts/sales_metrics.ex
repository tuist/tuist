defmodule Atlas.Accounts.SalesMetrics do
  @moduledoc """
  Deal-level sales history and portfolio totals, without account deduplication.

  The window includes both dates, capped at `as_of`. Earlier events establish
  state; later events through `as_of` only inform cohort follow-up. Events on
  the same date retain input order. An event ID identifies a retry within one
  deal. The first won/lost stage ends presales; bookings are independent facts.

  Durations count calendar days [entry, exit), including the snapshot day for
  still-open intervals. Ages and cycles are elapsed days, not inclusive counts.
  Portfolio days are sums of deal-days. Missing measurements are nil or absent
  from grouped totals, not zero. Rates are fractions, not percentages.
  """

  @closed ~w(won lost)

  @doc """
  Returns window metadata, per-deal observations and portfolio metrics.
  Cohorts use the first observed qualification and first presale POC start;
  only entrants with 90 full days of follow-up enter the conversion rate.
  Sales cycle measures qualification to win, for wins in the window.
  Slippage is win date minus the original expected close (negative if early);
  push is the change between first and latest forecasts. Open overdue days
  use the latest expectation and do not predict the eventual close date.

  Stage completions use the full visit ending in the window. Summaries use
  the midpoint median and nearest-rank p90. Pipeline created uses first
  qualification and the value known that day, never a later revision.
  ACV means average booked contract value per qualified win, not annualized.
  Estimated daily velocity is open qualified count × ACV × qualified win
  rate / mean winning cycle. Decisions are in-window, grouped by booking
  currency for wins and last forecast currency for losses. No FX conversion.
  """
  def report(deals, %Date{} = from, %Date{} = until_date, %Date{} = as_of) do
    first = Date.to_gregorian_days(from)
    known = Date.to_gregorian_days(as_of)
    last = min(Date.to_gregorian_days(until_date), known)
    rows = if last >= first, do: Enum.map(deals, &observe(&1, first, last, known)), else: []
    wins = Enum.filter(rows, &(&1.outcome == "won"))
    losses = Enum.count(rows, &(&1.outcome == "lost"))
    open = Enum.filter(rows, &(&1.stage && &1.stage not in @closed))
    bookings = Enum.flat_map(rows, & &1.bookings)
    created = Enum.filter(rows, & &1.qualification_90d)
    history = qualified_history(rows, open)

    %{
      from: Date.to_iso8601(from),
      until_date: Date.to_iso8601(until_date),
      as_of: Date.to_iso8601(as_of),
      through: if(last >= first, do: iso(last)),
      deals: rows,
      stage_days: totals(rows, :stage_days),
      stage_age_days: stats(open, :stage_age_days),
      open_age_days_by_stage: grouped_stats(open, :stage, :stage_age_days),
      completed_days_by_stage: grouped_stats(Enum.flat_map(rows, & &1.transitions), :from, :days),
      qualified_age_days: stats(open, :qualified_age_days),
      transitions: transition_counts(rows),
      workstream_days: totals(rows, :workstream_days),
      overlap_days: sum(rows, :overlap_days),
      blocked_days: sum(rows, :blocked_days),
      blocked_days_by_party: totals(rows, :blocked_days_by_party),
      blocked_overlap_days: sum(rows, :blocked_overlap_days),
      qualification_90d: cohort(rows, :qualification_90d),
      poc_90d: cohort(rows, :poc_90d),
      won: length(wins),
      lost: losses,
      win_rate: ratio(length(wins), length(wins) + losses),
      sales_cycle_days: stats(wins, :sales_cycle_days),
      booked_by_currency: amounts(bookings),
      pipeline_created: length(created),
      pipeline_created_by_currency: amounts(Enum.map(created, & &1.qualification_value)),
      acv_by_currency: history.acv,
      estimated_daily_velocity_by_currency: history.velocity,
      open_forecast_by_currency: amounts(Enum.map(open, & &1.forecast)),
      forecast_slippage_days: stats(wins, :forecast_slippage_days),
      forecast_overdue_days: stats(open, :forecast_overdue_days),
      coverage: %{
        deals: length(rows),
        missing_stage: Enum.count(rows, &is_nil(&1.stage)),
        missing_qualification: Enum.count(rows, &is_nil(&1.qualified_on)),
        missing_pipeline_created_amount: Enum.count(created, &is_nil(&1.qualification_value[:amount])),
        missing_qualified_decision_currency: history.missing,
        missing_workstream_history: Enum.count(rows, &(&1.workstream_days == %{})),
        missing_block_history: Enum.count(rows, &is_nil(&1.blocked_days)),
        missing_open_forecast: Enum.count(open, &is_nil(&1.forecast)),
        missing_open_amount: Enum.count(open, &is_nil(&1.forecast[:amount])),
        missing_open_expected_close: Enum.count(open, &is_nil(&1.forecast[:expected_close])),
        wins_without_booking: Enum.count(wins, &(&1.bookings == [])),
        incomplete_bookings: Enum.count(bookings, &is_nil(&1.amount)),
        unmatched_ends: Enum.sum_by(rows, & &1.unmatched_ends)
      }
    }
  end

  defp ordered_events(events, known) do
    events
    |> Enum.map(&Map.put(&1, :day, day(&1["date"])))
    |> Enum.filter(&(is_integer(&1.day) and &1.day <= known))
    |> Enum.sort_by(& &1.day)
    |> Enum.with_index()
    |> Enum.uniq_by(fn {event, index} -> event["event_id"] || {:index, index} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp observe(deal, first, last, known) do
    events = ordered_events(deal["events"], known)
    {presale, rest} = Enum.split_while(events, &(not (&1["type"] == "stage" and &1["value"] in @closed)))
    close = List.first(rest)
    visible = Enum.take_while(presale, &(&1.day <= last))
    closed = if close && close.day <= last, do: close
    stop = if closed, do: close.day, else: last + 1
    stages = stage_metrics(visible, closed, first, last)
    cohorts = cohort_metrics(visible, first, known, close)
    work = intervals(visible, "start", "finish", & &1["value"], first, stop)
    blocks = intervals(visible, "blocked", "unblocked", &{&1["value"], &1["party"], &1["milestone"]}, first, stop)

    %{
      id: deal["id"],
      account_id: deal["account_id"],
      kind: deal["kind"],
      product: deal["product"],
      qualified_age_days: difference(iso(last), cohorts.qualified_on, is_nil(closed)),
      sales_cycle_days: difference(stages.closed_on, cohorts.qualified_on, stages.outcome == "won"),
      workstream_days: work.days,
      overlap_days: work.overlap,
      blocked_days: blocks.union,
      blocked_days_by_party: party_days(blocks.spans),
      blocked_overlap_days: blocks.overlap,
      unmatched_ends: work.unmatched + blocks.unmatched,
      bookings: bookings(events, first, last)
    }
    |> Map.merge(stages)
    |> Map.merge(cohorts)
    |> Map.merge(forecast_metrics(visible, stages, last))
  end

  defp stage_metrics(visible, closed, first, last) do
    stages = visible |> Enum.filter(&(&1["type"] == "stage")) |> Enum.dedup_by(& &1["value"])
    current = closed || List.last(stages)
    outcome = if closed && closed.day >= first, do: closed["value"]

    %{
      stage: current["value"],
      stage_age_days: if(current && !closed, do: last - current.day),
      stage_days: stage_days(stages, first, if(closed, do: closed.day, else: last + 1)),
      transitions: transitions(stages ++ List.wrap(closed), first),
      outcome: outcome,
      closed_on: closed && closed["date"]
    }
  end

  defp cohort_metrics(visible, first, known, close) do
    qualification = Enum.find(visible, &(&1["type"] == "stage" and &1["value"] == "qualified"))
    qualified = qualification[:day]
    poc = visible |> Enum.take_while(&(&1["type"] != "booking")) |> first_day("start", "poc")

    %{
      qualified_on: iso(qualified),
      qualification_value: qualification_value(qualification, visible),
      poc_started_on: iso(poc),
      qualification_90d: conversion(qualified, first, known, close),
      poc_90d: conversion(poc, first, known, close)
    }
  end

  defp qualification_value(nil, _), do: nil

  defp qualification_value(entry, visible) do
    if entry["amount"] || entry["currency"] do
      money(entry)
    else
      visible |> Enum.filter(&(&1.day <= entry.day and &1["type"] == "forecast")) |> List.last() |> forecast()
    end
  end

  defp forecast_metrics(visible, stages, last) do
    forecasts = Enum.filter(visible, &(&1["type"] == "forecast"))
    forecast = forecast(List.last(forecasts))
    original = forecast(List.first(forecasts))
    expected = day(forecast[:expected_close])

    %{
      forecast: forecast,
      original_forecast: original,
      forecast_push_days: difference(forecast[:expected_close], original[:expected_close], length(forecasts) > 1),
      forecast_slippage_days: difference(stages.closed_on, original[:expected_close], stages.outcome == "won"),
      forecast_overdue_days: if(stages.stage_age_days && expected, do: max(last - expected, 0))
    }
  end

  defp bookings(events, first, last) do
    for e <- events, e.day >= first and e.day <= last, e["type"] == "booking", e["value"] == "signed", do: money(e)
  end

  defp first_day(events, type, value) do
    Enum.find_value(events, fn e -> if e["type"] == type and e["value"] == value, do: e.day end)
  end

  defp stage_days(stages, first, stop) do
    stages
    |> Enum.zip(Enum.drop(stages, 1) ++ [%{day: stop}])
    |> Enum.reduce(%{}, fn {entry, exit}, days -> add_interval(days, entry["value"], entry.day, exit.day, first) end)
  end

  defp transitions(stages, first) do
    for {a, b} <- Enum.zip(stages, Enum.drop(stages, 1)), b.day >= first do
      %{from: a["value"], to: b["value"], date: b["date"], days: b.day - a.day}
    end
  end

  defp transition_counts(rows) do
    rows
    |> Enum.flat_map(& &1.transitions)
    |> Enum.frequencies_by(&{&1.from, &1.to})
    |> Enum.sort()
    |> Enum.map(fn {{from, to}, count} -> %{from: from, to: to, count: count} end)
  end

  # Pair only matching boundaries. Repeated starts are state assertions, not
  # nested intervals. Sweep endpoints rather than expanding every calendar day.
  defp intervals(events, start, finish, key, first, stop) do
    {active, ended, unmatched} =
      Enum.reduce(events, {%{}, [], 0}, fn e, {active, ended, unmatched} = acc ->
        id = key.(e)

        case e["type"] do
          ^start ->
            {Map.put_new(active, id, e.day), ended, unmatched}

          ^finish ->
            case Map.pop(active, id) do
              {nil, _} -> {active, ended, unmatched + 1}
              {day, remaining} -> {remaining, [{id, day, e.day} | ended], unmatched}
            end

          _ ->
            acc
        end
      end)

    all = Enum.map(active, fn {id, day} -> {id, day, stop} end) ++ ended
    spans = for {id, a, b} <- all, b > first or a >= first, do: {id, max(a, first), b}
    days = Enum.reduce(spans, %{}, fn {id, a, b}, acc -> add_interval(acc, id, a, b, first) end)
    {union, overlap} = sweep(spans)
    %{days: days, unmatched: unmatched, spans: spans, union: union, overlap: overlap}
  end

  defp party_days(spans) do
    spans
    |> Enum.group_by(fn {{_, party, _}, _, _} -> party end)
    |> Map.drop([nil, ""])
    |> Map.new(fn {party, group} -> {party, elem(sweep(group), 0)} end)
  end

  defp sweep([]), do: {nil, nil}

  defp sweep(spans) do
    boundaries = for {_, a, b} <- spans, point <- [{a, 1}, {b, -1}], do: point

    {_, _, union, overlap} =
      boundaries
      |> Enum.sort()
      |> Enum.reduce({0, 0, 0, 0}, fn {day, delta}, {prev, count, union, overlap} ->
        {day, count + delta, union + if(count > 0, do: day - prev, else: 0),
         overlap + if(count > 1, do: day - prev, else: 0)}
      end)

    {union, overlap}
  end

  defp add_interval(days, key, a, b, first) when b > first or a >= first do
    duration = b - max(first, a)
    Map.update(days, key, duration, &(&1 + duration))
  end

  defp add_interval(days, _, _, _, _), do: days

  defp conversion(entry, first, known, close) do
    cond do
      is_nil(entry) or entry < first -> nil
      known - entry < 90 -> "immature"
      close && close["value"] == "won" && close.day - entry <= 90 -> "converted"
      true -> "not_converted"
    end
  end

  defp cohort(rows, key) do
    counts = Enum.frequencies_by(rows, & &1[key])
    converted = counts["converted"] || 0
    mature = converted + (counts["not_converted"] || 0)
    immature = counts["immature"] || 0

    %{
      entrants: mature + immature,
      mature: mature,
      immature: immature,
      converted: converted,
      rate: ratio(converted, mature)
    }
  end

  defp forecast(nil), do: nil

  defp forecast(e) do
    Map.merge(money(e), %{category: e["value"], expected_close: iso(day(e["expected_close"]))})
  end

  defp difference(actual, expected, true) when is_binary(actual) and is_binary(expected),
    do: day(actual) - day(expected)

  defp difference(_, _, _), do: nil

  defp money(e) do
    currency = String.upcase(String.trim(e["currency"] || ""))

    amount =
      with true <- currency != "",
           {%Decimal{coef: coef} = value, ""} when is_integer(coef) <- Decimal.parse(e["amount"] || "") do
        Decimal.to_string(value, :normal)
      else
        _ -> nil
      end

    %{date: e["date"], currency: if(currency != "", do: currency), amount: amount}
  end

  defp amounts(entries) do
    entries
    |> Enum.filter(& &1[:amount])
    |> Enum.group_by(& &1.currency, &Decimal.new(&1.amount))
    |> Map.new(fn {currency, values} ->
      {currency, values |> Enum.reduce(&Decimal.add/2) |> Decimal.to_string(:normal)}
    end)
  end

  defp qualified_history(rows, open) do
    active = open |> Enum.filter(& &1.qualified_on) |> Enum.frequencies_by(&pipeline_currency/1)
    decisions = rows |> Enum.filter(&(&1.qualified_on && &1.outcome)) |> Enum.group_by(&decision_currency/1)
    missing = length(Map.get(decisions, nil, []))

    decisions
    |> Map.delete(nil)
    |> Enum.reduce(%{acv: %{}, velocity: %{}, missing: missing}, fn {currency, group}, acc ->
      wins = Enum.filter(group, &(&1.outcome == "won"))
      priced = Enum.filter(wins, &complete_booking?/1)
      total = amounts(Enum.flat_map(priced, & &1.bookings))[currency]
      cycle = sum(wins, :sales_cycle_days)
      acv = if total, do: Decimal.div(total, length(priced))
      velocity = daily_velocity(acv, active[currency], length(wins), length(group), cycle)
      %{acc | acv: put_amount(acc.acv, currency, acv), velocity: put_amount(acc.velocity, currency, velocity)}
    end)
  end

  defp pipeline_currency(row), do: (row.forecast || row.qualification_value)[:currency]

  defp decision_currency(%{outcome: "won", bookings: [_ | _] = bookings}) do
    case Enum.uniq(Enum.map(bookings, & &1.currency)) do
      [currency] -> currency
      _ -> nil
    end
  end

  defp decision_currency(row), do: pipeline_currency(row)

  defp complete_booking?(row), do: row.bookings != [] and Enum.all?(row.bookings, & &1.amount)

  defp daily_velocity(%Decimal{} = acv, active, wins, decisions, cycle) when is_integer(active) and cycle > 0 do
    acv |> Decimal.mult(active * wins * wins) |> Decimal.div(decisions * cycle)
  end

  defp daily_velocity(_, _, _, _, _), do: nil

  defp put_amount(map, _, nil), do: map
  defp put_amount(map, currency, amount), do: Map.put(map, currency, Decimal.to_string(amount, :normal))

  defp totals(rows, key) do
    Enum.reduce(rows, %{}, fn row, acc -> Map.merge(acc, row[key], fn _, a, b -> a + b end) end)
  end

  defp sum(rows, key) do
    case Enum.reject(Enum.map(rows, & &1[key]), &is_nil/1) do
      [] -> nil
      values -> Enum.sum(values)
    end
  end

  defp grouped_stats(rows, group, key) do
    rows |> Enum.group_by(& &1[group]) |> Map.new(fn {name, entries} -> {name, stats(entries, key)} end)
  end

  defp stats(rows, key) do
    values = rows |> Enum.map(& &1[key]) |> Enum.reject(&is_nil/1) |> Enum.sort()
    count = length(values)

    %{
      count: count,
      missing: length(rows) - count,
      mean: ratio(Enum.sum(values), count),
      median: if(count > 0, do: (Enum.at(values, div(count - 1, 2)) + Enum.at(values, div(count, 2))) / 2),
      p90: Enum.at(values, ceil(count * 0.9) - 1)
    }
  end

  defp ratio(_, 0), do: nil
  defp ratio(n, d), do: n / d

  defp day(nil), do: nil

  defp day(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_gregorian_days(date)
      _ -> nil
    end
  end

  defp iso(nil), do: nil
  defp iso(day), do: day |> Date.from_gregorian_days() |> Date.to_iso8601()
end
