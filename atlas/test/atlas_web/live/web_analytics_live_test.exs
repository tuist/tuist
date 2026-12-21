defmodule AtlasWeb.WebAnalyticsLiveTest do
  use AtlasWeb.ConnCase, async: true

  import Mimic
  import Phoenix.LiveViewTest

  alias Atlas.WebJourneys
  alias Atlas.WebTraffic

  setup :set_mimic_from_context
  setup :verify_on_exit!

  test "the analytics section keeps existing access and protects production reports", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{scopes: []})
    {:ok, view, _} = live(conn, ~p"/tasks")
    assert has_element?(view, ~s(#sidebar-analytics a[href="/"]))
    assert has_element?(view, ~s(#sidebar-analytics a[href="/commercial/gtm/acquisition"]))
    refute has_element?(view, ~s(#sidebar-gtm a[href="/commercial/gtm/acquisition"]))

    for path <- [~p"/analytics/website", ~p"/analytics/journeys", ~p"/tuist/mcp"] do
      refute has_element?(view, ~s(#sidebar-analytics a[href="#{path}"]))
      assert {:error, {:redirect, %{to: "/commercial/sales"}}} = live(conn, path)
    end
  end

  test "website sums both sites, switches metrics locally and passes the site and period to the same report as MCP", %{
    conn: conn
  } do
    {conn, _} = log_in_user(conn, %{scopes: ["tuist_data:read"]})
    today = Date.utc_today()
    first = Date.add(today, -6)

    sites =
      for {site, count} <- [{"tuist.dev", 9}, {"struo.run", 3}] do
        %{
          site: site,
          date: today,
          pageviews: count,
          visits: 2,
          visitors: 1,
          comparable: false,
          visitors_since: DateTime.new!(today, ~T[00:00:00])
        }
      end

    report = %{sites: sites, series: sites, pages: [], campaigns: [], referrers: [], agent_reads: nil}
    expect(WebTraffic, :report, fn {^first, ^today}, [site: nil] -> {:ok, report} end)

    expect(WebTraffic, :report, fn {^first, ^today}, [site: "struo.run"] -> {:ok, %{report | sites: [], series: []}} end)

    {:ok, view, _} = live(conn, ~p"/analytics/website?range=last-7-days&site=invalid")
    render_async(view)
    assert has_element?(view, "#website-widget-pageviews [data-part=value]", "12")
    assert has_element?(view, "#visitor-coverage", "Partial")
    assert has_element?(view, "#website-analytics [data-part=description]", "heuristic")
    view |> element("#website-usage [phx-value-widget=visits]") |> render_click()
    assert has_element?(view, "#website-chart-visits")
    items = view |> element("#analytics-site-content-portal") |> render()
    assert items =~ "range=last-7-days&amp;site=struo.run&amp;widget=visits"
    render_patch(view, ~p"/analytics/website?range=last-7-days&site=struo.run&widget=visits")
    render_async(view)
    assert has_element?(view, "#website-empty")
  end

  test "visitor-days distinguish missing coverage, tracked zeroes and staggered site starts" do
    site = %{
      site: "tuist.dev",
      visitors_since: ~U[2026-01-02 01:00:00Z],
      comparable: false,
      visits: 1,
      pageviews: 2,
      visitors: 1
    }

    other = %{site | site: "struo.run", visitors_since: nil, visitors: 0}
    report = %{sites: [site, other], series: [Map.put(site, :date, ~D[2026-01-02])], pages: []}
    result = AtlasWeb.WebReports.traffic(report, {~D[2026-01-01], ~D[2026-01-03]})
    assert Enum.map(result.daily, & &1.visitors) == [nil, 1, 0]
    assert result.visitors == 1
    assert result.visitor_coverage == :partial
    missing = AtlasWeb.WebReports.traffic(%{report | sites: [other], series: []}, {~D[2026-01-01], ~D[2026-01-03]})
    assert missing.visitors == nil
    assert missing.visitor_coverage == :unavailable
  end

  test "journeys retry a failed read and show only the aggregate paths returned by Tuist", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{scopes: ["tuist_data:read"]})
    expect(WebJourneys, :report, fn _, [site: "tuist.dev"] -> {:error, :unavailable} end)

    expect(WebJourneys, :report, fn _, [site: "tuist.dev"] ->
      {:ok,
       %{
         sites: [%{visits: 9, visitor_days: 8, single_page_visits: 2}],
         entry_pages: [],
         pages: [],
         transitions: [],
         conversions: nil,
         paths: [%{site: "tuist.dev", pages: ["/", "/docs"], visits: 7}]
       }}
    end)

    {:ok, view, _} = live(conn, ~p"/analytics/journeys?site=tuist.dev")
    render_async(view)
    view |> element("#journeys-retry") |> render_click()
    render_async(view)
    assert has_element?(view, "#web-paths", "/ → /docs")
    assert has_element?(view, "#journeys-usage dd", "9")
  end
end
