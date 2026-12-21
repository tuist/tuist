defmodule AtlasWeb.MCPAnalyticsLiveTest do
  use AtlasWeb.ConnCase, async: true

  import Mimic
  import Phoenix.LiveViewTest

  alias Atlas.TuistMCPAnalytics

  @scopes ["tuist_data:read"]

  setup :set_mimic_from_context
  setup :verify_on_exit!

  test "neither admin nor audit access alone allows analytics", %{conn: conn} do
    for scope <- ["admin:read", "audit:read"] do
      {signed_in, _} = log_in_user(conn, %{scopes: [scope]})
      assert {:error, {:redirect, %{to: "/commercial/sales"}}} = live(signed_in, ~p"/tuist/mcp")
    end
  end

  test "selecting a metric reuses the report, and tool and date filters persist across patches", %{conn: conn} do
    parent = self()

    stub(TuistMCPAnalytics, :report, fn days, tool, last ->
      send(parent, {:report, days, tool, last})
      {:ok, report()}
    end)

    {conn, _} = log_in_user(conn, %{scopes: @scopes})
    {:ok, view, _} = live(conn, ~p"/tuist/mcp?tool=bad-name&widget=invalid")
    render_async(view)
    today = Date.utc_today()
    assert_received {:report, 30, nil, ^today}
    assert has_element?(view, "#mcp-analytics h1", "Tuist MCP analytics")
    assert has_element?(view, "#mcp-date-range-picker[data-selected-preset='last-30-days']")
    assert has_element?(view, "#mcp-chart-calls #mcp-daily-chart[phx-hook=NooraChart]")
    assert has_element?(view, "#mcp-widget-error_rate_pct [data-part=value]", "25.0%")
    assert has_element?(view, "#mcp-reliability dt", "timeout")
    assert has_element?(view, "#mcp-efficiency dd", "1,200")
    assert has_element?(view, "#mcp-behavior")
    assert has_element?(view, "#mcp-discovery li", "get_project")
    refute has_element?(view, "#mcp-approvals")

    view |> element("#mcp-usage [phx-value-widget=errors]") |> render_click()
    assert_patch(view, "/tuist/mcp?range=last-30-days&widget=errors")
    render_async(view)
    assert has_element?(view, "#mcp-chart-errors #mcp-daily-chart [data-part=data]", "Errors")
    refute_received {:report, _, _, _}

    view |> element("#mcp-tool-table a", "list_projects") |> render_click()
    assert_patch(view, "/tuist/mcp?range=last-30-days&tool=list_projects&widget=errors")
    render_async(view)
    assert_received {:report, 30, "list_projects", ^today}
    refute has_element?(view, "#mcp-tool-table")
    refute has_element?(view, "#mcp-behavior")

    first = Date.add(today, -6)
    last = Date.add(today, -2)

    render_hook(view, "range_changed", %{
      "preset" => "custom",
      "value" => %{"start" => to_string(first), "end" => to_string(last)}
    })

    assert_patch(view, "/tuist/mcp?end=#{last}&range=custom&start=#{first}&tool=list_projects&widget=errors")
    render_async(view)
    assert_received {:report, 5, "list_projects", ^last}

    view |> element("#mcp-all-tools") |> render_click()
    assert_patch(view, "/tuist/mcp?end=#{last}&range=custom&start=#{first}&widget=errors")
    render_async(view)
    assert_received {:report, 5, nil, ^last}
    assert has_element?(view, "#mcp-tool-table")
    render_hook(view, "range_changed", %{"preset" => "last-7-days"})
    assert_patch(view, "/tuist/mcp?range=last-7-days&widget=errors")
    render_async(view)
    assert_received {:report, 7, nil, ^today}
  end

  test "an unavailable report can be retried without showing empty or fallback data", %{conn: conn} do
    stub(TuistMCPAnalytics, :report, fn _, _, _ -> {:ok, report()} end)
    expect(TuistMCPAnalytics, :report, fn _, _, _ -> {:error, :unavailable} end)
    {conn, _} = log_in_user(conn, %{scopes: @scopes})
    {:ok, view, _} = live(conn, ~p"/tuist/mcp")
    render_async(view)
    assert has_element?(view, "#mcp-error[role=alert]")
    refute has_element?(view, "#mcp-empty, #mcp-audit-fallback, #mcp-usage [data-part=widgets]")
    view |> element("#mcp-retry") |> render_click()
    render_async(view)
    assert has_element?(view, "#mcp-daily-chart")
    refute has_element?(view, "#mcp-error")
  end

  test "empty reports still show discovery and cap custom ranges at one year", %{conn: conn} do
    today = Date.utc_today()

    stub(TuistMCPAnalytics, :report, fn 365, nil, ^today ->
      {:ok,
       %{
         calls: 0,
         metrics: %{tools: [], discoveries: 2, avg_catalog_tools: 12, avg_catalog_tokens: 300, unused_tools: []},
         previous: nil,
         error_rate_pct: nil,
         errors: 0,
         active_tools: 0
       }}
    end)

    {conn, _} = log_in_user(conn, %{scopes: @scopes})
    {:ok, view, _} = live(conn, ~p"/tuist/mcp?range=custom&start=2020-01-01&end=#{Date.to_iso8601(today)}")
    render_async(view)
    assert has_element?(view, "#mcp-empty img[data-theme=light]")
    assert has_element?(view, "#mcp-discovery dd", "300")
    refute has_element?(view, "#mcp-daily-chart, #mcp-tool-table, #mcp-error")
  end

  defp report do
    counts = %{calls: 4, errors: 1, error_rate_pct: 25.0, active_tools: 1}

    Map.merge(counts, %{
      previous: %{counts | calls: 2, error_rate_pct: 50.0},
      daily: [Map.put(counts, :date, "2025-03-05")],
      metrics: %{
        tools: [%{tool: "list_projects", calls: 4, errors: 1, p95_ms: 12, estimated_tokens: 300, empty_results: 0}],
        p50_ms: 10,
        p95_ms: 12,
        p99_ms: 14,
        unknown_calls: 0,
        error_categories: [%{name: "timeout", count: 1}],
        clients: [%{name: "cli", count: 4}],
        input_bytes: 1200,
        output_bytes: 800,
        estimated_tokens: 300,
        tokens_per_call: 75,
        empty_results: 0,
        empty_rate_pct: 0,
        behavior: nil,
        discoveries: 1,
        avg_catalog_tools: 2,
        avg_catalog_tokens: 80,
        unused_tools: ["get_project"]
      }
    })
  end
end
