defmodule Atlas.WebTraffic do
  @moduledoc """
  Traffic of Tuist's public sites, tuist.dev (marketing and documentation
  pages) and struo.run: pageviews and visits per site, day, page, blog post,
  referring site and campaign.

  The Tuist server records it (see `Tuist.Marketing.Attribution.record_pageview/1`
  in `server/`) as ClickHouse `marketing_pageviews`, one anonymous row per page
  a browser rendered, reported by a cookieless beacon. Atlas reads it through
  `Atlas.TuistServer`'s read-only ClickHouse proxy and stores no copy.

    * A pageview is a page a browser rendered. A visit is an entrance: a
      pageview with no `Referer` or one from another site, so one person
      opening the site twice from a search result is two visits.
    * Visitors are approximate daily unique visitors, from each row's
      `visitor_hash` (a SHA-256 of a salt deleted after its UTC day, the site,
      the IP address and the user agent). They are counted per day and summed
      over the window, so they are visitor-days, not people: the same person
      on two days counts twice, people behind one address with the same
      browser count once, and a browser that switches networks counts twice.
      Rows without a hash (before hashing shipped, or while the shared salt
      was unavailable) are left out, so visitors start at `visitors_since`.
    * Humans are approximated, not verified: the beacon runs only after the page
      renders, skips browsers that declare automation (`navigator.webdriver`)
      and prerendered pages nobody opened, and the server drops user agents
      that name themselves crawlers, previews or scripts and rate-limits each
      address. Headless browsers that hide it are still counted.
    * Known noise is counted separately rather than in the totals: internal
      smoke-test traffic (`@internal_campaigns`), entrances from scraper or
      GitHub-mirror sites (`@scraper_hosts`), views by clients Cloudflare
      verified as bots or agents (`bot_category`, set from Cloudflare's
      `X-Tuist-Bot-Category` header; empty for everyone else and on rows before
      the column existed), and entrances in automated spikes: an hour in which
      one referring site sent at least 100 entrances, 5 or more per
      daily visitor. A scraper presenting as an ordinary browser is caught only
      by that spike rule.
    * Pages verified agents fetch (ChatGPT-User, Googlebot, ...) run no
      beacon. The server counts them in `marketing_agent_reads`, reported here
      as `agent_reads`.
    * Counting began when the beacon shipped (`tracking_since`). A window that
      starts before it is partial, and its trend is not growth.
  """

  alias Atlas.TuistServer

  require Logger

  # Campaigns Tuist's own automation uses, such as Amp's production smoke
  # checks of the landing flow.
  @internal_campaigns ["amp-prod-smoke"]

  # Sites that mirror GitHub or scrape pages and link back to them. Their
  # entrances are bots or mirrors, not people choosing Tuist.
  @scraper_hosts ["coder.social", "githubhelp.com", "git.chanpinqingbaoju.com", "pandabuygo.com"]

  # An hour in which one referring site sends this many entrances, at this
  # many or more per daily visitor, is a scraper replaying one search result.
  # The December 2026 bursts sent about 1,950 entrances an hour at 17 per
  # visitor; ordinary hours stay under 75 from any one site.
  @spike_min_entrances 100
  @spike_per_visitor 5

  # Anyone can send the beacon, so rankings list only values shaped like what
  # they name: a page path, a host name, a campaign value. The Tuist server
  # drops anything else before storing it (`Tuist.Marketing.Attribution`); this
  # keeps free text stored before it did out of the rankings too. Totals still
  # count those rows.
  @plain_path "match(path, '^/[A-Za-z0-9._~/-]*$')"
  @plain_host "match(referrer_host, '^([a-z0-9-]+([.][a-z0-9-]+)*)?$')"
  @plain_campaign Enum.map_join(
                    ~w(source medium campaign content),
                    " AND ",
                    &"match(#{&1}, '^[\\\\p{L}\\\\p{M}\\\\p{N} ._~+:/@|-]*$')"
                  )

  @sites ["tuist.dev", "struo.run"]
  @default_limit 25
  @max_limit 100

  def sites, do: @sites
  def internal_campaigns, do: @internal_campaigns
  def scraper_hosts, do: @scraper_hosts

  @doc """
  The SQL naming a pageview's Cloudflare bot category: the column, or an
  empty string while the Tuist server's ClickHouse has not added it yet
  (system tables are closed to the proxy, so a zero-row read checks).
  """
  def bot_category_sql(ch_query) do
    case ch_query.("SELECT bot_category FROM marketing_pageviews LIMIT 0", params: %{}, limit: 1) do
      {:ok, _result} -> "bot_category"
      {:error, _reason} -> "''"
    end
  end

  @doc """
  A `spikes` CTE: (site, referrer_host, hour) of the automated entrance
  bursts from `from_param` (a `DateTime` query parameter) to `end_ts`.
  Match entrances with `(site, referrer_host, toStartOfHour(inserted_at)) IN spikes`.
  """
  def spikes_cte(from_param) do
    """
    spikes AS (
      SELECT site, referrer_host, toStartOfHour(inserted_at) AS hour
      FROM marketing_pageviews
      WHERE inserted_at >= {#{from_param}:DateTime} AND inserted_at < {end_ts:DateTime}
        AND entrance AND visitor_hash != ''
        AND ({site:String} = '' OR site = {site:String})
      GROUP BY site, referrer_host, hour
      HAVING count() >= #{@spike_min_entrances} AND count() >= #{@spike_per_visitor} * uniqExact(visitor_hash)
    )\
    """
  end

  @doc """
  Measures the inclusive `{start_date, end_date}` window (UTC days),
  optionally for one `:site`, with `:limit` rows per ranking.

  Returns `{:ok, report}` with `sites` (per site: `pageviews`, `visits`,
  `visitors` (visitor-days), their `previous_*` counts for the equally long
  window before, `tracking_since`, `visitors_since` (the first hashed view,
  nil before any) and `comparable`, false when that earlier window predates
  tracking), `excluded` (internal and verified-bot pageviews, scraper and
  automated-spike visits),
  `series` (per site and day, with that day's unique `visitors`), and the
  rankings `pages` and `blog_posts` (each with `visitors`, visitor-days),
  `referrers` and `campaigns`, and `agent_reads` (pages verified agents
  fetched, by `agents` and `pages`; nil while the server has no table for
  them). `{:error, :not_configured}` without a
  reachable Tuist server; `{:error, reason}` when a query fails.
  """
  def report({%Date{} = start_date, %Date{} = end_date}, opts \\ []) do
    ch_query = Keyword.get(opts, :ch_query, &TuistServer.clickhouse_query/2)
    configured_fun = Keyword.get(opts, :configured?, &TuistServer.configured?/0)
    limit = opts |> Keyword.get(:limit, @default_limit) |> min(@max_limit) |> max(1)
    site = Keyword.get(opts, :site)

    previous_start = Date.add(start_date, -(Date.diff(end_date, start_date) + 1))

    params = %{
      "previous_ts" => "#{Date.to_iso8601(previous_start)} 00:00:00",
      "start_ts" => "#{Date.to_iso8601(start_date)} 00:00:00",
      "end_ts" => "#{Date.to_iso8601(Date.add(end_date, 1))} 00:00:00",
      "site" => site || ""
    }

    run = fn sql, row_limit -> query(ch_query, sql, params, row_limit) end

    if configured_fun.() do
      rows = rows_cte(bot_category_sql(ch_query))

      with {:ok, summary} <- run.(summary_sql(rows), 10),
           {:ok, since} <- run.(tracking_since_sql(), 10),
           {:ok, series} <- run.(series_sql(rows), 2 * 400),
           {:ok, pages} <- run.(pages_sql(rows, ""), limit),
           {:ok, blog_posts} <- run.(pages_sql(rows, "AND match(path, '^/blog/[^/]+')"), limit),
           {:ok, referrers} <- run.(referrers_sql(rows), limit),
           {:ok, campaigns} <- run.(campaigns_sql(rows), limit) do
        {:ok,
         %{
           sites: sites_summary(summary, since, previous_start),
           excluded: excluded(summary),
           series:
             Enum.map(
               series,
               &%{
                 site: &1["site"],
                 date: parse_date(&1["date"]),
                 pageviews: int(&1["pageviews"]),
                 visits: int(&1["visits"]),
                 visitors: int(&1["visitors"])
               }
             ),
           pages: Enum.map(pages, &page/1),
           blog_posts: Enum.map(blog_posts, &page/1),
           referrers: Enum.map(referrers, &referrer/1),
           campaigns: Enum.map(campaigns, &campaign/1),
           agent_reads: agent_reads(run, limit)
         }}
      end
    else
      {:error, :not_configured}
    end
  end

  # Every query reads the window and the one before it, classifying each row
  # once: `noise` names why a row is left out of the totals.
  defp rows_cte(bot_category) do
    internal = Enum.map_join(@internal_campaigns, " OR ", &"startsWith(campaign, #{literal(&1)})")
    scrapers = Enum.map_join(@scraper_hosts, ", ", &literal/1)

    """
    WITH #{spikes_cte("previous_ts")},
    rows AS (
      SELECT site, path, locale, entrance, referrer_host, source, medium, campaign, content, inserted_at,
             visitor_hash, toDate(inserted_at) AS day,
             inserted_at >= {start_ts:DateTime} AS current,
             multiIf(#{internal}, 'internal',
                     entrance AND (referrer_host IN (#{scrapers}) OR source IN (#{scrapers})), 'scraper',
                     #{bot_category} != '', 'bot',
                     entrance AND (site, referrer_host, toStartOfHour(inserted_at)) IN spikes, 'automated',
                     '') AS noise
      FROM marketing_pageviews
      WHERE inserted_at >= {previous_ts:DateTime} AND inserted_at < {end_ts:DateTime}
        AND ({site:String} = '' OR site = {site:String})
    )
    """
  end

  defp summary_sql(rows) do
    rows <>
      """
      SELECT site,
             countIf(current AND noise = '') AS pageviews,
             countIf(current AND noise = '' AND entrance) AS visits,
             countIf(NOT current AND noise = '') AS previous_pageviews,
             countIf(NOT current AND noise = '' AND entrance) AS previous_visits,
             uniqExactIf((day, visitor_hash), current AND noise = '' AND visitor_hash != '') AS visitors,
             uniqExactIf((day, visitor_hash), NOT current AND noise = '' AND visitor_hash != '') AS previous_visitors,
             countIf(current AND noise = 'internal') AS internal_pageviews,
             countIf(current AND noise = 'scraper') AS scraper_visits,
             countIf(current AND noise = 'bot') AS bot_pageviews,
             countIf(current AND noise = 'automated') AS automated_visits
      FROM rows
      GROUP BY site
      ORDER BY site
      """
  end

  defp tracking_since_sql do
    """
    SELECT site, toString(min(inserted_at)) AS since,
           if(countIf(visitor_hash != '') = 0, '', toString(minIf(inserted_at, visitor_hash != ''))) AS visitors_since
    FROM marketing_pageviews
    WHERE ({site:String} = '' OR site = {site:String})
    GROUP BY site
    """
  end

  defp series_sql(rows) do
    rows <>
      """
      SELECT site, toString(day) AS date,
             count() AS pageviews, countIf(entrance) AS visits,
             uniqExactIf(visitor_hash, visitor_hash != '') AS visitors
      FROM rows
      WHERE current AND noise = ''
      GROUP BY site, day
      ORDER BY site, day
      """
  end

  # A page's visits are the visits that started on it (it was their landing
  # page); its pageviews include views reached by links within the site.
  # Its visitors are the distinct (day, visitor) pairs that viewed it.
  defp pages_sql(rows, filter) do
    rows <>
      """
      SELECT site, path,
             countIf(current) AS pageviews,
             countIf(current AND entrance) AS visits,
             uniqExactIf((day, visitor_hash), current AND visitor_hash != '') AS visitors,
             countIf(NOT current) AS previous_pageviews,
             toString(min(inserted_at)) AS first_seen
      FROM rows
      WHERE noise = '' AND #{@plain_path} #{filter}
      GROUP BY site, path
      HAVING pageviews > 0
      ORDER BY pageviews DESC, visits DESC, site, path
      LIMIT {limit:UInt32}
      """
  end

  defp referrers_sql(rows) do
    rows <>
      """
      SELECT site, referrer_host,
             countIf(current) AS visits,
             countIf(NOT current) AS previous_visits
      FROM rows
      WHERE noise = '' AND entrance AND #{@plain_host}
      GROUP BY site, referrer_host
      HAVING visits > 0
      ORDER BY visits DESC, site, referrer_host
      LIMIT {limit:UInt32}
      """
  end

  defp campaigns_sql(rows) do
    rows <>
      """
      SELECT site, source, medium, campaign, content,
             countIf(current) AS visits,
             countIf(NOT current) AS previous_visits
      FROM rows
      WHERE noise = '' AND entrance AND source != '' AND #{@plain_campaign}
      GROUP BY site, source, medium, campaign, content
      HAVING visits > 0
      ORDER BY visits DESC, site, source, campaign, content
      LIMIT {limit:UInt32}
      """
  end

  defp query(ch_query, sql, params, row_limit) do
    case ch_query.(sql, params: Map.put(params, "limit", row_limit), limit: row_limit) do
      {:ok, %{"rows" => rows}} when is_list(rows) ->
        {:ok, rows}

      {:error, reason} ->
        Logger.warning("Web traffic query failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp sites_summary(summary, since, previous_start) do
    visitors_since = Map.new(since, &{&1["site"], parse_datetime(&1["visitors_since"])})
    since = Map.new(since, &{&1["site"], parse_datetime(&1["since"])})

    Enum.map(summary, fn row ->
      tracking_since = since[row["site"]]

      %{
        site: row["site"],
        pageviews: int(row["pageviews"]),
        visits: int(row["visits"]),
        previous_pageviews: int(row["previous_pageviews"]),
        previous_visits: int(row["previous_visits"]),
        visitors: int(row["visitors"]),
        previous_visitors: int(row["previous_visitors"]),
        tracking_since: tracking_since,
        visitors_since: visitors_since[row["site"]],
        comparable:
          not is_nil(tracking_since) and
            Date.before?(DateTime.to_date(tracking_since), previous_start)
      }
    end)
  end

  defp excluded(summary) do
    %{
      internal_pageviews: summary |> Enum.map(&int(&1["internal_pageviews"])) |> Enum.sum(),
      scraper_visits: summary |> Enum.map(&int(&1["scraper_visits"])) |> Enum.sum(),
      bot_pageviews: summary |> Enum.map(&int(&1["bot_pageviews"])) |> Enum.sum(),
      automated_visits: summary |> Enum.map(&int(&1["automated_visits"])) |> Enum.sum(),
      internal_campaigns: @internal_campaigns,
      scraper_hosts: @scraper_hosts,
      automated_rule:
        "entrances in an hour when one referring site sent at least #{@spike_min_entrances}, " <>
          "#{@spike_per_visitor} or more per daily visitor"
    }
  end

  # Pages verified agents fetched, which no beacon reports. A failed read
  # (no table yet) is reported as unavailable, never as no reads.
  defp agent_reads(run, limit) do
    with {:ok, agents} <- run.(agent_reads_sql("category, agent", "uniqExact(path) AS pages"), limit),
         {:ok, pages} <- run.(agent_reads_sql("path", "uniqExact(agent) AS agents"), limit) do
      %{
        agents:
          Enum.map(
            agents,
            &%{
              site: &1["site"],
              category: &1["category"],
              agent: &1["agent"],
              reads: int(&1["reads"]),
              previous_reads: int(&1["previous_reads"]),
              pages: int(&1["pages"])
            }
          ),
        pages:
          Enum.map(
            pages,
            &%{
              site: &1["site"],
              path: &1["path"],
              reads: int(&1["reads"]),
              previous_reads: int(&1["previous_reads"]),
              agents: int(&1["agents"])
            }
          )
      }
    else
      {:error, _reason} -> nil
    end
  end

  defp agent_reads_sql(group, extra) do
    """
    SELECT site, #{group},
           countIf(inserted_at >= {start_ts:DateTime}) AS reads,
           countIf(inserted_at < {start_ts:DateTime}) AS previous_reads,
           #{extra}
    FROM marketing_agent_reads
    WHERE inserted_at >= {previous_ts:DateTime} AND inserted_at < {end_ts:DateTime}
      AND ({site:String} = '' OR site = {site:String})
    GROUP BY site, #{group}
    HAVING reads > 0
    ORDER BY reads DESC, site, #{group}
    LIMIT {limit:UInt32}
    """
  end

  defp page(row) do
    %{
      site: row["site"],
      path: row["path"],
      pageviews: int(row["pageviews"]),
      visits: int(row["visits"]),
      visitors: int(row["visitors"]),
      previous_pageviews: int(row["previous_pageviews"]),
      first_seen: parse_datetime(row["first_seen"])
    }
  end

  defp referrer(row) do
    %{
      site: row["site"],
      referrer_host: row["referrer_host"],
      visits: int(row["visits"]),
      previous_visits: int(row["previous_visits"])
    }
  end

  defp campaign(row) do
    %{
      site: row["site"],
      source: row["source"],
      medium: row["medium"],
      campaign: row["campaign"],
      content: row["content"],
      visits: int(row["visits"]),
      previous_visits: int(row["previous_visits"])
    }
  end

  # Only constants of this module are inlined into SQL.
  defp literal(value), do: "'" <> String.replace(value, ~r/['\\]/, "\\\\\\0") <> "'"

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.slice(value, 0, 10)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_value), do: nil

  defp parse_datetime(value) when is_binary(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
      _ -> nil
    end
  end

  defp parse_datetime(_value), do: nil

  defp int(value) when is_integer(value), do: value

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _rest} -> int
      :error -> 0
    end
  end

  defp int(_value), do: 0
end
