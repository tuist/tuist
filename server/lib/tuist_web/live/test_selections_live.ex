defmodule TuistWeb.TestSelectionsLive do
  @moduledoc """
  The project's Test Selection page. The period's figures
  (`Selections.analytics/2`): the skip rate, the estimated time saved and
  the runs, the first two split into what hashing and coverage skipped when
  hashing skipped anything (an Xcode project's runs). Then the impact runs,
  one per invocation in the period, newest first (`Selections.list_runs/3`), each opening
  the Selective Testing tab of the test run that reported it
  (`TuistWeb.TestSelection.RunTab`). The environment filter, CI by default
  as local runs select too, applies to both.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.EmptyCardSection
  import TuistWeb.Components.Skeleton
  import TuistWeb.Coverage.Components, only: [coverage_empty: 1, short_sha: 1]
  import TuistWeb.Helpers.TestLabels
  import TuistWeb.TestSelection.Components

  alias Tuist.FeatureFlags
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.Tests.Selections
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.TestRunLive
  alias TuistWeb.Utilities.Query

  @widgets ~w(skip_rate time_saved runs)

  def mount(_params, _session, %{assigns: %{selected_project: project, selected_account: account}} = socket) do
    if !enabled?(account, project) do
      raise NotFoundError, dgettext("dashboard_tests", "Test selection is not enabled for this project.")
    end

    {:ok,
     socket
     |> assign(:head_title, "#{dgettext("dashboard_tests", "Test Selection")} · #{account.name}/#{project.name} · Tuist")
     |> assign(OpenGraph.og_image_assigns("tests"))}
  end

  def handle_params(_params, uri, %{assigns: %{selected_project: project}} = socket) do
    params = Query.query_params(uri)
    uri = URI.new!("?" <> URI.encode_query(params))
    %{preset: preset, period: period} = DatePicker.date_picker_params(params, "analytics")
    environment = params["analytics-environment"] || "ci"
    is_ci = ci_filter(environment)

    {:noreply,
     socket
     |> assign(:uri, uri)
     |> assign(:analytics_preset, preset)
     |> assign(:analytics_period, period)
     |> assign(:analytics_trend_label, trend_label(preset))
     |> assign(:analytics_environment, environment)
     |> assign(:analytics_environment_label, environment_label(environment))
     |> assign(:selected_widget, selected_widget(params["analytics-selected-widget"]))
     |> assign_runs(period, is_ci, params)
     |> assign_async(:analytics, fn -> {:ok, %{analytics: Selections.analytics(project.id, period, is_ci: is_ci)}} end)}
  end

  defp assign_runs(%{assigns: %{selected_project: project}} = socket, period, is_ci, params) do
    search = params["search"] || ""

    {rows, meta} =
      Selections.list_runs(project.id, period, search: search, is_ci: is_ci, page: parse_page(params["page"]))

    socket
    |> assign(:search, search)
    |> assign(:runs, rows)
    |> assign(:runs_meta, meta)
  end

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query =
      if preset == "custom" do
        socket.assigns.uri.query
        |> Query.put("analytics-date-range", "custom")
        |> Query.put("analytics-start-date", start_date)
        |> Query.put("analytics-end-date", end_date)
      else
        Query.put(socket.assigns.uri.query, "analytics-date-range", preset)
      end

    {:noreply, push_patch(socket, to: path(socket) <> "?" <> query)}
  end

  def handle_event("select_widget", %{"widget" => widget}, socket) do
    widget = selected_widget(widget)
    query = Query.put(socket.assigns.uri.query, "analytics-selected-widget", widget)

    {:noreply,
     socket
     |> assign(:selected_widget, widget)
     |> assign(:uri, URI.new!("?" <> query))
     |> push_event("replace-url", %{url: "?" <> query})}
  end

  def handle_event("search-runs", %{"search" => search}, socket) do
    query = socket.assigns.uri.query |> Query.put("search", search) |> Query.drop("page")
    {:noreply, push_patch(socket, to: path(socket) <> "?" <> query, replace: true)}
  end

  @doc """
  Whether the project gets the page and its sidebar item: its build system
  selects (`BuildSystem.selects?/1`), behind `FeatureFlags.test_impact_analysis_enabled?/2`.
  """
  def enabled?(account, project),
    do: BuildSystem.selects?(project.build_system) and FeatureFlags.test_impact_analysis_enabled?(account, project)

  defp path(%{assigns: %{selected_account: account, selected_project: project}}),
    do: "/#{account.name}/#{project.name}/tests/test-selection"

  @doc """
  An impact run opens the tab that shows it on the test run that reported
  it, whose back button leads back here; one no test run reported has
  nowhere to go and stays on this page.
  """
  def run_href(%{selected_account: account, selected_project: project} = assigns, %{test_run_id: test_run_id})
      when not is_nil(test_run_id),
      do: TestRunLive.href(account, project, test_run_id, assigns.current_path_and_query, tab: "test-optimizations")

  def run_href(%{uri: uri} = assigns, _run), do: "#{path_from_assigns(assigns)}?#{uri.query}"

  defp path_from_assigns(%{selected_account: account, selected_project: project}),
    do: "/#{account.name}/#{project.name}/tests/test-selection"

  @doc """
  What an impact run ran: for Xcode its test plan, or else its scheme; for
  other build systems the command the Test Runs page names its run by
  (`TestLabels.test_run_label/2`).
  """
  def run_scope(%{build_system: :xcode}, %{build_context: context}) do
    Enum.find_value(~w(test_plan scheme), "", &if(Map.get(context, &1, "") != "", do: Map.get(context, &1)))
  end

  def run_scope(project, %{build_context: context}), do: test_run_label(project, Map.get(context, "scheme"))

  @doc false
  def chart_series("runs", analytics) do
    [line_series(dgettext("dashboard_tests", "Selection runs"), "var:noora-chart-p90", analytics.dates, analytics.runs)]
  end

  # The skip rate and the time saved per period as bars, stacked by what
  # skipped the tests when hashing skipped any, so coverage's share reads
  # apart from what hashing alone would have saved.
  def chart_series("time_saved", analytics) do
    split_series(analytics, dgettext("dashboard_tests", "Est. time saved"), :time_saved)
  end

  def chart_series(_widget, analytics) do
    split_series(analytics, dgettext("dashboard_tests", "Skip rate"), :skip_rate)
  end

  defp split_series(%{split?: true} = analytics, _name, key) do
    [
      bar_series(
        dgettext("dashboard_tests", "Skipped by coverage"),
        "var:noora-chart-primary",
        analytics.dates,
        Map.fetch!(analytics, :"coverage_#{key}")
      ),
      bar_series(
        dgettext("dashboard_tests", "Skipped by module hash"),
        "var:noora-chart-secondary",
        analytics.dates,
        Map.fetch!(analytics, :"module_hash_#{key}")
      )
    ]
  end

  defp split_series(analytics, name, key) do
    [bar_series(name, "var:noora-chart-primary", analytics.dates, Map.fetch!(analytics, key))]
  end

  defp line_series(name, color, dates, values) do
    %{
      name: name,
      color: color,
      type: "line",
      smooth: 0.1,
      symbol: "none",
      data: dates |> Enum.zip(values) |> Enum.map(&Tuple.to_list/1)
    }
  end

  defp bar_series(name, color, dates, values) do
    %{
      name: name,
      color: color,
      type: "bar",
      stack: "reasons",
      barMaxWidth: 12,
      data: dates |> Enum.zip(values) |> Enum.map(&Tuple.to_list/1)
    }
  end

  @doc """
  The skip rate widget's description, with the period's rate split into what
  coverage and module hashing skipped when the chart splits it.
  """
  def skip_rate_description(analytics) do
    description =
      dgettext(
        "dashboard_tests",
        "The share of the tests in scope the period's selection runs skipped, pooled across runs."
      )

    split_description(description, analytics, &"#{&1.coverage_skip_rate}%", &"#{&1.module_hash_skip_rate}%")
  end

  @doc """
  The time saved widget's description, with the period's time split into
  what coverage and module hashing skipped when the chart splits it.
  """
  def time_saved_description(analytics) do
    description =
      dgettext(
        "dashboard_tests",
        "The time the tests the period's selection runs skipped took at their baseline, summed one after another. Shards and parallel execution make the wall-clock saving smaller."
      )

    split_description(
      description,
      analytics,
      &format_duration(&1.coverage_time_saved),
      &format_duration(&1.module_hash_time_saved)
    )
  end

  defp split_description(description, %{split?: true, totals: totals}, coverage, module_hash) do
    description <>
      " " <>
      dgettext("dashboard_tests", "Skipped by coverage: %{coverage}. Skipped by module hash: %{module_hash}.",
        coverage: coverage.(totals),
        module_hash: module_hash.(totals)
      )
  end

  defp split_description(description, _analytics, _coverage, _module_hash), do: description

  @doc false
  def empty_chart?(analytics), do: analytics.totals.runs == 0

  @doc false
  def format_duration(duration), do: DateFormatter.format_duration_from_milliseconds(duration)

  defp parse_page(page) do
    case Integer.parse(page || "") do
      {page, ""} when page > 0 -> page
      _ -> 1
    end
  end

  defp ci_filter("ci"), do: true
  defp ci_filter("local"), do: false
  defp ci_filter(_environment), do: nil

  defp environment_label("ci"), do: dgettext("dashboard_tests", "CI")
  defp environment_label("local"), do: dgettext("dashboard_tests", "Local")
  defp environment_label(_environment), do: dgettext("dashboard_tests", "Any")

  defp selected_widget(widget) when widget in @widgets, do: widget
  defp selected_widget(_widget), do: "skip_rate"

  defp trend_label("last-24-hours"), do: dgettext("dashboard_tests", "since yesterday")
  defp trend_label("last-7-days"), do: dgettext("dashboard_tests", "since last week")
  defp trend_label("last-12-months"), do: dgettext("dashboard_tests", "since last year")
  defp trend_label("custom"), do: dgettext("dashboard_tests", "since last period")
  defp trend_label(preset) when preset in [nil, "last-30-days"], do: dgettext("dashboard_tests", "since last month")
  defp trend_label(_), do: dgettext("dashboard_tests", "since last period")
end
