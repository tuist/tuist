defmodule TuistWeb.ChecksLive do
  @moduledoc """
  The runs of an account's checks (`Tuist.Checks`), kept current while the
  page is open.
  """
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.Components.EmptyCardSection
  import TuistWeb.Components.Skeleton
  import TuistWeb.PercentileDropdownWidget
  import TuistWeb.Widget

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Utilities.DateFormatter
  alias Tuist.VCS
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.RunnersLive
  alias TuistWeb.RunnerWorkflowsLive
  alias TuistWeb.Utilities.Query
  alias TuistWeb.Utilities.SHA

  @docs_url "https://tuist.dev/en/docs/guides/features/checks"
  @sorts ~w(started repository duration)
  @widgets ~w(runs failed duration)
  # A run with many jobs changes many times a second.
  @refresh_ms 500

  def mount(_params, _session, %{assigns: %{selected_account: account}} = socket) do
    user = Authentication.current_user(socket)

    if Authorization.authorize(:runners_read, user, account) != :ok or not Checks.available?(account),
      do: raise(NotFoundError)

    if connected?(socket), do: Tuist.PubSub.subscribe(Checks.topic(account.id))

    public_only = not Checks.logs_readable?(user, account)

    {:ok,
     assign(socket,
       head_title: "#{dgettext("dashboard_checks", "Checks")} · #{account.name} · Tuist",
       docs_url: @docs_url,
       connected: match?({:ok, _installation}, VCS.get_github_app_installation_for_account(account.id)),
       refreshing: false,
       repositories: Checks.repositories(account, public_only: public_only),
       available_filters: available_filters(),
       selected_widget: "runs",
       duration_percentile: "avg"
     )}
  end

  def handle_params(params, uri, socket) do
    sort_by = if params["sort_by"] in @sorts, do: params["sort_by"], else: "started"
    %{preset: preset, period: period} = DatePicker.date_picker_params(params, "analytics")

    {:noreply,
     socket
     |> assign(
       uri: URI.parse(uri),
       repository: if(params["repository"] in socket.assigns.repositories, do: params["repository"]),
       analytics_preset: preset,
       analytics_period: period,
       search: String.slice(params["search"] || "", 0, 200),
       active_filters: Filter.Operations.decode_filters_from_query(params, socket.assigns.available_filters),
       sort_by: sort_by,
       sort_order: if(params["sort_order"] in ["asc", "desc"], do: params["sort_order"], else: default_order(sort_by)),
       page: parse_page(params["page"])
     )
     |> assign_analytics()
     |> assign_runs()}
  end

  def handle_event("select_widget", %{"widget" => widget}, socket) when widget in @widgets,
    do: {:noreply, assign(socket, :selected_widget, widget)}

  def handle_event("select_duration_percentile", %{"type" => type}, socket),
    do: {:noreply, assign(socket, :duration_percentile, type)}

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    params = socket |> decoded_query() |> Map.drop(["analytics-start-date", "analytics-end-date"])

    params =
      if preset == "custom",
        do: Map.merge(params, %{"analytics-start-date" => start_date, "analytics-end-date" => end_date}),
        else: params

    {:noreply, push_patch(socket, to: list_path(socket, Map.put(params, "analytics-date-range", preset)))}
  end

  def handle_event("search", %{"search" => search}, socket) do
    query = socket.assigns.uri.query |> Query.put("search", search) |> Query.drop("page")
    {:noreply, push_patch(socket, to: list_path(socket, URI.decode_query(query)))}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, Map.delete(params, "page")))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, Map.delete(params, "page")))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  def handle_info({:check_run_updated, _run_id}, %{assigns: %{refreshing: false}} = socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign(socket, :refreshing, true)}
  end

  def handle_info(:refresh, socket),
    do: {:noreply, socket |> assign(:refreshing, false) |> assign_analytics() |> assign_runs()}

  def handle_info(_message, socket), do: {:noreply, socket}

  # Reads the period again, since a preset ends now and the page stays open.
  defp assign_analytics(%{assigns: %{selected_account: account, repository: repository}} = socket) do
    %{period: period} = socket |> decoded_query() |> DatePicker.date_picker_params("analytics")
    public_only = not Checks.logs_readable?(Authentication.current_user(socket), account)

    assign_async(socket, :analytics, fn ->
      {:ok, %{analytics: Checks.runs_analytics(account, period, repository: repository, public_only: public_only)}}
    end)
  end

  defp assign_runs(%{assigns: assigns} = socket) do
    {runs, has_next_page?} =
      Checks.list_runs_page(
        assigns.selected_account,
        [
          public_only: not Checks.logs_readable?(Authentication.current_user(socket), assigns.selected_account),
          page: assigns.page,
          repository: assigns.repository,
          search: assigns.search,
          sort_by: String.to_existing_atom(assigns.sort_by),
          sort_order: String.to_existing_atom(assigns.sort_order)
        ] ++ filter_opts(assigns.active_filters)
      )

    assign(socket, runs: runs, has_next_page?: has_next_page?)
  end

  defp filter_opts(filters) do
    for %{field: field, operator: operator, value: value} <- filters, not is_nil(value), do: {field, {operator, value}}
  end

  defp available_filters do
    [
      option_filter(
        :status,
        dgettext("dashboard_checks", "Status"),
        Map.new(Run.statuses(), &{&1, status_label(&1)}),
        Run.statuses()
      ),
      option_filter(
        :event,
        dgettext("dashboard_checks", "Event"),
        Map.new(Run.events(), &{&1, event_label(&1)}),
        Run.events()
      )
    ]
  end

  defp option_filter(field, name, labels, options) do
    %Filter.Filter{
      id: Atom.to_string(field),
      field: field,
      display_name: name,
      searchable: false,
      type: :option,
      options: options,
      options_display_names: labels,
      operator: :==,
      value: nil
    }
  end

  # `Filter.Operations` decodes `uri.query` itself, which raises on a URL
  # without one.
  defp decoded_query(%{assigns: %{uri: %URI{query: query}}}), do: URI.decode_query(query || "")

  defp list_path(%{assigns: %{selected_account: account}}, params), do: ~p"/#{account.name}/checks?#{params}"

  defp parse_page(value) do
    case Integer.parse(value || "") do
      {page, ""} when page in 1..100_000 -> page
      _ -> 1
    end
  end

  defp default_order("repository"), do: "asc"
  defp default_order(_sort_by), do: "desc"

  defp sort_options do
    [
      {"started", dgettext("dashboard_checks", "Started")},
      {"repository", dgettext("dashboard_checks", "Repository")},
      {"duration", dgettext("dashboard_checks", "Duration")}
    ]
  end

  defp sort_label(sort_by), do: sort_options() |> List.keyfind(sort_by, 0) |> elem(1)

  # Choosing the current column flips its order, another starts in its default
  # order. Either goes back to the first page.
  defp sort_patch(assigns, column) do
    order =
      if assigns.sort_by == column,
        do: if(assigns.sort_order == "asc", do: "desc", else: "asc"),
        else: default_order(column)

    "?" <>
      (assigns.uri.query
       |> Query.put("sort_by", column)
       |> Query.put("sort_order", order)
       |> Query.drop("page"))
  end

  defp repository_patch(uri, nil), do: "?" <> (uri.query |> Query.drop("repository") |> Query.drop("page"))

  defp repository_patch(uri, repository),
    do: "?" <> (uri.query |> Query.put("repository", repository) |> Query.drop("page"))

  defp trend_label("last-24-hours"), do: dgettext("dashboard_checks", "since yesterday")
  defp trend_label("last-7-days"), do: dgettext("dashboard_checks", "since last week")
  defp trend_label("last-30-days"), do: dgettext("dashboard_checks", "since last month")
  defp trend_label("last-12-months"), do: dgettext("dashboard_checks", "since last year")
  defp trend_label(_preset), do: dgettext("dashboard_checks", "since last period")

  defp duration_title("p99"), do: dgettext("dashboard_checks", "p99 duration")
  defp duration_title("p90"), do: dgettext("dashboard_checks", "p90 duration")
  defp duration_title("p50"), do: dgettext("dashboard_checks", "p50 duration")
  defp duration_title(_average), do: dgettext("dashboard_checks", "Avg. duration")

  defp count_series(stats, name, color) do
    [
      %{
        color: "var:noora-chart-#{color}",
        data: Enum.zip_with(stats.dates, stats.values, &[&1, &2]),
        name: name,
        type: "line",
        smooth: 0.1,
        symbol: "none"
      }
    ]
  end

  defp page_patch(uri, page), do: "?" <> Query.put(uri.query, "page", Integer.to_string(page))

  defp narrowed?(assigns),
    do: assigns.search != "" or assigns.repository != nil or Enum.any?(assigns.active_filters) or assigns.page > 1

  @doc "How long a finished run took."
  def duration_label(%Run{finished_at: nil}), do: "—"

  def duration_label(run),
    do: DateFormatter.format_duration_from_milliseconds(DateTime.diff(run.finished_at, run.inserted_at, :millisecond))

  defp run_path(account, run), do: ~p"/#{account.name}/checks/run/#{run.id}"

  defp jobs_label(%Run{jobs: []}), do: "—"
  defp jobs_label(%Run{jobs: jobs}), do: "#{Enum.count(jobs, &Job.finished?/1)}/#{length(jobs)}"

  @doc "What a run is about: its pull request, branch or tag."
  def subject_label(%Run{pull_request_number: number}) when is_integer(number),
    do: dgettext("dashboard_checks", "Pull request #%{number}", number: number)

  def subject_label(%Run{ref: ref}), do: String.replace(ref, ~r"\Arefs/(heads|tags)/", "")

  def event_label("vcs.ref_changed"), do: dgettext("dashboard_checks", "Push")
  def event_label("vcs.change_proposed"), do: dgettext("dashboard_checks", "Pull request")
  def event_label("schedule"), do: dgettext("dashboard_checks", "Schedule")
  def event_label("manual"), do: dgettext("dashboard_checks", "Manual")

  @doc "The label of a run's or a job's status."
  def status_label("planning"), do: dgettext("dashboard_checks", "Planning")
  def status_label("queued"), do: dgettext("dashboard_checks", "Queued")
  def status_label("running"), do: dgettext("dashboard_checks", "Running")
  def status_label("passed"), do: dgettext("dashboard_checks", "Passed")
  def status_label("failed"), do: dgettext("dashboard_checks", "Failed")
  def status_label("cancelled"), do: dgettext("dashboard_checks", "Cancelled")
  def status_label("skipped"), do: dgettext("dashboard_checks", "Skipped")

  @doc "The badge status of a run's or a job's status."
  def badge_status("passed"), do: "success"
  def badge_status("failed"), do: "error"
  def badge_status(status) when status in ["queued", "cancelled", "skipped"], do: "warning"
  def badge_status(_status), do: "in_progress"

  def render(assigns) do
    ~H"""
    <div id="checks">
      <div :if={not @connected} data-part="repository-notice">
        <.alert
          id="checks-repository-notice"
          status="warning"
          type="secondary"
          size="small"
          title={
            dgettext(
              "dashboard_checks",
              "Install Tuist's GitHub App to run checks for your repositories."
            )
          }
        />
        <.link_button
          label={dgettext("dashboard_checks", "Connect GitHub")}
          navigate={~p"/#{@selected_account.name}/settings/integrations"}
          underline
          size="medium"
        />
      </div>

      <div data-part="page-filter-bar">
        <.dropdown
          id="checks-repository-dropdown"
          label={@repository || dgettext("dashboard_checks", "Any")}
          secondary_text={dgettext("dashboard_checks", "Repository:")}
        >
          <:search>
            <input
              type="text"
              placeholder={dgettext("dashboard_checks", "Search...")}
              data-part="search-input"
            />
          </:search>
          <.menu_item
            value="any"
            label={dgettext("dashboard_checks", "Any")}
            patch={repository_patch(@uri, nil)}
            selected={is_nil(@repository)}
          />
          <.menu_item
            :for={repository <- @repositories}
            value={repository}
            label={repository}
            patch={repository_patch(@uri, repository)}
            selected={@repository == repository}
          />
        </.dropdown>
        <.date_picker
          id="checks-analytics-date-range-picker"
          name="analytics-date-range"
          presets={[
            %{
              id: "last-24-hours",
              label: dgettext("dashboard_checks", "Last 24 hours"),
              period: {24, :hour}
            },
            %{
              id: "last-7-days",
              label: dgettext("dashboard_checks", "Last 7 days"),
              period: {7, :day}
            },
            %{
              id: "last-30-days",
              label: dgettext("dashboard_checks", "Last 30 days"),
              period: {30, :day}
            },
            %{
              id: "last-12-months",
              label: dgettext("dashboard_checks", "Last 12 months"),
              period: {12, :month}
            },
            %{id: "custom", label: dgettext("dashboard_checks", "Custom")}
          ]}
          selected_preset={@analytics_preset}
          period={@analytics_period}
          on_period_change="analytics_period_changed"
          max={Date.utc_today()}
        >
          <:actions>
            <.button
              label={dgettext("dashboard_checks", "Apply")}
              phx-click={
                JS.dispatch("phx:date-picker-apply",
                  detail: %{id: "checks-analytics-date-range-picker"}
                )
              }
            />
          </:actions>
        </.date_picker>
      </div>

      <.async_card
        :let={ready?}
        results={[@analytics]}
        title={dgettext("dashboard_checks", "Analytics")}
        icon="chart_arcs"
        data-part="analytics"
      >
        <div data-part="widgets">
          <.widget
            id="widget-check-runs"
            title={dgettext("dashboard_checks", "Runs")}
            description={dgettext("dashboard_checks", "Runs started in the selected period.")}
            legend_color="primary"
            value={if ready?, do: format_number(@analytics.result.runs.count)}
            loading={!ready?}
            selected={@selected_widget == "runs"}
            phx_click="select_widget"
            phx_value_widget="runs"
            trend_value={if ready?, do: @analytics.result.runs.trend}
            trend_type={:neutral}
            trend_label={trend_label(@analytics_preset)}
          />
          <.widget
            id="widget-check-failed-runs"
            title={dgettext("dashboard_checks", "Failed runs")}
            description={
              dgettext(
                "dashboard_checks",
                "Runs with a job that failed, or that Tuist couldn't plan or start."
              )
            }
            legend_color="destructive"
            value={if ready?, do: format_number(@analytics.result.failed.count)}
            loading={!ready?}
            selected={@selected_widget == "failed"}
            phx_click="select_widget"
            phx_value_widget="failed"
            trend_value={if ready?, do: @analytics.result.failed.trend}
            trend_type={:inverse}
            trend_label={trend_label(@analytics_preset)}
          />
          <.percentile_dropdown_widget
            id="widget-check-duration"
            title={duration_title(@duration_percentile)}
            description={
              dgettext(
                "dashboard_checks",
                "Time from the event to the end of the last job, for runs that passed or failed."
              )
            }
            value={
              if ready?,
                do:
                  DateFormatter.format_duration_from_milliseconds(
                    RunnersLive.percentile_value(@analytics.result.duration, @duration_percentile)
                  )
            }
            metrics={if ready?, do: RunnersLive.percentile_metrics_for(@analytics.result.duration)}
            selected_type={@duration_percentile}
            event_name="select_duration_percentile"
            loading={!ready?}
            legend_color={RunnersLive.legend_color_for_percentile(@duration_percentile)}
            selected={@selected_widget == "duration"}
            phx_click="select_widget"
            phx_value_widget="duration"
            trend_value={
              if ready?,
                do: RunnersLive.percentile_trend(@analytics.result.duration, @duration_percentile)
            }
            trend_type={:inverse}
            trend_label={trend_label(@analytics_preset)}
          />
        </div>
        <.card_section data-part="analytics-card-chart-section" data-chart-frame="standard">
          <.skeleton_chart :if={!ready?} />
          <.chart
            :if={ready? and @selected_widget == "runs"}
            id="check-runs-chart"
            type="line"
            extra_options={
              RunnerWorkflowsLive.chart_options(
                @analytics.result.runs.dates,
                @analytics.result.bucket
              )
            }
            series={
              count_series(
                @analytics.result.runs,
                dgettext("dashboard_checks", "Runs"),
                "primary"
              )
            }
            y_axis_min={0}
          />
          <.chart
            :if={ready? and @selected_widget == "failed"}
            id="check-failed-runs-chart"
            type="line"
            extra_options={
              RunnerWorkflowsLive.chart_options(
                @analytics.result.failed.dates,
                @analytics.result.bucket
              )
            }
            series={
              count_series(
                @analytics.result.failed,
                dgettext("dashboard_checks", "Failed runs"),
                "destructive"
              )
            }
            y_axis_min={0}
          />
          <.chart
            :if={ready? and @selected_widget == "duration"}
            id="check-duration-chart"
            type="line"
            extra_options={
              RunnersLive.duration_chart_options(
                @analytics.result.duration.dates,
                @analytics_preset,
                @analytics.result.bucket
              )
            }
            series={RunnersLive.duration_chart_series(@analytics.result.duration)}
            y_axis_min={0}
          />
        </.card_section>
      </.async_card>

      <.card title={dgettext("dashboard_checks", "Checks")} icon="schema" data-part="runs">
        <.card_section data-part="runs-section">
          <div data-part="filters">
            <.form for={%{}} id="checks-search-form" phx-change="search" phx-submit="search">
              <.text_input
                type="search"
                id="checks-search"
                name="search"
                placeholder={dgettext("dashboard_checks", "Search by branch, commit, or PR...")}
                show_suffix={false}
                data-part="search"
                value={@search}
                phx-debounce="200"
              />
            </.form>
            <.filter_dropdown
              id="checks-filter-dropdown"
              label={dgettext("dashboard_checks", "Filter")}
              all_used_label={dgettext("dashboard_checks", "All filters in use")}
              available_filters={@available_filters}
              active_filters={@active_filters}
            />
            <.dropdown
              id="checks-sort-by-dropdown"
              label={sort_label(@sort_by)}
              secondary_text={dgettext("dashboard_checks", "Sort by:")}
            >
              <.menu_item
                :for={{column, label} <- sort_options()}
                value={column}
                label={label}
                patch={sort_patch(assigns, column)}
                selected={@sort_by == column}
              />
            </.dropdown>
          </div>
          <div :if={Enum.any?(@active_filters)} data-part="active-filters">
            <.active_filter :for={filter <- @active_filters} filter={filter} />
            <.clear_filters
              active_filters={@active_filters}
              label={dgettext("dashboard_checks", "Clear filters")}
            />
          </div>
          <div :if={@runs != []} data-part="runs-table">
            <.table
              id="checks-runs-table"
              rows={@runs}
              row_key={& &1.id}
              row_navigate={&run_path(@selected_account, &1)}
            >
              <:col :let={run} label={dgettext("dashboard_checks", "Run")}>
                <.text_cell label={subject_label(run)} />
              </:col>
              <:col
                :let={run}
                label={dgettext("dashboard_checks", "Repository")}
                patch={sort_patch(assigns, "repository")}
                sort_order={@sort_by == "repository" && @sort_order}
              >
                <.text_cell label={run.repository} />
              </:col>
              <:col :let={run} label={dgettext("dashboard_checks", "Status")}>
                <.status_badge_cell
                  label={status_label(run.status)}
                  status={badge_status(run.status)}
                />
              </:col>
              <:col :let={run} label={dgettext("dashboard_checks", "Event")}>
                <.text_cell label={event_label(run.event)} />
              </:col>
              <:col :let={run} label={dgettext("dashboard_checks", "Commit")}>
                <.text_cell label={SHA.format_commit_sha(run.revision)} />
              </:col>
              <:col :let={run} label={dgettext("dashboard_checks", "Jobs finished")}>
                <.text_cell label={jobs_label(run)} />
              </:col>
              <:col
                :let={run}
                label={dgettext("dashboard_checks", "Duration")}
                patch={sort_patch(assigns, "duration")}
                sort_order={@sort_by == "duration" && @sort_order}
              >
                <.text_cell icon="history" label={duration_label(run)} />
              </:col>
              <:col
                :let={run}
                label={dgettext("dashboard_checks", "Started")}
                patch={sort_patch(assigns, "started")}
                sort_order={@sort_by == "started" && @sort_order}
              >
                <.text_cell label={DateFormatter.from_now(run.inserted_at)} />
              </:col>
            </.table>
            <div :if={@page > 1 or @has_next_page?} data-part="pagination">
              <.button
                variant="secondary"
                label={dgettext("dashboard_checks", "Prev")}
                disabled={@page <= 1}
                patch={page_patch(@uri, max(1, @page - 1))}
              >
                <:icon_left><.chevron_left /></:icon_left>
              </.button>
              <.button
                variant="secondary"
                label={dgettext("dashboard_checks", "Next")}
                disabled={!@has_next_page?}
                patch={page_patch(@uri, @page + 1)}
              >
                <:icon_right><.chevron_right /></:icon_right>
              </.button>
            </div>
          </div>
          <.empty_card_section
            :if={@runs == []}
            title={
              if narrowed?(assigns),
                do: dgettext("dashboard_checks", "No runs match the current search or filters"),
                else: dgettext("dashboard_checks", "No runs yet")
            }
            get_started_href={@docs_url}
          >
            <:image>
              <img src={~p"/images/empty_table_light.png"} data-theme="light" loading="lazy" />
              <img src={~p"/images/empty_table_dark.png"} data-theme="dark" loading="lazy" />
            </:image>
          </.empty_card_section>
        </.card_section>
      </.card>
    </div>
    """
  end
end
