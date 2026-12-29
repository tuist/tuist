defmodule Atlas.MCP.Tools.GetTuistMCPAnalyticsTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.Audit
  alias Atlas.MCP.Server
  alias Atlas.MCP.Tools.GetTuistMCPAnalytics
  alias Atlas.TuistServer

  test "returns Tuist aggregates through MCP, including widget comparisons and linked sequences" do
    today = Date.utc_today()
    date = Date.to_iso8601(today)
    first = Date.to_iso8601(Date.add(today, -1))

    expect(TuistServer, :clickhouse_query, fn sql, [params: params] ->
      assert sql =~ "FROM mcp_daily"
      assert params == %{"first" => first, "last" => date, "selected" => ""}
      values = [4, 1, 40, 800, 210, 1, 0, [1000, 2300, 2500], 1]

      rows([
        ["total", "" | values],
        ["day", date | values],
        ["tool", "get_test_run" | values],
        ["client", "amp" | values],
        ["error", "tool_error", 1 | tl(values)]
      ])
    end)

    expect(TuistServer, :clickhouse_query, fn _, _ ->
      rows([[2, 4, 100, ["get_test_run", "list_projects"], ["get_test_run"]]])
    end)

    expect(TuistServer, :clickhouse_query, fn _, [params: params] ->
      assert params["previous"] == Date.to_iso8601(Date.add(today, -3))
      rows([[2, 1, 1]])
    end)

    expect(TuistServer, :clickhouse_query, fn sql, _ ->
      assert sql =~ "FROM mcp_events"

      rows([
        [1, "", "", 1, 3, 1, 2, 1, 1, 1, 0, 0, 0],
        [0, "get_test_run", "get_test_run", 0, 2, 0, 0, 0, 0, 0, 0, 0, 0]
      ])
    end)

    request = %{
      "jsonrpc" => "2.0",
      "method" => "tools/call",
      "id" => 1,
      "params" => %{"name" => "get_tuist_mcp_analytics", "arguments" => %{"days" => 2}}
    }

    assert %{"result" => %{"structuredContent" => report}} = Server.handle_message(executive_mcp_conn(), request)
    assert %{"calls" => 4, "active_tools" => 1, "error_rate_pct" => 25.0, "metrics" => metrics} = report
    assert report["previous"]["error_rate_pct"] == 50.0
    assert [%{"date" => ^first, "error_rate_pct" => nil}, %{"date" => ^date, "calls" => 4}] = report["daily"]
    assert metrics["unused_tools"] == ["list_projects"]
    assert metrics["p95_ms"] == 2.3
    assert metrics["empty_rate_pct"] == 33.3
    assert metrics["behavior"]["recovery_rate_pct"] == 100.0
    assert [%{"first" => "get_test_run", "count" => 2}] = metrics["behavior"]["sequences"]
    assert {[activity], _} = Audit.list_activities(action: "mcp.tool_called")
    assert activity.metadata["arguments"] == %{}
  end

  test "filters on Tuist tools, preserves global discovery and omits linked calls" do
    last = Date.to_iso8601(Date.add(Date.utc_today(), -5))

    expect(TuistServer, :clickhouse_query, fn _, [params: params] ->
      assert params["selected"] == "get_xcode_build" and params["last"] == last
      rows([])
    end)

    expect(TuistServer, :clickhouse_query, fn _, [params: params] ->
      refute Map.has_key?(params, "selected")
      rows([[1, 1, 30, ["get_xcode_build"], []]])
    end)

    expect(TuistServer, :clickhouse_query, fn _, _ -> rows([[0, 0, 0]]) end)
    args = %{"days" => 1, "end_date" => last, "tool" => "get_xcode_build"}

    assert {:ok, %{calls: 0, previous: nil, metrics: %{behavior: nil, discoveries: 1}}} =
             execute_tool(GetTuistMCPAnalytics, executive_mcp_conn(), args)
  end

  test "requires Tuist data access and rejects unsafe filters and out-of-range dates before querying" do
    reject(&TuistServer.clickhouse_query/2)

    for scope <- ["admin:read", "audit:read"] do
      conn = mcp_conn(insert_user!(%{scopes: [scope]}))
      assert {:error, _} = execute_tool(GetTuistMCPAnalytics, conn, %{})
    end

    conn = executive_mcp_conn()

    for args <- [
          %{"days" => 366},
          %{"tool" => "not a name"},
          %{"end_date" => "9999-12-31"},
          %{"tool_name" => "get_test_run"},
          %{"tool" => nil}
        ] do
      assert {:error, _} = execute_tool(GetTuistMCPAnalytics, conn, args)
    end
  end

  @tag :external
  test "ClickHouse counts only adjacent calls to the same search tool as repeat searches" do
    fixture = """
    (SELECT now64(6) - toIntervalSecond(10 - number) AS timestamp,
            ['search_tuist','search_pulse_logs','search_pulse_logs','get_project','get_project'][number+1] AS tool,
            'call' AS kind, 'session' AS session, 'ok' AS outcome, '' AS input_tag, 0 AS output_bytes
     FROM numbers(5))
    """

    expect(TuistServer, :clickhouse_query, fn _, _ -> rows([]) end)
    expect(TuistServer, :clickhouse_query, fn _, _ -> rows([[0, 0, 0, [], []]]) end)
    expect(TuistServer, :clickhouse_query, fn _, _ -> rows([[0, 0, 0]]) end)

    expect(TuistServer, :clickhouse_query, fn sql, [params: params] ->
      query = String.replace(sql, "FROM mcp_events", "FROM " <> fixture)

      response =
        Req.post!("http://127.0.0.1:8123/",
          body: query <> " FORMAT JSONCompact",
          params: [param_first: params["first"], param_last: params["last"], output_format_json_quote_64bit_integers: 0]
        )

      assert response.status == 200
      rows(response.body["data"])
    end)

    assert {:ok, %{metrics: %{behavior: %{repeats: 2, repeat_searches: 1}}}} =
             execute_tool(GetTuistMCPAnalytics, executive_mcp_conn(), %{"days" => 2})
  end

  test "never substitutes Atlas audit data for unavailable or incomplete Tuist results" do
    for result <- [{:error, :unavailable}, {:ok, %{"truncated" => true}}] do
      expect(TuistServer, :clickhouse_query, fn _, _ -> result end)

      assert {:error, "Tuist MCP analytics are unavailable."} =
               execute_tool(GetTuistMCPAnalytics, executive_mcp_conn(), %{})
    end
  end

  defp rows(rows) do
    columns = if rows == [], do: [], else: Enum.map(1..length(hd(rows)), &to_string/1)
    {:ok, %{"columns" => columns, "truncated" => false, "rows" => Enum.map(rows, &Map.new(Enum.zip(columns, &1)))}}
  end
end
