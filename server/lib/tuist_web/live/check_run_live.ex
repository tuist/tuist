defmodule TuistWeb.CheckRunLive do
  @moduledoc """
  One check run and its jobs, kept current while the page is open. A job's
  targets are a graph or a timeline, with the log of the chosen one under it.
  The log of a whole job is on its runner job's page. Public account readers
  can open public repository runs, but only members see what they printed
  (`Tuist.Checks.logs_readable?/2`).
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.CheckGraph, only: [check_graph: 1, check_summary: 1]
  import TuistWeb.CheckLog, only: [check_log: 1]

  import TuistWeb.ChecksLive,
    only: [badge_status: 1, duration_label: 1, event_label: 1, status_label: 1, subject_label: 1]

  import TuistWeb.CheckTargets, only: [check_targets: 1]
  import TuistWeb.CheckTimeline, only: [check_timeline: 1]

  alias Noora.Filter
  alias Phoenix.Flash
  alias Tuist.Authorization
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Logs
  alias Tuist.Checks.Run
  alias Tuist.Checks.Targets
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Authentication
  alias TuistWeb.CheckGraph
  alias TuistWeb.CheckGraph.Groups
  alias TuistWeb.CheckLog
  alias TuistWeb.CheckTargets
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Utilities.SHA

  @params [
    "job",
    "target",
    "view",
    "search",
    "page",
    "filter_status_op",
    "filter_status_val",
    "filter_group_op",
    "filter_group_val"
  ]

  # Struo reports a batch of events every 150 ms or so, and a job of a large
  # repository thousands of targets.
  @graph_refresh_ms 250
  @graph_tick_ms 1_000
  # By then what was announced can be read.
  @log_refresh_ms Logs.flush_interval_ms() + 250

  def mount(%{"check_run_id" => run_id}, _session, %{assigns: %{selected_account: account}} = socket) do
    user = Authentication.current_user(socket)

    if Authorization.authorize(:runners_read, user, account) != :ok or not Checks.available?(account),
      do: raise(NotFoundError)

    if connected?(socket), do: Tuist.PubSub.subscribe(Checks.topic(account.id))

    socket = load_run(socket, run_id)
    run = socket.assigns.run

    {:ok,
     socket
     |> assign(
       :head_title,
       "#{subject_label(run)} · #{run.repository} · #{dgettext("dashboard_checks", "Checks")} · #{account.name} · Tuist"
     )
     |> assign(graph_jobs: [], graph_job: nil, targets: [], params: %{}, refreshing: nil, graph_ticking: false)
     |> assign(log_target: nil, log_route: [], log: :loading, log_search: "", log_refreshing: false, log_reading: nil)
     |> assign(:pull_request_url, Checks.pull_request_url(run))
     |> authorize()}
  end

  def handle_params(params, _uri, socket) do
    params = Map.take(params, @params)
    job = socket.assigns.graph_job
    socket = assign(socket, :params, params)

    # Choosing a target or a page of the table changes none of the targets.
    if job && params["job"] in [nil, job.id],
      do: {:noreply, list_targets(socket)},
      else: {:noreply, load_graph(socket, params["job"])}
  end

  def handle_event("search_targets", %{"search" => search}, socket) do
    search = if search != "", do: String.slice(search, 0, 200)
    {:noreply, push_patch(socket, to: run_path(socket.assigns, %{"search" => search, "page" => nil}))}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    query = Filter.Operations.add_filter_to_query(filter_id, socket, socket.assigns.params)

    {:noreply,
     socket
     |> push_filters(query)
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})}
  end

  def handle_event("update_filter", params, socket) do
    query = Filter.Operations.update_filters_in_query(params, socket, socket.assigns.params)
    {:noreply, socket |> push_filters(query) |> push_event("close-dropdown", %{id: "all", all: true})}
  end

  def handle_event("search_log", %{"search" => search}, %{assigns: %{log_target: %{}}} = socket),
    do: {:noreply, socket |> assign(:log_search, String.slice(search, 0, 200)) |> load_log()}

  # The role may have changed since the page was opened.
  def handle_event(event, _params, socket) when event in ["cancel", "rerun"] do
    socket = authorize(socket)
    if socket.assigns.can_run, do: run_event(event, socket), else: {:noreply, socket}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp run_event("cancel", %{assigns: %{run: run}} = socket) do
    {:ok, _run} = Checks.cancel_run(run, actor: Authentication.current_user(socket))
    {:noreply, load_run(socket, run.id)}
  end

  defp run_event("rerun", %{assigns: %{run: run} = assigns} = socket) do
    case Checks.rerun(run, Authentication.current_user(socket)) do
      {:ok, run} ->
        {:noreply,
         push_navigate(socket,
           to: ~p"/#{assigns.selected_account.name}/checks/run/#{run.id}"
         )}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, Checks.error_message(reason))}
    end
  end

  defp authorize(%{assigns: %{selected_account: account}} = socket) do
    user = Authentication.current_user(socket)

    assign(socket,
      logs_readable: Checks.logs_readable?(user, account),
      can_run: Authorization.authorize(:runners_update, user, account) == :ok
    )
  end

  def handle_info({:check_run_updated, id}, %{assigns: %{run: %{id: id}}} = socket), do: {:noreply, refresh(socket, :run)}

  # Another job's only matter until it has a graph to choose.
  def handle_info(
        {:check_targets_updated, %{run_id: id, job_id: job_id}},
        %{assigns: %{run: %{id: id}, graph_job: shown, graph_jobs: jobs}} = socket
      ) do
    if match?(%{id: ^job_id}, shown) or not Enum.any?(jobs, &(&1.id == job_id)),
      do: {:noreply, refresh(socket, :graph)},
      else: {:noreply, socket}
  end

  def handle_info(:refresh, %{assigns: %{refreshing: refreshing, run: run, graph_job: job}} = socket) do
    socket = if refreshing == :run, do: load_run(socket, run.id), else: socket
    {:noreply, socket |> assign(:refreshing, nil) |> load_graph(job && job.id)}
  end

  def handle_info(:tick_graph, socket), do: {:noreply, socket |> assign(:graph_ticking, false) |> tick_graph()}

  def handle_info(:refresh_log, %{assigns: %{log_refreshing: refreshing}} = socket) do
    socket = socket |> assign(:log_refreshing, false) |> load_log()
    {:noreply, if(refreshing == :again, do: refresh_log(socket), else: socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  def handle_async(:log, result, %{assigns: %{log_reading: reading}} = socket) do
    {key, log} =
      case result do
        {:ok, read} -> read
        {:exit, _reason} -> {log_key(socket.assigns), :failed}
      end

    socket = assign(socket, :log_reading, nil)
    # Another target may have been chosen, or another search, since it started.
    socket = if key == log_key(socket.assigns), do: assign(socket, :log, log), else: socket
    {:noreply, if(reading == :again, do: load_log(socket), else: socket)}
  end

  # A run of many jobs changes far more often than a page needs to follow.
  defp refresh(%{assigns: %{refreshing: refreshing}} = socket, what) do
    if is_nil(refreshing), do: Process.send_after(self(), :refresh, @graph_refresh_ms)
    assign(socket, :refreshing, if(refreshing == :run, do: :run, else: what))
  end

  # The job `id` names, or else the one most worth looking at. Once drawn, a
  # job stays, so an open page doesn't switch to another one by itself.
  defp load_graph(%{assigns: %{run: run}} = socket, id) do
    reported = Targets.reported(Enum.map(run.jobs, & &1.id))
    jobs = Enum.filter(run.jobs, &(&1.id in reported))
    job = Enum.find(jobs, &(&1.id == id)) || Enum.min_by(jobs, &graph_priority/1, fn -> nil end)

    targets = if job, do: job.id |> Targets.list() |> CheckGraph.resolve(Job.finished?(job)), else: []
    {nodes, node_ids} = Groups.build(targets)

    socket
    |> assign(graph_jobs: jobs, graph_job: job, targets: targets, graph_nodes: nodes, graph_node_ids: node_ids)
    |> list_targets()
    |> tick_graph()
  end

  defp list_targets(%{assigns: %{params: params} = assigns} = socket) do
    available = CheckTargets.available_filters(assigns.graph_nodes)
    active = Filter.Operations.decode_filters_from_query(params, available)

    list =
      CheckTargets.list(assigns.targets, assigns.graph_nodes,
        search: params["search"],
        filters: active,
        page: parse_page(params["page"])
      )

    socket |> assign(available_filters: available, active_filters: active, target_list: list) |> open_log()
  end

  defp push_filters(%{assigns: assigns} = socket, query),
    do: push_patch(socket, to: run_path(%{assigns | params: %{}}, Map.delete(query, "page")))

  # The group the table lists, which the graph marks.
  defp listed_group(filters),
    do: Enum.find_value(filters, &(&1.field == :group and &1.operator == :== and &1.value)) || nil

  # The target the reader chose. Until they choose or close one, it is the one
  # that broke. An empty `target` is a closed log.
  defp log_target(targets, nil), do: Enum.find(targets, &(&1.status == :failed))
  defp log_target(targets, id), do: Enum.find(targets, &(&1.target_id == id))

  defp open_log(%{assigns: %{params: params, targets: targets, log_target: open, run: run}} = socket) do
    target = log_target(targets, params["target"])
    socket = assign(socket, :log_target, target)

    cond do
      is_nil(target) ->
        assign(socket, log_route: [], log: :loading, log_search: "")

      is_nil(open) or {open.job_id, open.target_id} != {target.job_id, target.target_id} ->
        requested = Enum.find_value(run.jobs, &if(&1.id == target.job_id, do: &1.target))
        route = CheckLog.route(targets, requested, target.target_id)
        socket = socket |> assign(log_route: route, log: :loading, log_search: "") |> load_log()
        if Job.finished?(socket.assigns.graph_job), do: socket, else: refresh_log(socket)

      open.log_bytes != target.log_bytes ->
        refresh_log(socket)

      true ->
        socket
    end
  end

  # What is printed meanwhile may not be readable by then, so it is read once
  # more.
  defp refresh_log(%{assigns: %{log_refreshing: false}} = socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh_log, @log_refresh_ms)
    assign(socket, :log_refreshing, true)
  end

  defp refresh_log(socket), do: assign(socket, :log_refreshing, :again)

  # Asked each time, as the reader may no longer be a member.
  defp load_log(socket) do
    socket = authorize(socket)
    if socket.assigns.logs_readable, do: read_log(socket), else: assign(socket, :log, :members_only)
  end

  # One read at a time: a target can print faster than its log is read.
  defp read_log(%{assigns: %{log_target: %{log_bytes: bytes}, log_reading: reading}} = socket)
       when bytes > 0 and reading != nil, do: assign(socket, :log_reading, :again)

  defp read_log(%{assigns: %{log_target: %{log_bytes: bytes} = target, log_search: search} = assigns} = socket)
       when bytes > 0 do
    key = log_key(assigns)

    socket
    |> assign(:log_reading, :once)
    |> start_async(:log, fn -> {key, Logs.read(target, search)} end)
  end

  defp read_log(socket), do: socket

  defp log_key(%{log_target: nil}), do: nil
  defp log_key(%{log_target: target, log_search: search}), do: {target.job_id, target.target_id, search}

  defp parse_page(value) do
    case Integer.parse(value || "") do
      {page, ""} -> page
      _ -> 1
    end
  end

  # The page's path with some of its params changed. nil removes one.
  defp run_path(%{selected_account: account, run: run, params: params}, changes) do
    params = for {name, value} <- Map.merge(params, changes), value != nil, do: {name, to_string(value)}
    ~p"/#{account.name}/checks/run/#{run.id}?#{params}"
  end

  defp graph_priority(%Job{status: "failed"}), do: 0
  defp graph_priority(%Job{status: "running"}), do: 1
  defp graph_priority(_job), do: 2

  # Running targets show how long they have run.
  defp tick_graph(%{assigns: %{graph_job: job, targets: targets, graph_ticking: ticking}} = socket) do
    running = job && not Job.finished?(job) && Enum.any?(targets, &(&1.status == :running))
    tick = connected?(socket) and running == true and not ticking
    if tick, do: Process.send_after(self(), :tick_graph, @graph_tick_ms)
    assign(socket, now: DateTime.utc_now(), graph_ticking: ticking or tick)
  end

  defp load_run(%{assigns: %{selected_account: account}} = socket, id) do
    case Checks.get_run(account, id, public_only: not Checks.logs_readable?(Authentication.current_user(socket), account)) do
      {:ok, run} -> assign(socket, :run, run)
      {:error, :not_found} -> raise NotFoundError
    end
  end

  # An API job is its own workflow run (`Tuist.Runners.APIJobs`). Its page has
  # its log, so others than members don't get a link they can't open.
  defp runner_job_path(%{logs_readable: true, selected_account: account}, id) when is_integer(id),
    do: ~p"/#{account.name}/runners/runs/#{id}/jobs/#{id}"

  defp runner_job_path(_assigns, _id), do: nil

  defp header_status(%Run{status: "passed"}), do: :success
  defp header_status(%Run{status: "failed"}), do: :failure
  defp header_status(run), do: if(Run.finished?(run), do: :warning, else: :processing)

  defp status_color(run) do
    case header_status(run) do
      :success -> "success"
      :failure -> "destructive"
      :warning -> "warning"
      :processing -> "information"
    end
  end

  # The names and colors of the runner pages' Platform column.
  defp platform_label(%Job{configuration: %{"os" => os}}) when os in ["macos", "darwin"],
    do: dgettext("dashboard_checks", "macOS")

  defp platform_label(%Job{configuration: %{"os" => "linux"}}), do: dgettext("dashboard_checks", "Linux")
  defp platform_label(%Job{configuration: %{"os" => os}}), do: os

  defp platform_color(%Job{configuration: %{"os" => os}}) when os in ["macos", "darwin"], do: "information"
  defp platform_color(%Job{configuration: %{"os" => "linux"}}), do: "attention"
  defp platform_color(_job), do: "neutral"

  defp duration(%{started_at: nil}), do: "—"

  defp duration(%{started_at: started_at, finished_at: finished_at}) do
    (finished_at || DateTime.utc_now())
    |> DateTime.diff(started_at, :millisecond)
    |> max(0)
    |> DateFormatter.format_duration_from_milliseconds()
  end

  defp jobs_message(%Run{status: "planning"}),
    do: dgettext("dashboard_checks", "Struo is finding the jobs this event starts.")

  defp jobs_message(%Run{status: "skipped"}), do: dgettext("dashboard_checks", "No trigger starts on this event.")
  defp jobs_message(_run), do: dgettext("dashboard_checks", "The run ended before it had jobs.")

  def render(assigns) do
    ~H"""
    <div
      id="check-run"
      phx-hook="PageFavicon"
      data-favicon-status={header_status(@run)}
    >
      <.button
        variant="secondary"
        size="medium"
        label={dgettext("dashboard_checks", "Checks")}
        navigate={~p"/#{@selected_account.name}/checks"}
        data-part="back-button"
      >
        <:icon_left><.arrow_left /></:icon_left>
      </.button>

      <div data-part="header">
        <div data-part="title">
          <div data-part={"badge-#{header_status(@run)}"}>
            <div data-part="icon">
              <.circle_check :if={header_status(@run) == :success} />
              <.alert_circle :if={header_status(@run) == :failure} />
              <.alert_hexagon :if={header_status(@run) == :warning} />
              <.circle_dashed :if={header_status(@run) == :processing} />
            </div>
          </div>
          <h1 data-part="label">{subject_label(@run)}</h1>
        </div>
        <div data-part="actions">
          <.button
            :if={@pull_request_url}
            href={@pull_request_url}
            target="_blank"
            rel="noopener noreferrer"
            variant="secondary"
            size="medium"
            label={dgettext("dashboard_checks", "View pull request")}
          >
            <:icon_left><.brand_github /></:icon_left>
          </.button>
          <.button
            :if={@can_run and Run.finished?(@run)}
            id="rerun-check-run"
            label={dgettext("dashboard_checks", "Rerun")}
            variant="secondary"
            size="medium"
            phx-click="rerun"
          >
            <:icon_left><.icon name="reload" /></:icon_left>
          </.button>
          <.button
            :if={@can_run and not Run.finished?(@run)}
            id="cancel-check-run"
            label={dgettext("dashboard_checks", "Cancel run")}
            variant="destructive"
            size="medium"
            phx-click="cancel"
          >
            <:icon_left><.icon name="circle_x" /></:icon_left>
          </.button>
        </div>
      </div>

      <.alert
        :if={Flash.get(@flash, :error)}
        id="checks-error"
        status="error"
        type="secondary"
        size="small"
        title={Flash.get(@flash, :error)}
      />

      <.alert
        :if={@run.error}
        id="check-run-error"
        status="error"
        type="secondary"
        size="small"
        title={@run.error}
      />

      <.card title={dgettext("dashboard_checks", "Details")} icon="schema" data-part="details">
        <.card_section data-part="details-section">
          <div data-part="metadata-grid">
            <div data-part="metadata-row">
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Status")}</div>
                <.badge
                  label={status_label(@run.status)}
                  color={status_color(@run)}
                  style="fill"
                  size="medium"
                />
              </div>
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Duration")}</div>
                <span data-part="label"><.history />{duration_label(@run)}</span>
              </div>
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Event")}</div>
                <span data-part="label">{event_label(@run.event)}</span>
              </div>
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Started")}</div>
                <span data-part="label">
                  <.tooltip
                    id="check-run-started-tooltip"
                    title={DateFormatter.format_iso(@run.inserted_at)}
                  >
                    <:trigger :let={attrs}>
                      <span {attrs}>{DateFormatter.from_now(@run.inserted_at)}</span>
                    </:trigger>
                  </.tooltip>
                </span>
              </div>
            </div>
            <div data-part="metadata-row">
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Repository")}</div>
                <span data-part="label">{@run.repository}</span>
              </div>
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Commit SHA")}</div>
                <span data-part="command-label">{SHA.format_commit_sha(@run.revision)}</span>
              </div>
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Triggers read from")}</div>
                <span data-part="command-label">
                  {SHA.format_commit_sha(@run.definition_revision)}
                </span>
              </div>
              <div :if={@logs_readable} data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Planning")}</div>
                <.link_button
                  :if={@run.plan_workflow_job_id}
                  navigate={runner_job_path(assigns, @run.plan_workflow_job_id)}
                  label={dgettext("dashboard_checks", "View log")}
                  variant="secondary"
                  size="medium"
                  underline
                />
                <span :if={!@run.plan_workflow_job_id} data-part="label">
                  {dgettext("dashboard_checks", "None")}
                </span>
              </div>
            </div>
            <div :if={@run.created_by_user} data-part="metadata-row">
              <div data-part="metadata">
                <div data-part="title">{dgettext("dashboard_checks", "Started by")}</div>
                <span data-part="label">{@run.created_by_user.account.name}</span>
              </div>
            </div>
          </div>
        </.card_section>
      </.card>

      <.card
        :if={@graph_job}
        title={dgettext("dashboard_checks", "Targets")}
        icon="share"
        data-part="graph"
      >
        <:actions>
          <.button_group size="small" data-part="graph-view">
            <.button_group_item
              label={dgettext("dashboard_checks", "Graph")}
              patch={run_path(assigns, %{"view" => nil})}
              data-selected={@params["view"] != "timeline"}
            />
            <.button_group_item
              label={dgettext("dashboard_checks", "Timeline")}
              patch={run_path(assigns, %{"view" => "timeline"})}
              data-selected={@params["view"] == "timeline"}
            />
          </.button_group>
          <.dropdown
            :if={length(@graph_jobs) > 1}
            id="check-graph-job-dropdown"
            label={Job.name(@graph_job)}
            secondary_text={dgettext("dashboard_checks", "Job:")}
          >
            <.menu_item
              :for={job <- @graph_jobs}
              value={job.id}
              label={Job.name(job)}
              patch={~p"/#{@selected_account.name}/checks/run/#{@run.id}?#{[job: job.id]}"}
              selected={job.id == @graph_job.id}
            />
          </.dropdown>
        </:actions>
        <.card_section data-part="graph-section">
          <.check_summary targets={@targets} />
          <.check_graph
            :if={@params["view"] != "timeline"}
            id={"check-graph-#{@graph_job.id}"}
            nodes={@graph_nodes}
            selected={
              (@log_target && @graph_node_ids[@log_target.target_id]) ||
                listed_group(@active_filters)
            }
            focus={@params["target"]}
            group={listed_group(@active_filters)}
            now={@now}
            path={&run_path(assigns, &1)}
          />
          <.check_timeline
            :if={@params["view"] == "timeline"}
            id={"check-timeline-#{@graph_job.id}"}
            targets={@targets}
            selected={@log_target && @log_target.target_id}
            focus={@params["target"]}
            now={@now}
            path={&run_path(assigns, &1)}
          />
        </.card_section>
        <.check_log
          :if={@log_target}
          id="check-log"
          target={@log_target}
          chosen={@params["target"] != nil}
          targets={@targets}
          route={@log_route}
          grouped={@graph_node_ids[@log_target.target_id] != @log_target.target_id}
          log={@log}
          search={@log_search}
          now={@now}
          job_path={runner_job_path(assigns, @graph_job.workflow_job_id)}
          path={&run_path(assigns, &1)}
        />
        <.card_section data-part="targets-section">
          <.check_targets
            id="check-targets"
            list={@target_list}
            search={@params["search"] || ""}
            available_filters={@available_filters}
            active_filters={@active_filters}
            now={@now}
            path={&run_path(assigns, &1)}
          />
        </.card_section>
      </.card>

      <.card title={dgettext("dashboard_checks", "Jobs")} icon="subtask" data-part="jobs">
        <.card_section data-part="jobs-section">
          <.table
            :if={@run.jobs != []}
            id="checks-jobs-table"
            rows={@run.jobs}
            row_key={& &1.id}
            row_navigate={&runner_job_path(assigns, &1.workflow_job_id)}
          >
            <:col :let={job} label={dgettext("dashboard_checks", "Job")}>
              <.text_cell :if={!job.error} label={Job.name(job)} />
              <.text_and_description_cell
                :if={job.error}
                label={Job.name(job)}
                description={job.error}
              />
            </:col>
            <:col :let={job} label={dgettext("dashboard_checks", "Trigger")}>
              <.text_cell label={job.trigger} />
            </:col>
            <:col :let={job} label={dgettext("dashboard_checks", "Status")}>
              <.status_badge_cell label={status_label(job.status)} status={badge_status(job.status)} />
            </:col>
            <:col :let={job} label={dgettext("dashboard_checks", "Platform")}>
              <.badge_cell label={platform_label(job)} color={platform_color(job)} style="light-fill" />
            </:col>
            <:col :let={job} label={dgettext("dashboard_checks", "Duration")}>
              <.text_cell label={duration(job)} icon="history" />
            </:col>
          </.table>
          <span :if={@run.jobs == []} data-part="no-jobs">{jobs_message(@run)}</span>
        </.card_section>
      </.card>
    </div>
    """
  end
end
