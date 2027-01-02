defmodule TuistWeb.TestCaseLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.Helpers.FailureMessage
  import TuistWeb.Helpers.TestLabels
  import TuistWeb.Helpers.VCSLinks
  import TuistWeb.PercentileDropdownWidget
  import TuistWeb.Runs.RanByBadge

  alias Noora.Filter
  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.TestRunLive
  alias TuistWeb.Utilities.Query

  @table_page_size 20

  # The overview's history sits in its own column beside the widgets and the
  # chart, and runs as deep as they do. Anything past that is a tab away.
  @overview_history_page_size 6

  def mount(
        %{"test_case_id" => test_case_id} = _params,
        _session,
        %{assigns: %{selected_project: project, selected_account: account}} = socket
      ) do
    project = Tuist.Repo.preload(project, vcs_connection: :github_app_installation)

    test_case_detail =
      case Tests.get_test_case_by_id(test_case_id) do
        {:ok, test_case} -> test_case
        {:error, :not_found} -> raise NotFoundError, dgettext("dashboard_tests", "Test case not found.")
      end

    # Verify project ownership
    if test_case_detail.project_id != project.id do
      raise NotFoundError, dgettext("dashboard_tests", "Test case not found.")
    end

    slug = "#{account.name}/#{project.name}"

    if connected?(socket) do
      Tuist.PubSub.subscribe("#{account.name}/#{project.name}")
      Tuist.PubSub.subscribe(Tests.test_case_topic(test_case_id))
    end

    socket =
      socket
      |> assign(:selected_project, project)
      |> assign(:test_case_id, test_case_id)
      |> assign(:test_case_detail, test_case_detail)
      |> assign(:head_title, "#{test_case_detail.name} · #{slug} · Tuist")
      |> assign(
        OpenGraph.project_image_assigns(project,
          title: test_case_detail.name,
          subtitle:
            Enum.join(Enum.reject([test_case_detail.module_name, test_case_detail.suite_name], &(&1 in [nil, ""])), " · "),
          badge: test_case_detail.last_status |> to_string() |> String.capitalize()
        )
      )
      |> assign(:available_filters, define_filters(project))
      |> assign(:can_update_test_case, can_update_test_case?(socket.assigns[:current_user], project))
      |> assign_failure_onset()

    {:ok, socket}
  end

  defp assign_failure_onset(%{assigns: %{selected_project: project, test_case_id: test_case_id}} = socket) do
    assign_async(socket, :failure_onset, fn ->
      {:ok, %{failure_onset: Tests.failure_onset(project, test_case_id)}}
    end)
  end

  defp can_update_test_case?(current_user, project) do
    Authorization.authorize(:test_update, current_user, project) == :ok
  end

  # Reading a test case and changing its state are different permissions: a
  # read-only viewer reaches this page but must not quarantine anything.
  #
  # The permission is resolved again here rather than read off the assign the
  # mount computed. A socket outlives the role that opened it, so a member
  # demoted to viewer while the page is open would otherwise keep writing until
  # they reload.
  defp authorize_test_case_update!(%{assigns: %{current_user: current_user, selected_project: project}}) do
    if can_update_test_case?(current_user, project) do
      :ok
    else
      raise UnauthorizedError, dgettext("dashboard_tests", "You are not authorized to update this test case.")
    end
  end

  defp authorize_test_case_update!(_socket) do
    raise UnauthorizedError, dgettext("dashboard_tests", "You are not authorized to update this test case.")
  end

  # Renders a failure message span without whitespace around the content.
  # Using ~H[] on a single line prevents the HEEx formatter from splitting
  # the tag across lines, which would introduce visible leading whitespace.
  attr :failure, :map, required: true
  attr :context, :map, required: true

  defp failure_message_span(assigns) do
    ~H[<span data-part="repetition-failure">{format_failure_message(@failure, @context)}</span>]
  end

  attr :id, :string, required: true
  attr :part, :string, required: true
  attr :time, :any, required: true
  attr :timezone, :any, default: nil

  defp relative_time_with_tooltip(assigns) do
    ~H"""
    <div data-part={@part}>
      <.tooltip id={@id} title={DateFormatter.format_with_timezone_short(@time, @timezone)}>
        <:trigger :let={attrs}>
          <span {attrs}>{Timex.from_now(@time)}</span>
        </:trigger>
      </.tooltip>
    </div>
    """
  end

  attr :onset, :map, required: true
  attr :project, :map, required: true
  attr :timezone, :any, default: nil

  defp failure_onset_details(assigns) do
    assigns =
      assign(
        assigns,
        :compare_url,
        assigns.onset.outcome == :started &&
          compare_url(assigns.project, assigns.onset.last_pass.git_commit_sha, assigns.onset.first_failure.git_commit_sha)
      )

    ~H"""
    <div data-part="headline" data-outcome={@onset.outcome}>
      <span data-part="title">{onset_title(@onset)}</span>
    </div>
    <span :if={@onset.outcome != :started} data-part="summary">{onset_summary(@onset)}</span>
    <div data-part="steps">
      <.onset_step
        :for={{label, run} <- onset_steps(@onset)}
        label={label}
        run={run}
        project={@project}
        timezone={@timezone}
      />
    </div>
    <.link_button
      :if={@compare_url}
      href={@compare_url}
      label={dgettext("dashboard_tests", "View changes between these commits")}
      variant="primary"
      size="medium"
      underline
      target="_blank"
      rel="noopener noreferrer"
    />
    """
  end

  attr :label, :string, required: true
  attr :run, :map, required: true
  attr :project, :map, required: true
  attr :timezone, :any, default: nil

  defp onset_step(assigns) do
    ~H"""
    <span data-part="step" data-status={@run.status}>
      <span data-part="step-label">{@label}</span>
      <.commit_link
        project={@project}
        commit_sha={@run.git_commit_sha}
        fallback={dgettext("dashboard_tests", "Unknown commit")}
        data-part="step-commit"
      />
      <.link
        navigate={~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@run.id}"}
        title={DateFormatter.format_with_timezone_short(@run.ran_at, @timezone)}
        data-part="step-run"
      >
        {DateFormatter.from_now(@run.ran_at)}
      </.link>
    </span>
    """
  end

  # Steps read oldest first. An inconsistent result names one commit's pass and
  # failure.
  defp onset_steps(%{outcome: outcome} = onset) do
    core =
      case outcome do
        :started ->
          [
            {dgettext("dashboard_tests", "Last passed"), onset.last_pass},
            {dgettext("dashboard_tests", "First failed"), onset.first_failure}
          ]

        :no_earlier_pass ->
          [{dgettext("dashboard_tests", "Oldest failure checked"), onset.first_failure}]

        :inconsistent ->
          [
            {dgettext("dashboard_tests", "Passed"), onset.last_pass},
            {dgettext("dashboard_tests", "Failed"), onset.first_failure}
          ]
      end

    (core ++ [{dgettext("dashboard_tests", "Latest failure"), onset.latest}])
    |> Enum.uniq_by(fn {_label, run} -> run.id end)
    |> Enum.sort_by(fn {_label, run} -> run.ran_at end, NaiveDateTime)
  end

  defp onset_title(%{outcome: :started, branch: branch, first_failure: run}),
    do:
      dgettext("dashboard_tests", "Started %{time} on %{branch}",
        branch: branch,
        time: DateFormatter.from_now(run.ran_at)
      )

  defp onset_title(%{outcome: :no_earlier_pass, branch: branch}),
    do: dgettext("dashboard_tests", "Before the oldest run checked on %{branch}", branch: branch)

  defp onset_title(%{outcome: :inconsistent, branch: branch}),
    do: dgettext("dashboard_tests", "Unclear on %{branch}, it may be flaky", branch: branch)

  defp onset_summary(%{outcome: :no_earlier_pass, compared_runs: count}),
    do:
      dngettext("dashboard_tests", "It failed in the only run checked.", "It failed in all %{count} runs checked.", count)

  defp onset_summary(%{outcome: :inconsistent, flaky_commit: sha}),
    do: dgettext("dashboard_tests", "It passed and failed on the same commit (%{sha}).", sha: String.slice(sha, 0, 7))

  defp period_seconds(start_datetime, end_datetime) do
    DateTime.diff(end_datetime, start_datetime, :second)
  end

  defp analytics_trend_label("last-24-hours"), do: dgettext("dashboard_tests", "since yesterday")
  defp analytics_trend_label("last-7-days"), do: dgettext("dashboard_tests", "since last week")
  defp analytics_trend_label("last-12-months"), do: dgettext("dashboard_tests", "since last year")
  defp analytics_trend_label("custom"), do: dgettext("dashboard_tests", "since last period")

  defp analytics_trend_label(preset) when preset in [nil, "last-30-days"],
    do: dgettext("dashboard_tests", "since last month")

  defp analytics_trend_label(_), do: dgettext("dashboard_tests", "since last period")

  # The flakiness rate is the analytics' own flaky count over its own total, so
  # the widget and its trend read one pass over one set of runs.
  defp flakiness_rate(%{total_count: 0}), do: 0.0

  defp flakiness_rate(%{flaky_count: flaky_count, total_count: total_count}) do
    Float.round(flaky_count / total_count * 100, 1)
  end

  # A run can be failed and flaky and quarantined at once, and the bar files it
  # under one of those. The widget counts the same way, so selecting Failed
  # cannot report runs the chart draws in another segment.
  defp runs_count(analytics, "failed"), do: analytics.outcome_counts.failed
  defp runs_count(analytics, "flaky"), do: analytics.outcome_counts.flaky
  defp runs_count(analytics, _total), do: analytics.total_count

  defp duration(analytics, "p99"), do: analytics.p99_duration
  defp duration(analytics, "p90"), do: analytics.p90_duration
  defp duration(analytics, "p50"), do: analytics.p50_duration
  defp duration(analytics, _avg), do: analytics.avg_duration

  # `Analytics.trend/1` reports 0.0 when either side is zero, which on this page
  # would tell a test case that only started running this week that nothing
  # changed since last week. A window with no runs is not a baseline, so the
  # widget shows no badge rather than a change of nothing.
  defp trend(%{total_count: 0}, _previous, _current), do: nil

  defp trend(_previous_analytics, previous, current) do
    Analytics.trend(previous_value: previous, current_value: current)
  end

  # A period the test case never ran in has a chart's worth of empty buckets and
  # nothing to draw, so the card offers an empty state instead of a flat line.
  defp charted?(%{run_counts: run_counts}), do: Enum.any?(run_counts, &(&1 > 0))

  # The line spans the buckets a test case did not run in (`connectNulls` on the
  # series) rather than breaking over them, so a test case that runs weekly reads
  # as a trend instead of as scattered marks. What it spans is drawn, not
  # measured, so every measured bucket carries a symbol and the stretches between
  # them are visibly interpolation. A series that measured every bucket has
  # nothing to disambiguate and stays bare.
  defp chart_points(dates, values) do
    Enum.zip_with([dates, values, symbol_sizes(values)], fn [date, value, symbol_size] ->
      %{value: [date, value], symbolSize: symbol_size}
    end)
  end

  defp symbol_sizes(values) do
    if Enum.any?(values, &is_nil/1) do
      Enum.map(values, fn
        nil -> 0
        _measured -> 6
      end)
    else
      Enum.map(values, fn _value -> 0 end)
    end
  end

  # Rates are bounded, so their axis is pinned to 0-100 rather than scaled to the
  # data: a test that sat between 98% and 100% all month should read as flat, not
  # as a cliff.
  defp selected_chart("flakiness_rate", series) do
    %{
      values: series.flakiness_rates,
      name: dgettext("dashboard_tests", "Flakiness rate"),
      color: "var:noora-chart-flaky",
      formatter: "{value}%",
      y_axis: %{max: 100}
    }
  end

  defp selected_chart(_reliability, series) do
    %{
      values: series.reliability_rates,
      name: dgettext("dashboard_tests", "Test reliability"),
      color: "var:noora-chart-tertiary",
      formatter: "{value}%",
      y_axis: %{max: 100}
    }
  end

  # One bar per bucket, split by how those runs came out. The segments are
  # mutually exclusive and sum to the run count, so the bar's height is the
  # number the widget above it shows. A segment that is zero across the whole
  # window is dropped rather than drawn: an empty "Quarantined" entry in the
  # legend of a test that was never quarantined is noise.
  #
  # The corner radius caps the bar, not each segment of it, so it goes on the
  # topmost segment that actually has runs in that bucket. Which segment that is
  # varies bar to bar: a day with no flaky runs is capped by its failures.
  defp run_segments(series) do
    segments =
      series
      |> run_outcomes()
      |> Enum.filter(&Enum.any?(&1.data, fn count -> count > 0 end))

    caps =
      segments
      |> Enum.map(& &1.data)
      |> Enum.zip_with(fn counts ->
        counts
        |> Enum.with_index()
        |> Enum.filter(fn {count, _index} -> count > 0 end)
        |> List.last()
        |> case do
          nil -> nil
          {_count, index} -> index
        end
      end)

    segments
    |> Enum.with_index()
    |> Enum.map(fn {segment, index} ->
      data =
        segment.data
        |> Enum.zip(caps)
        |> Enum.map(fn
          {count, ^index} -> %{value: count, itemStyle: %{borderRadius: [2, 2, 0, 0]}}
          {count, _cap} -> count
        end)

      %{segment | data: data}
    end)
  end

  defp run_outcomes(series) do
    [
      %{
        data: series.successful_counts,
        name: dgettext("dashboard_tests", "Successful"),
        color: "var:noora-chart-tertiary"
      },
      %{
        data: series.failed_counts,
        name: dgettext("dashboard_tests", "Failed"),
        color: "var:noora-chart-destructive"
      },
      %{
        data: series.flaky_counts,
        name: dgettext("dashboard_tests", "Flaky"),
        color: "var:noora-chart-flaky"
      },
      %{
        data: series.quarantined_counts,
        name: dgettext("dashboard_tests", "Quarantined"),
        color: "var:noora-chart-quaternary"
      },
      %{
        data: series.skipped_counts,
        name: dgettext("dashboard_tests", "Skipped"),
        color: "var:noora-chart-legend-secondary"
      }
    ]
  end

  defp define_filters(project) do
    filters = [
      %Filter.Filter{
        id: "status",
        field: "status",
        display_name: dgettext("dashboard_tests", "Status"),
        searchable: false,
        type: :option,
        options: ["success", "failure", "skipped"],
        options_display_names: %{
          "success" => dgettext("dashboard_tests", "Passed"),
          "failure" => dgettext("dashboard_tests", "Failed"),
          "skipped" => dgettext("dashboard_tests", "Skipped")
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "duration",
        field: "duration",
        display_name: dgettext("dashboard_tests", "Duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "claimed_actor_id",
        field: :claimed_actor_id,
        display_name: dgettext("dashboard_tests", "Reported name"),
        placeholder: dgettext("dashboard_tests", "Enter reported name"),
        type: :text,
        operator: :==,
        value: ""
      },
      %Filter.Filter{
        id: "git_branch",
        field: :git_branch,
        display_name: dgettext("dashboard_tests", "Branch"),
        placeholder: dgettext("dashboard_tests", "Enter branch"),
        type: :text,
        operator: :=~,
        value: ""
      }
    ]

    if Accounts.organization?(project.account) do
      {:ok, organization} = Accounts.get_organization_by_id(project.account.organization_id)

      users = Accounts.get_organization_members(organization)

      filters ++
        [
          %Filter.Filter{
            id: "ran_by",
            field: :ran_by,
            display_name: dgettext("dashboard_tests", "Ran by"),
            type: :option,
            searchable: true,
            options: [:ci] ++ Enum.map(users, &Tuist.ReportActor.filter_key/1),
            options_display_names:
              Map.merge(
                %{ci: dgettext("dashboard_tests", "CI")},
                Map.new(users, &{Tuist.ReportActor.filter_key(&1), Accounts.member_reference(&1)})
              ),
            operator: :==,
            value: nil
          }
        ]
    else
      filters
    end
  end

  def handle_params(_params, uri, socket) do
    params = Query.query_params(uri)
    uri = URI.new!("?" <> URI.encode_query(params))
    selected_tab = params["tab"] || "overview"

    socket =
      socket
      |> assign(:uri, uri)
      |> assign(:selected_tab, selected_tab)
      |> assign_analytics(params)
      |> assign_test_case_runs(params)
      |> assign_history_tab(selected_tab)
      |> assign_overview_history()

    {:noreply, socket}
  end

  defp assign_history_tab(socket, "history") do
    test_case_id = socket.assigns.test_case_id
    page = 1

    {events, meta} = Tests.list_test_case_events(test_case_id, %{page: page, page_size: 20})

    socket
    |> assign(:history_events, events)
    |> assign(:history_meta, meta)
    |> assign(:history_page, page)
  end

  defp assign_history_tab(socket, _other_tab) do
    socket
    |> assign(:history_events, [])
    |> assign(:history_meta, %Flop.Meta{
      total_count: 0,
      total_pages: 0,
      current_page: 1,
      page_size: 20,
      has_next_page?: false
    })
    |> assign(:history_page, 1)
  end

  defp assign_overview_history(socket) do
    test_case_id = socket.assigns.test_case_id

    {events, meta} =
      Tests.list_test_case_events(test_case_id, %{page: 1, page_size: @overview_history_page_size})

    has_more = meta.total_count > @overview_history_page_size

    socket
    |> assign(:overview_history_events, events)
    |> assign(:overview_history_has_more, has_more)
  end

  defp refresh_history_events(%{assigns: %{selected_tab: "history", test_case_id: test_case_id}} = socket) do
    {events, meta} = Tests.list_test_case_events(test_case_id, %{page: 1, page_size: 20})

    socket
    |> assign(:history_events, events)
    |> assign(:history_meta, meta)
    |> assign(:history_page, 1)
    |> assign_overview_history()
  end

  defp refresh_history_events(socket) do
    assign_overview_history(socket)
  end

  def handle_event(
        "search-test-case-runs",
        %{"search" => search},
        %{assigns: %{selected_account: account, selected_project: project, test_case_id: test_case_id, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{account.name}/#{project.name}/tests/test-cases/#{test_case_id}?#{uri.query |> Query.put("search", search) |> Query.drop("page")}"
      )

    {:noreply, socket}
  end

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        %{assigns: %{selected_account: account, selected_project: project, test_case_id: test_case_id, uri: uri}} = socket
      ) do
    query_params =
      if preset == "custom" do
        uri.query
        |> Query.put("analytics-date-range", "custom")
        |> Query.put("analytics-start-date", start_date)
        |> Query.put("analytics-end-date", end_date)
      else
        Query.put(uri.query, "analytics-date-range", preset)
      end

    {:noreply,
     push_patch(socket,
       to: "/#{account.name}/#{project.name}/tests/test-cases/#{test_case_id}?#{query_params}"
     )}
  end

  def handle_event(
        "add_filter",
        %{"value" => filter_id},
        %{assigns: %{selected_account: account, selected_project: project, test_case_id: test_case_id}} = socket
      ) do
    updated_params = Filter.Operations.add_filter_to_query(filter_id, socket)

    {:noreply,
     socket
     |> push_patch(to: ~p"/#{account.name}/#{project.name}/tests/test-cases/#{test_case_id}?#{updated_params}")
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event(
        "update_filter",
        params,
        %{assigns: %{selected_account: account, selected_project: project, test_case_id: test_case_id}} = socket
      ) do
    updated_query_params = Filter.Operations.update_filters_in_query(params, socket)

    {:noreply,
     socket
     |> push_patch(to: ~p"/#{account.name}/#{project.name}/tests/test-cases/#{test_case_id}?#{updated_query_params}")
     |> push_event("close-dropdown", %{all: true})
     |> push_event("close-popover", %{all: true})}
  end

  def handle_event(
        "unmark-as-flaky",
        _params,
        %{assigns: %{test_case_id: test_case_id, test_case_detail: test_case_detail, current_user: current_user}} = socket
      ) do
    :ok = authorize_test_case_update!(socket)

    {:ok, updated_test_case} =
      Tests.update_test_case(
        test_case_id,
        %{is_flaky: false},
        actor_id: current_user.account && current_user.account.id,
        actor_user_id: current_user.id
      )

    {:noreply,
     socket
     |> assign(:test_case_detail, %{test_case_detail | is_flaky: updated_test_case.is_flaky})
     |> refresh_history_events()}
  end

  def handle_event(
        "mark-as-flaky",
        _params,
        %{assigns: %{test_case_id: test_case_id, test_case_detail: test_case_detail, current_user: current_user}} = socket
      ) do
    :ok = authorize_test_case_update!(socket)

    {:ok, updated_test_case} =
      Tests.update_test_case(
        test_case_id,
        %{is_flaky: true},
        actor_id: current_user.account && current_user.account.id,
        actor_user_id: current_user.id
      )

    test_case_detail = Map.merge(test_case_detail, Map.take(updated_test_case, [:is_flaky, :state]))

    {:noreply,
     socket
     |> assign(:test_case_detail, test_case_detail)
     |> refresh_history_events()}
  end

  def handle_event(
        "set-state",
        %{"data" => new_state},
        %{assigns: %{test_case_id: test_case_id, test_case_detail: test_case_detail, current_user: current_user}} = socket
      )
      when new_state in ["enabled", "muted", "skipped"] do
    :ok = authorize_test_case_update!(socket)

    {:ok, updated_test_case} =
      Tests.update_test_case(
        test_case_id,
        %{state: new_state},
        actor_id: current_user.account && current_user.account.id,
        actor_user_id: current_user.id
      )

    test_case_detail =
      Map.merge(test_case_detail, Map.take(updated_test_case, [:state]))

    {:noreply,
     socket
     |> assign(:test_case_detail, test_case_detail)
     |> refresh_history_events()}
  end

  def handle_event(
        "load-more-history",
        _params,
        %{assigns: %{test_case_id: test_case_id, history_page: current_page, history_events: current_events}} = socket
      ) do
    next_page = current_page + 1
    {new_events, meta} = Tests.list_test_case_events(test_case_id, %{page: next_page, page_size: 20})

    {:noreply,
     socket
     |> assign(:history_events, current_events ++ new_events)
     |> assign(:history_meta, meta)
     |> assign(:history_page, next_page)}
  end

  def handle_event("select_widget", %{"widget" => widget}, socket) do
    query = Query.put(socket.assigns.uri.query, "analytics-selected-widget", widget)

    {:noreply,
     socket
     |> assign(:analytics_selected_widget, widget)
     |> assign(:uri, URI.new!("?" <> query))
     |> push_event("replace-url", %{url: "?" <> query})}
  end

  # The bar already draws every outcome, so this only picks which of them the
  # widget counts, and the URL so the choice survives a reload.
  def handle_event("select_runs_type", %{"type" => type}, socket) when type in ["total", "failed", "flaky"] do
    query =
      socket.assigns.uri.query
      |> Query.put("runs-type", type)
      |> Query.put("analytics-selected-widget", "test_case_runs")

    {:noreply,
     socket
     |> assign(:selected_runs_type, type)
     |> assign(:analytics_selected_widget, "test_case_runs")
     |> assign(:uri, URI.new!("?" <> query))
     |> push_event("replace-url", %{url: "?" <> query})}
  end

  # Every series is already loaded, so both of these only change which one the
  # card draws, plus the URL so the choice survives a reload. Picking a
  # statistic also selects the duration chart: choosing p90 while looking at the
  # run count would otherwise change a number off screen.
  def handle_event("select_duration_type", %{"type" => type}, socket) do
    query =
      socket.assigns.uri.query
      |> Query.put("duration-type", type)
      |> Query.put("analytics-selected-widget", "duration")

    {:noreply,
     socket
     |> assign(:selected_duration_type, type)
     |> assign(:analytics_selected_widget, "duration")
     |> assign(:uri, URI.new!("?" <> query))
     |> push_event("replace-url", %{url: "?" <> query})}
  end

  def handle_info({:test_created, %{name: "test"}}, socket) do
    params = URI.decode_query(socket.assigns.uri.query)

    socket =
      socket
      |> assign_analytics(params)
      |> assign_test_case_runs(params)
      |> assign_failure_onset()

    {:noreply, socket}
  end

  def handle_info(
        {:test_case_updated, %{id: id} = payload},
        %{assigns: %{test_case_id: test_case_id, test_case_detail: test_case_detail}} = socket
      )
      when id == test_case_id do
    # Reflect server-pushed state changes (e.g. from an automation acting on
    # this test case) without waiting for a refresh.
    {:noreply,
     socket
     |> assign(:test_case_detail, %{test_case_detail | is_flaky: payload.is_flaky, state: payload.state})
     |> refresh_history_events()}
  end

  def handle_info(_event, socket) do
    {:noreply, socket}
  end

  defp assign_analytics(%{assigns: %{selected_project: project, test_case_id: test_case_id}} = socket, params) do
    %{preset: preset, period: {start_datetime, end_datetime} = period} =
      DatePicker.date_picker_params(params, "analytics")

    # Relative presets run up to now, so they take no upper bound: the picker
    # truncates now down to the second, which would drop runs ingested during it.
    opts =
      if preset == "custom" do
        [start_datetime: start_datetime, end_datetime: end_datetime]
      else
        [start_datetime: start_datetime]
      end

    # The window before this one, of the same length, is what every trend on the
    # card compares against. A relative preset runs up to now, so its length is
    # measured to now rather than to the bound it does not carry.
    #
    # It ends a microsecond before the current window opens, not on the same
    # instant: `ran_at` is a DateTime64(6) and the period filter is inclusive at
    # both ends, so sharing the boundary would count a run landing exactly on it
    # in both windows and flatten every trend it touches.
    previous_opts = [
      start_datetime: DateTime.add(start_datetime, -period_seconds(start_datetime, end_datetime), :second),
      end_datetime: DateTime.add(start_datetime, -1, :microsecond)
    ]

    socket
    |> assign(:analytics_preset, preset)
    |> assign(:analytics_period, period)
    |> assign(:selected_duration_type, params["duration-type"] || "avg")
    |> assign(:analytics_selected_widget, params["analytics-selected-widget"] || "test_case_runs")
    |> assign(:selected_runs_type, params["runs-type"] || "total")
    |> assign(:analytics_trend_label, analytics_trend_label(preset))
    |> assign_async([:reliability, :previous_reliability], fn ->
      {:ok,
       %{
         reliability: Analytics.test_case_reliability_by_id(project.id, test_case_id, project.default_branch, opts),
         previous_reliability:
           Analytics.test_case_reliability_by_id(
             project.id,
             test_case_id,
             project.default_branch,
             previous_opts
           )
       }}
    end)
    |> assign_async([:analytics, :previous_analytics], fn ->
      {:ok,
       %{
         analytics: Analytics.test_case_analytics_by_id(project.id, test_case_id, opts),
         previous_analytics: Analytics.test_case_analytics_by_id(project.id, test_case_id, previous_opts)
       }}
    end)
    |> assign_async(:series, fn ->
      run_series = Analytics.test_case_run_series_by_id(project.id, test_case_id, opts)

      {:ok,
       %{
         series:
           Map.merge(run_series, %{
             reliability_rates:
               Analytics.test_case_reliability_series_by_id(
                 project.id,
                 test_case_id,
                 project.default_branch,
                 opts
               ).values,
             duration: Analytics.test_case_duration_series_by_id(project.id, test_case_id, opts)
           })
       }}
    end)
    |> assign_async([:flaky_runs_grouped, :flaky_runs_meta], fn ->
      {flaky_runs_grouped, flaky_runs_meta} = Tests.list_flaky_runs_for_test_case(project.id, test_case_id)

      {:ok, %{flaky_runs_grouped: flaky_runs_grouped, flaky_runs_meta: flaky_runs_meta}}
    end)
  end

  defp assign_test_case_runs(
         %{assigns: %{selected_project: project, test_case_id: test_case_id, available_filters: available_filters}} =
           socket,
         params
       ) do
    page = parse_page(params["page"])
    search = params["search"] || ""
    sort_by = params["sort_by"] || "ran_at"
    sort_order = params["sort_order"] || "desc"

    filters = TuistWeb.RunFilters.decode(params, available_filters)
    flop_filters = build_flop_filters(filters, search)

    order_directions = [if(sort_order == "asc", do: :asc, else: :desc)]
    order_by = [String.to_existing_atom(sort_by)]

    {test_case_runs, meta} =
      Tests.list_test_case_runs(%{
        page: page,
        page_size: @table_page_size,
        filters: [
          %{field: :project_id, op: :==, value: project.id},
          %{field: :test_case_id, op: :==, value: test_case_id} | flop_filters
        ],
        order_by: order_by,
        order_directions: order_directions
      })

    socket
    |> assign(:test_case_runs, test_case_runs)
    |> assign(:test_case_runs_meta, meta)
    |> assign(:test_case_runs_page, page)
    |> assign(:test_case_runs_search, search)
    |> assign(:test_case_runs_sort_by, sort_by)
    |> assign(:test_case_runs_sort_order, sort_order)
    |> assign(:active_filters, filters)
  end

  defp build_flop_filters(filters, search) do
    base_filters =
      Enum.flat_map(filters, fn
        %{id: "ran_by", value: :ci, operator: op} ->
          [%{field: :is_ci, op: op, value: true}]

        %{id: "ran_by", value: value, operator: :==} when not is_nil(value) ->
          [
            %{field: :is_ci, op: :==, value: false},
            Tuist.ReportActor.filter(value, :==)
          ]

        %{id: "ran_by", value: value, operator: op} when not is_nil(value) ->
          [Tuist.ReportActor.filter(value, op)]

        %{field: field, operator: op, value: value} when not is_nil(value) and value != "" ->
          [%{field: field, op: op, value: value}]

        _ ->
          []
      end)

    if search == "" do
      base_filters
    else
      base_filters ++ [%{field: :scheme, op: :ilike_and, value: search}]
    end
  end

  defp parse_page(nil), do: 1
  defp parse_page(page) when is_binary(page), do: String.to_integer(page)
  defp parse_page(page) when is_integer(page), do: page

  defp sort_by_patch(uri, sort_by) do
    "?#{uri.query |> Query.put("sort_by", sort_by) |> Query.drop("page")}"
  end

  defp toggle_sort_order("asc"), do: "desc"
  defp toggle_sort_order("desc"), do: "asc"

  defp column_sort_patch(assigns, column) do
    new_order =
      if assigns.test_case_runs_sort_by == column do
        toggle_sort_order(assigns.test_case_runs_sort_order)
      else
        "desc"
      end

    "?#{assigns.uri.query |> Query.put("sort_by", column) |> Query.put("sort_order", new_order) |> Query.drop("page")}"
  end

  defp state_label("muted"), do: dgettext("dashboard_tests", "Muted")
  defp state_label("skipped"), do: dgettext("dashboard_tests", "Skipped")
  defp state_label(_), do: dgettext("dashboard_tests", "Enabled")

  defp state_color("muted"), do: "neutral"
  defp state_color("skipped"), do: "neutral"
  defp state_color(_), do: "success"

  defp state_icon("muted"), do: "volume_3"
  defp state_icon("skipped"), do: "player_track_next"
  defp state_icon(_), do: "player_play"

  defp event_icon("first_run"), do: "info_circle"
  defp event_icon("marked_flaky"), do: "alert_triangle"
  defp event_icon("unmarked_flaky"), do: "circle_check"
  defp event_icon("muted"), do: "volume_3"
  defp event_icon("unmuted"), do: "player_play"
  defp event_icon("skipped"), do: "player_track_next"
  defp event_icon("unskipped"), do: "player_play"
  defp event_icon(_), do: "info_circle"

  defp event_color("first_run"), do: "primary"
  defp event_color("marked_flaky"), do: "warning"
  defp event_color("unmarked_flaky"), do: "success"
  defp event_color("muted"), do: "destructive"
  defp event_color("unmuted"), do: "information"
  defp event_color("skipped"), do: "destructive"
  defp event_color("unskipped"), do: "information"
  defp event_color(_), do: "primary"

  defp event_title("first_run"), do: dgettext("dashboard_tests", "First run of this test")
  defp event_title("marked_flaky"), do: dgettext("dashboard_tests", "Marked as flaky")
  defp event_title("unmarked_flaky"), do: dgettext("dashboard_tests", "Unmarked as flaky")
  defp event_title("muted"), do: dgettext("dashboard_tests", "Muted")
  defp event_title("unmuted"), do: dgettext("dashboard_tests", "Enabled")
  defp event_title("skipped"), do: dgettext("dashboard_tests", "Skipped")
  defp event_title("unskipped"), do: dgettext("dashboard_tests", "Enabled")
  defp event_title(_), do: dgettext("dashboard_tests", "Event")

  # Only people who can change the test see the credential: a public project's
  # page is open to anyone, and the label names tokens and branches.
  defp format_event_subtitle(%{actor: %{name: name}, credential: credential}, true) when is_binary(credential),
    do: dgettext("dashboard_tests", "By @%{name} using %{credential}", name: name, credential: credential)

  defp format_event_subtitle(event, _can_update_test_case), do: format_event_subtitle(event)

  defp format_event_subtitle(%{event_type: "first_run"}), do: nil

  defp format_event_subtitle(%{alert: %{name: name}}),
    do: dgettext("dashboard_tests", "By automation %{name}", name: name)

  defp format_event_subtitle(%{actor: nil, actor_user_id: id}) when is_integer(id),
    do: dgettext("dashboard_tests", "Manually by %{name}", name: "user:#{id}")

  defp format_event_subtitle(%{actor: nil}), do: dgettext("dashboard_tests", "Automatically by Tuist")

  defp format_event_subtitle(%{actor: actor}), do: dgettext("dashboard_tests", "Manually by @%{name}", name: actor.name)
end
