defmodule Atlas.WebJourneysTest do
  use ExUnit.Case, async: true

  alias Atlas.WebJourneys

  @range {~D[2026-12-02], ~D[2026-12-03]}

  # Answers each query by what it selects, and records the SQL and options.
  defp ch_query(test_pid, opts \\ []) do
    fn sql, query_opts ->
      send(test_pid, {:sql, sql, query_opts})

      cond do
        sql =~ "FROM marketing_conversions" and opts[:conversions_fail] ->
          {:error, :query_failed}

        sql =~ "FROM marketing_conversions" ->
          {:ok, %{"rows" => [%{"site" => "tuist.dev", "kind" => "signup", "path" => "/pricing", "conversions" => "3"}]}}

        sql =~ "AS single_page_visits\nFROM visits\nGROUP BY site\n" ->
          {:ok,
           %{"rows" => [%{"site" => "tuist.dev", "visits" => "9", "visitor_days" => "7", "single_page_visits" => "6"}]}}

        sql =~ "SELECT noise" ->
          {:ok,
           %{"rows" => [%{"noise" => "automated", "visitor_days" => "2"}, %{"noise" => "bot", "visitor_days" => "4"}]}}

        sql =~ "arraySlice(pages, 1, 4)" ->
          {:ok, %{"rows" => [%{"site" => "tuist.dev", "pages" => ["/", "/pricing"], "visits" => "5"}]}}

        true ->
          {:ok, %{"rows" => []}}
      end
    end
  end

  test "reports visits, excluded visitor-days, paths and weekly conversions" do
    assert {:ok, report} = WebJourneys.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    assert [%{site: "tuist.dev", visits: 9, visitor_days: 7, single_page_visits: 6}] = report.sites

    assert %{automated_visitor_days: 2, bot_visitor_days: 4, internal_visitor_days: 0, scraper_visitor_days: 0} =
             report.excluded

    assert [%{pages: ["/", "/pricing"], visits: 5}] = report.paths

    # Conversions hold only the week, so the range widens to whole weeks.
    assert %{from: ~D[2026-11-30], to: ~D[2026-12-06], rows: [%{kind: "signup", path: "/pricing", conversions: 3}]} =
             report.conversions
  end

  test "drops whole visitor-days as noise, never single views, and hides groups under five visits" do
    WebJourneys.report(@range, ch_query: ch_query(self()), configured?: fn -> true end)

    assert_received {:sql, "SELECT bot_category FROM marketing_pageviews LIMIT 0", _opts}
    assert_received {:sql, sql, opts}
    assert sql =~ "GROUP BY site, day, visitor_hash"
    assert sql =~ "countIf(bot_category != '') > 0, 'bot'"
    assert sql =~ "countIf(entrance AND (site, referrer_host, toStartOfHour(inserted_at)) IN spikes) > 0"
    assert sql =~ "WHERE inserted_at >= {start_ts:DateTime} AND inserted_at < {end_ts:DateTime}\n    AND entrance"
    assert sql =~ "WHERE d.noise = '' AND d.selected"
    assert sql =~ "startsWith(campaign, 'amp-prod-smoke')"
    assert sql =~ "'coder.social'"
    assert opts[:params]["min_visits"] == 5
    assert opts[:params]["end_ts"] == "2026-12-04 00:00:00"

    assert_received {:sql, _excluded, _opts}
    assert_received {:sql, entry_sql, _opts}
    assert entry_sql =~ "HAVING visits >= {min_visits:UInt32}"
  end

  test "leaves conversions out with a campaign filter, which they cannot follow" do
    assert {:ok, report} =
             WebJourneys.report(@range, ch_query: ch_query(self()), configured?: fn -> true end, campaign: "launch")

    assert report.conversions == nil
    assert_received {:sql, _probe_sql, _opts}
    assert_received {:sql, _sql, opts}
    assert opts[:params]["campaign"] == "launch"
    refute_received {:sql, "SELECT site, kind" <> _, _opts}
  end

  test "reports conversions as unavailable, not zero, when they cannot be read" do
    assert {:ok, %{conversions: nil}} =
             WebJourneys.report(@range,
               ch_query: ch_query(self(), conversions_fail: true),
               configured?: fn -> true end
             )
  end

  test "is not configured without a Tuist server" do
    assert {:error, :not_configured} = WebJourneys.report(@range, configured?: fn -> false end)
  end
end
