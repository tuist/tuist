defmodule Atlas.WebJourneys do
  @moduledoc """
  How visitors move through Tuist's public sites, tuist.dev (marketing and
  documentation pages) and struo.run: where visits start, which page follows
  which, where they end, and which pages lead to a sign-up or a "Talk to us"
  click.

  It reads the Tuist server's ClickHouse `marketing_pageviews` and
  `marketing_conversions` through `Atlas.TuistServer`'s read-only proxy and
  stores no copy; see `Atlas.WebTraffic` for how pageviews are counted.

    * A visit is a run of one browser's views within a UTC day, linked by the
      daily `visitor_hash`, that starts at an entrance (no `Referer`, or one
      from another site) or after 30 minutes without a view. Reloads of the
      same page are one step. Views without a hash are left out, so journeys
      start at the first hashed view. A visit cannot cross midnight UTC or a
      device, and tabs open side by side interleave by when the server
      received each view.
    * Whole visitor-days are left out, never single views, when one of their
      views carries an internal campaign, their entrance came from a scraper
      or mirror site (`Atlas.WebTraffic`'s lists), Cloudflare verified the
      client as a bot or agent (`bot`), or they look automated: an entrance in
      one of `Atlas.WebTraffic`'s hourly spikes, more than 50 views, a view a
      second or faster over at least ten, or at least ten views of five or
      fewer per page (reloading). Except for the bot label, these rules are
      heuristics; their counts are reported under `excluded`.
    * Rankings list only groups of at least 5 visits, so no row describes a
      handful of people.
    * Conversions are separate anonymous counts: a browser sign-up by the
      public site page the visit left for the sign-up form, and a click on a
      "Talk to us" booking link by the page it was clicked on. They hold the
      week, not the time, and no visitor hash, so they cannot be joined to
      journeys and are counted for every week the range touches. A click is not
      a booking, and sign-ups that did not come from a public site page (the
      CLI, a direct link) have no page.
  """

  alias Atlas.TuistServer
  alias Atlas.WebTraffic

  require Logger

  @min_visits 5
  @default_limit 25
  @max_limit 100

  @doc """
  Measures the inclusive `{start_date, end_date}` window (UTC days),
  optionally for one `:site` and for visitor-days with one `:campaign`
  (utm_campaign, exact), with `:limit` rows per ranking.

  Returns `{:ok, report}` with `sites` (per site: `visits`, `visitor_days`,
  `single_page_visits`), `excluded` (left-out visitor-days by reason),
  `entry_pages`, `pages` (visits through each page and the `exits` that
  ended on it), `transitions`, `paths` (the first four pages of multi-page
  visits) and `conversions` (nil with a campaign filter, which they cannot
  follow, or while the Tuist server has no conversion table yet).
  """
  def report({%Date{} = start_date, %Date{} = end_date}, opts \\ []) do
    ch_query = Keyword.get(opts, :ch_query, &TuistServer.clickhouse_query/2)
    configured_fun = Keyword.get(opts, :configured?, &TuistServer.configured?/0)
    limit = opts |> Keyword.get(:limit, @default_limit) |> min(@max_limit) |> max(1)
    campaign = Keyword.get(opts, :campaign)

    params = %{
      "start_ts" => "#{Date.to_iso8601(start_date)} 00:00:00",
      "end_ts" => "#{Date.to_iso8601(Date.add(end_date, 1))} 00:00:00",
      "site" => Keyword.get(opts, :site) || "",
      "campaign" => campaign || "",
      "min_visits" => @min_visits,
      "first_week" => Date.to_iso8601(Date.beginning_of_week(start_date, :monday)),
      "last_week" => Date.to_iso8601(Date.beginning_of_week(end_date, :monday))
    }

    run = fn sql, row_limit -> query(ch_query, sql, params, row_limit) end

    if configured_fun.() do
      visits = visits_cte(WebTraffic.bot_category_sql(ch_query))

      with {:ok, summary} <- run.(summary_sql(visits), 10),
           {:ok, excluded} <- run.(excluded_sql(visits), 10),
           {:ok, entry_pages} <- run.(entry_pages_sql(visits), limit),
           {:ok, pages} <- run.(pages_sql(visits), limit),
           {:ok, transitions} <- run.(transitions_sql(visits), limit),
           {:ok, paths} <- run.(paths_sql(visits), limit) do
        {:ok,
         %{
           sites: Enum.map(summary, &site/1),
           excluded: excluded(excluded),
           min_visits: @min_visits,
           entry_pages:
             Enum.map(
               entry_pages,
               &%{
                 site: &1["site"],
                 path: &1["path"],
                 visits: int(&1["visits"]),
                 single_page_visits: int(&1["single_page_visits"])
               }
             ),
           pages:
             Enum.map(pages, &%{site: &1["site"], path: &1["path"], visits: int(&1["visits"]), exits: int(&1["exits"])}),
           transitions:
             Enum.map(
               transitions,
               &%{site: &1["site"], from: &1["from_path"], to: &1["to_path"], visits: int(&1["visits"])}
             ),
           paths: Enum.map(paths, &%{site: &1["site"], pages: &1["pages"], visits: int(&1["visits"])}),
           conversions: if(is_nil(campaign), do: conversions(run, start_date, end_date))
         }}
      end
    else
      {:error, :not_configured}
    end
  end

  # One row per visit: its site, day, visitor and the pages it went through,
  # in order, with reloads of a page folded into one step.
  defp visits_cte(bot_category) do
    internal = Enum.map_join(WebTraffic.internal_campaigns(), " OR ", &"startsWith(campaign, #{literal(&1)})")
    scrapers = Enum.map_join(WebTraffic.scraper_hosts(), ", ", &literal/1)

    """
    WITH #{WebTraffic.spikes_cte("start_ts")},
    rows AS (
      SELECT site, path, entrance, referrer_host, source, campaign, inserted_at, visitor_hash,
             toDate(inserted_at) AS day, #{bot_category} AS bot_category
      FROM marketing_pageviews
      WHERE inserted_at >= {start_ts:DateTime} AND inserted_at < {end_ts:DateTime}
        AND visitor_hash != ''
        AND ({site:String} = '' OR site = {site:String})
        AND match(path, '^/[A-Za-z0-9._~/-]*$')
    ),
    days AS (
      SELECT site, day, visitor_hash,
             multiIf(countIf(#{internal}) > 0, 'internal',
                     countIf(entrance AND (referrer_host IN (#{scrapers}) OR source IN (#{scrapers}))) > 0, 'scraper',
                     countIf(bot_category != '') > 0, 'bot',
                     countIf(entrance AND (site, referrer_host, toStartOfHour(inserted_at)) IN spikes) > 0
                       OR count() > 50
                       OR (count() >= 10 AND dateDiff('second', min(inserted_at), max(inserted_at)) < count())
                       OR (count() >= 10 AND count() >= 5 * uniqExact(path)), 'automated',
                     '') AS noise,
             {campaign:String} = '' OR countIf(campaign = {campaign:String}) > 0 AS selected
      FROM rows
      GROUP BY site, day, visitor_hash
    ),
    steps AS (
      SELECT site, day, visitor_hash, path, inserted_at,
             sum(toUInt32(entrance OR dateDiff('second', previous_at, inserted_at) > 1800))
               OVER (PARTITION BY site, day, visitor_hash ORDER BY inserted_at
                     ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS visit
      FROM (
        SELECT r.site AS site, r.day AS day, r.visitor_hash AS visitor_hash, r.path AS path,
               r.entrance AS entrance, r.inserted_at AS inserted_at,
               lagInFrame(r.inserted_at, 1, toDateTime64(0, 6))
                 OVER (PARTITION BY r.site, r.day, r.visitor_hash ORDER BY r.inserted_at
                       ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING) AS previous_at
        FROM rows AS r
        INNER JOIN days AS d ON r.site = d.site AND r.day = d.day AND r.visitor_hash = d.visitor_hash
        WHERE d.noise = '' AND d.selected
      )
    ),
    visits AS (
      SELECT site, day, visitor_hash, visit,
             arrayMap(x -> x.2, arraySort(x -> x.1, groupArray((inserted_at, path)))) AS viewed,
             arrayFilter((p, i) -> i = 1 OR p != viewed[i - 1], viewed, arrayEnumerate(viewed)) AS pages
      FROM steps
      GROUP BY site, day, visitor_hash, visit
    )
    """
  end

  defp summary_sql(visits) do
    visits <>
      """
      SELECT site, count() AS visits, uniqExact((day, visitor_hash)) AS visitor_days,
             countIf(length(pages) = 1) AS single_page_visits
      FROM visits
      GROUP BY site
      ORDER BY site
      """
  end

  defp excluded_sql(visits) do
    visits <>
      """
      SELECT noise, count() AS visitor_days
      FROM days
      WHERE noise != '' AND selected
      GROUP BY noise
      """
  end

  defp entry_pages_sql(visits) do
    visits <>
      """
      SELECT site, pages[1] AS path, count() AS visits, countIf(length(pages) = 1) AS single_page_visits
      FROM visits
      GROUP BY site, path
      HAVING visits >= {min_visits:UInt32}
      ORDER BY visits DESC, site, path
      LIMIT {limit:UInt32}
      """
  end

  defp pages_sql(visits) do
    visits <>
      """
      SELECT site, path, count() AS visits, countIf(pages[-1] = path) AS exits
      FROM visits
      ARRAY JOIN arrayDistinct(pages) AS path
      GROUP BY site, path
      HAVING visits >= {min_visits:UInt32}
      ORDER BY visits DESC, site, path
      LIMIT {limit:UInt32}
      """
  end

  defp transitions_sql(visits) do
    visits <>
      """
      SELECT site, step.1 AS from_path, step.2 AS to_path, count() AS visits
      FROM visits
      ARRAY JOIN arrayZip(arrayPopBack(pages), arrayPopFront(pages)) AS step
      GROUP BY site, from_path, to_path
      HAVING visits >= {min_visits:UInt32}
      ORDER BY visits DESC, site, from_path, to_path
      LIMIT {limit:UInt32}
      """
  end

  defp paths_sql(visits) do
    visits <>
      """
      SELECT site, arraySlice(pages, 1, 4) AS pages, count() AS visits
      FROM visits
      WHERE length(pages) > 1
      GROUP BY site, pages
      HAVING visits >= {min_visits:UInt32}
      ORDER BY visits DESC, site
      LIMIT {limit:UInt32}
      """
  end

  defp conversions_sql do
    """
    SELECT site, kind, path, count() AS conversions
    FROM marketing_conversions
    WHERE week >= toDate({first_week:String}) AND week <= toDate({last_week:String})
      AND ({site:String} = '' OR site = {site:String})
      AND match(path, '^/[A-Za-z0-9._~/-]*$')
    GROUP BY site, kind, path
    ORDER BY conversions DESC, site, kind, path
    LIMIT {limit:UInt32}
    """
  end

  # Conversions are counted by week, so the range widens to whole weeks. A
  # failed read is reported as unavailable, never as no conversions.
  defp conversions(run, start_date, end_date) do
    case run.(conversions_sql(), @max_limit) do
      {:ok, rows} ->
        %{
          from: Date.beginning_of_week(start_date, :monday),
          to: Date.end_of_week(end_date, :monday),
          rows:
            Enum.map(
              rows,
              &%{site: &1["site"], kind: &1["kind"], path: &1["path"], conversions: int(&1["conversions"])}
            )
        }

      {:error, _reason} ->
        nil
    end
  end

  defp query(ch_query, sql, params, row_limit) do
    case ch_query.(sql, params: Map.put(params, "limit", row_limit), limit: row_limit) do
      {:ok, %{"rows" => rows}} when is_list(rows) ->
        {:ok, rows}

      {:error, reason} ->
        Logger.warning("Web journeys query failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp site(row) do
    %{
      site: row["site"],
      visits: int(row["visits"]),
      visitor_days: int(row["visitor_days"]),
      single_page_visits: int(row["single_page_visits"])
    }
  end

  defp excluded(rows) do
    counts = Map.new(rows, &{&1["noise"], int(&1["visitor_days"])})

    %{
      internal_visitor_days: Map.get(counts, "internal", 0),
      scraper_visitor_days: Map.get(counts, "scraper", 0),
      bot_visitor_days: Map.get(counts, "bot", 0),
      automated_visitor_days: Map.get(counts, "automated", 0)
    }
  end

  # Only constants are inlined into SQL.
  defp literal(value), do: "'" <> String.replace(value, ~r/['\\]/, "\\\\\\0") <> "'"

  defp int(value) when is_integer(value), do: value

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _rest} -> int
      :error -> 0
    end
  end

  defp int(_value), do: 0
end
