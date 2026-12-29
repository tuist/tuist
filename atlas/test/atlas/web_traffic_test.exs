defmodule Atlas.WebTrafficTest do
  use ExUnit.Case, async: true

  alias Atlas.WebTraffic

  @range {~D[2026-11-26], ~D[2026-11-27]}

  # Answers each query by what it selects, and records the SQL it was sent.
  defp ch_query(test_pid) do
    fn sql, opts ->
      send(test_pid, {:sql, sql, opts})

      rows =
        cond do
          sql =~ "AS internal_pageviews" ->
            [
              %{
                "site" => "tuist.dev",
                "pageviews" => "4",
                "visits" => "2",
                "previous_pageviews" => "3",
                "previous_visits" => "1",
                "visitors" => "3",
                "previous_visitors" => "0",
                "internal_pageviews" => "1",
                "scraper_visits" => "1",
                "bot_pageviews" => "6",
                "automated_visits" => "1948"
              }
            ]

          sql =~ "AS since" ->
            [
              %{
                "site" => "tuist.dev",
                "since" => "2026-11-26 10:00:00.000000",
                "visitors_since" => "2026-11-27 08:00:00.000000"
              }
            ]

          sql =~ "FROM marketing_agent_reads" and sql =~ "AS pages" ->
            [
              %{
                "site" => "tuist.dev",
                "category" => "AI Assistant",
                "agent" => "ChatGPT-User",
                "reads" => "12",
                "previous_reads" => "3",
                "pages" => "4"
              }
            ]

          sql =~ "AS date" ->
            [%{"site" => "tuist.dev", "date" => "2026-11-27", "pageviews" => "4", "visits" => "2", "visitors" => "2"}]

          true ->
            []
        end

      {:ok, %{"rows" => rows}}
    end
  end

  test "reports totals, excluded noise and whether the trend is comparable" do
    assert {:ok, report} = WebTraffic.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    # Tracking began inside the earlier window, so its counts are not a baseline.
    assert [%{site: "tuist.dev", pageviews: 4, visits: 2, previous_visits: 1, comparable: false}] = report.sites
    assert [%{visitors: 3, previous_visitors: 0, visitors_since: ~U[2026-11-27 08:00:00.000000Z]}] = report.sites
    assert %{internal_pageviews: 1, scraper_visits: 1, bot_pageviews: 6, automated_visits: 1948} = report.excluded

    assert %{agents: [%{agent: "ChatGPT-User", category: "AI Assistant", reads: 12, pages: 4}], pages: []} =
             report.agent_reads

    assert [%{date: ~D[2026-11-27], visitors: 2}] = report.series
  end

  test "counts visitors as unique hashes per day, summed over days, leaving out views without a hash" do
    WebTraffic.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    assert_received {:sql, "SELECT bot_category FROM marketing_pageviews LIMIT 0", _opts}
    assert_received {:sql, summary_sql, _opts}
    assert summary_sql =~ "uniqExactIf((day, visitor_hash), current AND noise = '' AND visitor_hash != '') AS visitors"
    assert_received {:sql, _since_sql, _opts}
    assert_received {:sql, series_sql, _opts}
    assert series_sql =~ "uniqExactIf(visitor_hash, visitor_hash != '') AS visitors"
    assert series_sql =~ "GROUP BY site, day"
    assert_received {:sql, pages_sql, _opts}
    assert pages_sql =~ "uniqExactIf((day, visitor_hash), current AND visitor_hash != '') AS visitors"
  end

  test "classifies internal campaigns and scraper referrers in every query, and passes the site and limit" do
    WebTraffic.report(@range, ch_query: ch_query(self()), configured?: fn -> true end, site: "struo.run", limit: 500)

    assert_received {:sql, _probe_sql, _opts}
    assert_received {:sql, sql, opts}
    assert sql =~ "startsWith(campaign, 'amp-prod-smoke')"
    assert sql =~ "'coder.social'"
    assert opts[:params]["site"] == "struo.run"
    assert opts[:params]["previous_ts"] == "2026-11-24 00:00:00"
    assert opts[:params]["end_ts"] == "2026-11-28 00:00:00"

    assert_received {:sql, _sql, _opts}
    assert_received {:sql, _sql, _opts}
    assert_received {:sql, pages_sql, pages_opts}
    assert pages_sql =~ "LIMIT {limit:UInt32}"
    assert pages_opts[:params]["limit"] == 100
  end

  test "ranks only paths, referrers and campaigns shaped like one, never stored free text" do
    WebTraffic.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    sqls = for _ <- 1..10, do: assert_received({:sql, sql, _opts}) && sql
    [pages, blog_posts, referrers, campaigns] = Enum.slice(sqls, 4, 4)

    for sql <- [pages, blog_posts], do: assert(sql =~ "match(path, '^/[A-Za-z0-9._~/-]*$')")
    assert referrers =~ "match(referrer_host, '^([a-z0-9-]+([.][a-z0-9-]+)*)?$')"
    for field <- ~w(source medium campaign content), do: assert(campaigns =~ "match(#{field}, '^[\\\\p{L}")
  end

  test "leaves out views Cloudflare labelled as bots and entrances in an hour one referrer flooded" do
    WebTraffic.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    assert_received {:sql, _probe_sql, _opts}
    assert_received {:sql, summary_sql, _opts}
    assert summary_sql =~ "bot_category != '', 'bot'"
    assert summary_sql =~ "HAVING count() >= 100 AND count() >= 5 * uniqExact(visitor_hash)"
    assert summary_sql =~ "entrance AND (site, referrer_host, toStartOfHour(inserted_at)) IN spikes, 'automated'"
  end

  test "treats every view as unlabelled, and agent reads as unavailable, before the server has them" do
    ch_query = fn sql, opts ->
      if sql =~ "bot_category FROM" or sql =~ "marketing_agent_reads",
        do: {:error, :query_failed},
        else: ch_query(self()).(sql, opts)
    end

    assert {:ok, %{agent_reads: nil, sites: [_site]}} =
             WebTraffic.report(@range, ch_query: ch_query, configured?: fn -> true end)

    assert_received {:sql, summary_sql, _opts}
    assert summary_sql =~ "'' != '', 'bot'"
  end

  test "is unavailable without a Tuist server" do
    assert {:error, :not_configured} = WebTraffic.report(@range, configured?: fn -> false end)
  end
end
