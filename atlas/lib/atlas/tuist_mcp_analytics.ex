defmodule Atlas.TuistMCPAnalytics do
  @moduledoc "Aggregate Tuist MCP usage through the read-only Tuist ClickHouse proxy."

  alias Atlas.TuistServer

  # Merge the latency sketches at each level rather than averaging percentiles.
  @calls_sql """
  SELECT multiIf(grouping(day)=0, 'day', grouping(tool)=0, 'tool',
                 grouping(client)=0, 'client', grouping(outcome)=0, 'error', 'total') AS dimension,
         multiIf(grouping(day)=0, toString(day), grouping(tool)=0, tool,
                 grouping(client)=0, client, grouping(outcome)=0, outcome, '') AS label,
         sum(events) AS n, sumIf(events, outcome != 'ok'), sum(inputs), sum(outputs),
         sum(tokens), sum(empties), sumIf(events, outcome = 'unknown_tool'),
         quantilesTDigestMerge(0.5, 0.95, 0.99)(latency), uniqExactIf(tool, tool != 'unknown')
  FROM mcp_daily
  WHERE kind = 'call' AND day BETWEEN toDate({first:String}) AND toDate({last:String})
    AND ({selected:String} = '' OR tool = {selected:String})
  GROUP BY GROUPING SETS ((day), (tool), (client), (outcome), ())
  HAVING n > 0
  ORDER BY n DESC, label
  """

  @discovery_sql """
  SELECT sumIf(events, kind='list'), sum(catalog_sizes), sumIf(tokens, kind='list'),
         groupUniqArrayArrayMerge(offered), groupUniqArrayIf(tool, kind='call')
  FROM mcp_daily WHERE day BETWEEN toDate({first:String}) AND toDate({last:String})
  """

  @previous_sql """
  SELECT sum(events), sumIf(events, outcome != 'ok'), uniqExactIf(tool, tool != 'unknown')
  FROM mcp_daily WHERE kind = 'call' AND day >= toDate({previous:String}) AND day < toDate({first:String})
    AND ({selected:String} = '' OR tool = {selected:String})
  """

  # A session ends at the UTC rotation or after 30 minutes of inactivity.
  @behavior_sql """
  WITH ordered AS (
    SELECT timestamp, toString(tool) AS current_tool, outcome, input_tag, output_bytes,
           lagInFrame(timestamp) OVER w AS prev_time,
           leadInFrame(timestamp) OVER w AS next_time,
           leadInFrame(toString(tool)) OVER w AS next_tool,
           leadInFrame(toString(outcome)) OVER w AS next_outcome,
           leadInFrame(input_tag) OVER w AS next_tag,
           leadInFrame(output_bytes) OVER w AS next_bytes
    FROM mcp_events
    WHERE kind='call' AND session != '' AND toDate(timestamp) BETWEEN toDate({first:String}) AND toDate({last:String})
      AND timestamp <= now64(6)
    WINDOW w AS (PARTITION BY session ORDER BY timestamp ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
  ), pairs AS (
    SELECT *, next_time > timestamp AND next_time <= timestamp + INTERVAL 30 MINUTE AS linked,
           linked AND current_tool = next_tool AND current_tool != 'unknown' AS repeated,
           repeated AND outcome != 'ok' AS retry
    FROM ordered
  )
  SELECT grouping(current_tool) AS total, current_tool, next_tool,
         countIf(timestamp > prev_time + INTERVAL 30 MINUTE), if(grouping(current_tool)=1, count(), countIf(linked)) AS n,
         countIf(outcome != 'ok'), countIf(repeated), countIf(repeated AND input_tag != next_tag),
         countIf(retry), countIf(retry AND next_outcome='ok'),
         countIf(outcome != 'ok' AND NOT linked AND timestamp < now() - INTERVAL 30 MINUTE),
         countIf(repeated AND startsWith(current_tool,'search_')),
         countIf(repeated AND outcome='ok' AND next_outcome='ok' AND input_tag != next_tag
                 AND output_bytes >= 16384 AND next_bytes < output_bytes)
  FROM pairs
  GROUP BY GROUPING SETS ((current_tool, next_tool), ())
  HAVING total=1 OR (n > 0 AND current_tool != 'unknown' AND next_tool != 'unknown')
  ORDER BY total DESC, n DESC, current_tool, next_tool LIMIT 11
  """

  def valid_tool?(nil), do: true
  def valid_tool?(name) when is_binary(name), do: Regex.match?(~r/\A[a-z][a-z0-9_]{0,127}\z/, name)
  def valid_tool?(_), do: false

  def report(days, tool, last) when days in 1..365 do
    first = Date.add(last, 1 - days)
    params = %{"first" => Date.to_iso8601(first), "last" => Date.to_iso8601(last)}
    selected = Map.put(params, "selected", tool || "")

    with {:ok, rows} <- query(@calls_sql, selected),
         {:ok, catalog} <- query(@discovery_sql, params),
         {:ok, previous} <- previous(Date.add(first, -days), selected) do
      {daily, metrics, totals} = summarize(rows)
      behavior = if is_nil(tool), do: behavior(first, last)

      points =
        for date <- Date.range(first, last),
            do: Map.put(Map.get(daily, date, counts(0, 0, 0)), :date, Date.to_iso8601(date))

      {:ok,
       Map.merge(totals, %{
         days: days,
         previous: previous,
         daily: points,
         tools: Enum.map(metrics.tools, &Map.take(&1, [:tool, :calls, :errors])),
         metrics: metrics |> Map.merge(discovery(catalog)) |> Map.put(:behavior, behavior)
       })}
    end
  end

  defp previous(start, selected) do
    if Date.diff(Date.utc_today(), start) >= 365 do
      {:ok, nil}
    else
      params = selected |> Map.delete("last") |> Map.put("previous", Date.to_iso8601(start))

      with {:ok, [[calls, errors, active]]} <- query(@previous_sql, params) do
        {:ok, if(calls > 0, do: counts(calls, errors, active))}
      end
    end
  end

  defp counts(calls, errors, active),
    do: %{calls: calls, errors: errors, active_tools: active, error_rate_pct: average(100 * errors, calls)}

  defp query(sql, params) do
    case TuistServer.clickhouse_query(sql, params: params) do
      {:ok, %{"rows" => rows, "columns" => columns, "truncated" => false}} ->
        {:ok, Enum.map(rows, fn row -> Enum.map(columns, &Map.fetch!(row, &1)) end)}

      _ ->
        {:error, :unavailable}
    end
  end

  defp summarize(rows) do
    daily =
      for ["day", date, calls, errors, _, _, _, _, _, _, active] <- rows,
          into: %{},
          do: {Date.from_iso8601!(date), counts(calls, errors, active)}

    tools =
      for ["tool", name, calls, errors, _, _, tokens, empty, _, [_, p95, _], _] <- rows do
        %{tool: name, calls: calls, errors: errors, estimated_tokens: tokens, empty_results: empty, p95_ms: ms(p95)}
      end

    totals = Enum.find(rows, ["total", "", 0, 0, 0, 0, 0, 0, 0, [nil, nil, nil], 0], &(hd(&1) == "total"))
    [_, _, calls, errors, inputs, outputs, tokens, empty, unknown, [p50, p95, p99], active] = totals

    {daily,
     %{
       tools: tools,
       p50_ms: ms(p50),
       p95_ms: ms(p95),
       p99_ms: ms(p99),
       input_bytes: inputs,
       output_bytes: outputs,
       estimated_tokens: tokens,
       tokens_per_call: average(tokens, calls),
       empty_rate_pct: average(100 * empty, calls - errors),
       empty_results: empty,
       unknown_calls: unknown,
       error_categories: for(["error", name, count | _] <- rows, name != "ok", do: %{name: name, count: count}),
       clients: for(["client", name, count | _] <- rows, do: %{name: name, count: count})
     }, counts(calls, errors, active)}
  end

  defp ms(nil), do: nil
  defp ms(us), do: Float.round(us / 1000, 3)

  defp discovery([[requests, sizes, tokens, offered, used]]) do
    %{
      discoveries: requests,
      avg_catalog_tools: average(sizes, requests),
      avg_catalog_tokens: average(tokens, requests),
      unused_tools: Enum.sort(offered -- used)
    }
  end

  defp average(_, 0), do: nil
  defp average(total, count), do: Float.round(total / count, 1)

  defp behavior(first, last) do
    start = Enum.max([first, Date.add(Date.utc_today(), -29)], Date)
    if Date.compare(start, last) != :gt, do: linked_calls(start, last)
  end

  defp linked_calls(first, last) do
    case query(@behavior_sql, %{"first" => Date.to_iso8601(first), "last" => Date.to_iso8601(last)}) do
      {:ok,
       [[1, _, _, sessions, calls, errors, repeats, changed, retries, recovered, abandoned, searches, narrower] | pairs]} ->
        %{
          sessions: sessions,
          calls: calls,
          repeats: repeats,
          changed_inputs: changed,
          calls_per_session: average(calls, sessions),
          retry_rate_pct: average(100 * retries, errors),
          recovery_rate_pct: average(100 * recovered, retries),
          retries: retries,
          recovered: recovered,
          abandoned: abandoned,
          repeat_searches: searches,
          narrower_responses: narrower,
          sequences: for([0, a, b, _, count | _] <- pairs, do: %{first: a, second: b, count: count})
        }

      _ ->
        nil
    end
  end
end
