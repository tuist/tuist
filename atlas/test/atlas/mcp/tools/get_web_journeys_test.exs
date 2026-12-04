defmodule Atlas.MCP.Tools.GetWebJourneysTest do
  use Atlas.MCP.ToolCase

  import Mimic

  alias Atlas.MCP.Tools.GetWebJourneys
  alias Atlas.TuistServer
  alias Atlas.WebJourneys

  setup :set_mimic_from_context
  setup :verify_on_exit!

  test "returns the report for a range, site and campaign as JSON, marking paths untrusted" do
    stub(TuistServer, :configured?, fn -> true end)

    expect(WebJourneys, :report, fn {~D[2026-12-02], ~D[2026-12-03]}, opts ->
      assert opts[:site] == "tuist.dev"
      assert opts[:campaign] == "launch"
      assert opts[:limit] == 5

      {:ok,
       %{
         sites: [%{site: "tuist.dev", visits: 9, visitor_days: 7, single_page_visits: 6}],
         excluded: %{internal_visitor_days: 0, scraper_visitor_days: 0, automated_visitor_days: 1},
         min_visits: 5,
         entry_pages: [%{site: "tuist.dev", path: "/", visits: 5, single_page_visits: 4}],
         pages: [],
         transitions: [],
         paths: [],
         conversions: nil
       }}
    end)

    assert {:ok, result} =
             execute_tool(GetWebJourneys, %{}, %{
               "start_date" => "2026-12-02",
               "end_date" => "2026-12-03",
               "site" => "tuist.dev",
               "campaign" => "launch",
               "limit" => 5
             })

    assert %{"entry_pages" => [%{"path" => "/", "visits" => 5}], "conversions" => nil} = result
    assert result["untrusted"] =~ "untrusted"
    assert GetWebJourneys.description() =~ "untrusted"
  end

  test "rejects a range out of order" do
    stub(TuistServer, :configured?, fn -> true end)

    assert {:error, message} =
             execute_tool(GetWebJourneys, %{}, %{"start_date" => "2026-12-03", "end_date" => "2026-12-02"})

    assert message =~ "in order"
  end
end
