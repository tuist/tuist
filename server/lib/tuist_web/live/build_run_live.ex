defmodule TuistWeb.BuildRunLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Phoenix.Component
  import TuistWeb.Components.BuildTimeline
  import TuistWeb.Components.CacheBreakdown
  import TuistWeb.Components.CacheOutputList
  import TuistWeb.Components.EmptyTabStateBackground
  import TuistWeb.Components.ErrorCardSection
  import TuistWeb.Components.MachineMetricsCharts
  import TuistWeb.Helpers.TranslatedHTML
  import TuistWeb.PercentileDropdownWidget
  import TuistWeb.Runs.CIContextCard
  import TuistWeb.Runs.CIProviderIcon
  import TuistWeb.Runs.ModuleCacheTab
  import TuistWeb.Runs.ProjectWithTags
  import TuistWeb.Runs.PullRequestButton
  import TuistWeb.Runs.RanByBadge

  alias Noora.Filter
  alias Phoenix.LiveView.AsyncResult
  alias Tuist.Builds
  alias Tuist.Builds.CASOutput
  alias Tuist.CommandEvents
  alias Tuist.Gradle.Build
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.JobSteps
  alias Tuist.Tests
  alias Tuist.Xcode
  alias TuistWeb.Components.BuildDependencies
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.RunnerJobLive
  alias TuistWeb.RunnerWorkflowsLive
  alias TuistWeb.TestRunLive
  alias TuistWeb.Utilities.Query

  @binary_cache_page_size 20

  @impl true
  def mount(params, session, %{assigns: %{selected_project: project}} = socket) when is_struct(project) do
    if Project.gradle_project?(project) do
      mount_gradle(params, session, socket)
    else
      mount_xcode(params, session, socket)
    end
  end

  defp mount_gradle(params, _session, socket) do
    socket = TuistWeb.GradleBuildLive.assign_mount(socket, params["build_run_id"])
    {:ok, socket}
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp mount_xcode(params, _session, %{assigns: %{selected_project: project}} = socket) do
    run =
      case Builds.get_build(params["build_run_id"], project_id: project.id) do
        {:ok, run} ->
          run

        {:error, :not_found} ->
          raise NotFoundError, dgettext("dashboard_builds", "Build not found.")
      end

    slug = Projects.get_project_slug_from_id(project.id)

    run =
      run
      |> Tuist.Repo.preload([:ran_by_account, project: [vcs_connection: :github_app_installation]])
      |> Tuist.ClickHouseRepo.preload([:issues, :machine_metrics])

    if run.project.id != project.id do
      raise NotFoundError, dgettext("dashboard_builds", "Build not found.")
    end

    if connected?(socket) and run.status == "processing" do
      Tuist.PubSub.subscribe("#{project.account.name}/#{project.name}")
    end

    socket =
      socket
      |> assign(:run, run)
      |> BuildDependencies.assign_snapshot("xcode", run)
      |> assign(:failure_category, Tuist.BuildMetrics.failure_category(run.project_id, "xcode", run.id))
      |> assign(:timeline, AsyncResult.loading())
      |> assign(:timeline_version, 0)
      |> assign(:machine_metrics, run.machine_metrics)
      |> assign(:head_title, "#{dgettext("dashboard_builds", "Build Run")} · #{slug} · Tuist")
      |> assign(:file_breakdown_available_filters, define_file_breakdown_filters())
      |> assign(:file_breakdown_active_filters, [])
      |> assign(:module_breakdown_available_filters, define_module_breakdown_filters())
      |> assign(:module_breakdown_active_filters, [])
      |> assign(:cacheable_tasks_available_filters, define_cacheable_tasks_filters())
      |> assign(:cacheable_tasks_active_filters, [])
      |> assign(:cas_outputs_available_filters, define_cas_outputs_filters())
      |> assign(:cas_outputs_active_filters, [])
      |> assign(:binary_cache_available_filters, define_binary_cache_filters())
      |> assign(:binary_cache_active_filters, [])
      |> assign(:binary_cache_analytics, %{})
      |> assign(:binary_cache_page_count, 0)
      |> assign(:selected_read_latency_type, "avg")
      |> assign(:selected_write_latency_type, "avg")
      |> assign(:expanded_task_keys, MapSet.new())
      |> assign(:expanded_target_names, MapSet.new())
      |> assign(:task_cas_outputs_map, %{})
      |> assign_build_data(run)
      |> assign(
        OpenGraph.project_image_assigns(project,
          title: if(run.scheme == "", do: dgettext("dashboard_builds", "Build Run"), else: run.scheme),
          subtitle: Enum.join(Enum.reject([run.configuration, run.git_branch], &(&1 in [nil, ""])), " · "),
          badge: run.status |> to_string() |> String.capitalize()
        )
      )

    {:ok, socket}
  end

  defp assign_build_data(socket, run) do
    command_event =
      case CommandEvents.get_command_event_by_build_run_id(run.id, project_id: run.project_id) do
        {:ok, event} -> event
        {:error, :not_found} -> nil
      end

    test_run =
      case Tests.get_latest_test_by_build_run_id(run.id, run.project_id) do
        {:ok, test} -> test
        {:error, :not_found} -> nil
      end

    project = socket.assigns.selected_project
    run_id = run.id

    binary_cache_command_event = binary_cache_command_event(run, command_event)
    has_binary_cache_data = binary_cache_command_event != nil

    ci_run_url = Builds.build_ci_run_url(run)
    ci_context = build_ci_context(run, socket.assigns.selected_account, ci_run_url)

    socket
    |> assign(:command_event, command_event)
    |> assign(
      :tuist_generation_version,
      CommandEvents.get_generation_versions(run.project_id, [run.generation_id])[run.generation_id]
    )
    |> assign(:binary_cache_command_event, binary_cache_command_event)
    |> assign(:has_binary_cache_data, has_binary_cache_data)
    |> assign(:ci_run_url, ci_run_url)
    |> assign(:ci_context, ci_context)
    |> assign(:test_run, test_run)
    |> assign(
      :warnings_grouped_by_path,
      run.issues |> Enum.filter(&(&1.type == "warning")) |> Enum.group_by(& &1.path)
    )
    |> assign(
      :errors_grouped_by_path,
      run.issues |> Enum.filter(&(&1.type == "error")) |> Enum.group_by(& &1.path)
    )
    |> assign_async(:has_result_bundle, fn ->
      {:ok, %{has_result_bundle: (command_event && CommandEvents.has_result_bundle?(command_event)) || false}}
    end)
    |> assign_async(:has_build_download, fn ->
      storage_key = Builds.build_storage_key(project.account.name, project.name, run_id)
      {:ok, %{has_build_download: Tuist.Storage.object_exists?(storage_key, project.account)}}
    end)
  end

  defp build_ci_context(run, selected_account, ci_run_url) when not is_nil(ci_run_url) do
    with "github" <- normalize_ci_provider(Map.get(run, :ci_provider)),
         repository when is_binary(repository) and repository != "" <- Map.get(run, :ci_project_handle),
         workflow_run_id when is_integer(workflow_run_id) <- parse_workflow_run_id(Map.get(run, :ci_run_id)),
         jobs when jobs != [] <- Jobs.list_for_workflow_run(selected_account.id, repository, workflow_run_id),
         runner_job when not is_nil(runner_job) <- matching_build_job(jobs) do
      steps = JobSteps.list_for_job(runner_job.workflow_job_id)
      matched_step = matching_build_step(steps)

      %{
        matched_step: matched_step,
        matched_step_path: RunnerJobLive.step_path(selected_account.name, runner_job, matched_step),
        runner_job: runner_job,
        runner_job_path: RunnerJobLive.path(selected_account.name, runner_job),
        workflow_path: RunnerWorkflowsLive.workflow_path(selected_account.name, runner_job)
      }
    else
      _ -> nil
    end
  end

  defp build_ci_context(_, _, _), do: nil

  defp normalize_ci_provider(provider) when is_binary(provider), do: provider
  defp normalize_ci_provider(provider) when is_atom(provider), do: Atom.to_string(provider)
  defp normalize_ci_provider(_), do: nil

  defp parse_workflow_run_id(value) when is_integer(value) and value > 0, do: value

  defp parse_workflow_run_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {workflow_run_id, ""} when workflow_run_id > 0 -> workflow_run_id
      _ -> nil
    end
  end

  defp parse_workflow_run_id(_), do: nil

  defp matching_build_job(jobs), do: find_ci_job_by_name(jobs, ["build"])
  defp matching_build_step(steps), do: find_ci_step_by_name(steps, ["build"])

  defp find_ci_job_by_name(jobs, needles) do
    Enum.find(jobs, fn job ->
      name = job |> Map.get(:job_name, "") |> String.downcase()
      Enum.any?(needles, &String.contains?(name, &1))
    end)
  end

  defp find_ci_step_by_name(steps, needles) do
    Enum.find(steps, fn step ->
      name = step |> Map.get(:name, "") |> String.downcase()
      Enum.any?(needles, &String.contains?(name, &1))
    end)
  end

  # The Module Cache breakdown lives on the command event that carries the xcode_graph.
  # `tuist test`/`tuist xcodebuild build` builds have it on their own command event (linked by
  # build_run_id). Builds made straight from Xcode have no such command event, so they point at the
  # graph uploaded by the last `tuist generate` via `generation_id`, which is that generate command
  # event's id. The project check guards against a build referencing another project's command event.
  defp binary_cache_command_event(run, command_event) do
    if command_event != nil and Xcode.has_binary_cache_data?(command_event) do
      command_event
    else
      with generation_id when not is_nil(generation_id) <- run.generation_id,
           {:ok, event} <- CommandEvents.get_command_event_by_id(generation_id),
           true <- event.project_id == run.project_id,
           true <- Xcode.has_binary_cache_data?(event) do
        event
      else
        _ -> nil
      end
    end
  end

  @impl true
  def handle_info({:xcode_build_created, build}, socket) do
    if build.id == socket.assigns.run.id do
      {:ok, run} = Builds.get_build(build.id, project_id: build.project_id)

      run =
        run
        |> Tuist.Repo.preload([:ran_by_account, project: [vcs_connection: :github_app_installation]])
        |> Tuist.ClickHouseRepo.preload([:issues, :machine_metrics])

      {:noreply,
       socket
       |> assign(:run, run)
       |> BuildDependencies.assign_snapshot("xcode", run)
       |> assign(:failure_category, Tuist.BuildMetrics.failure_category(run.project_id, "xcode", run.id))
       |> assign(:machine_metrics, run.machine_metrics)
       |> assign_build_data(run)
       |> TuistWeb.BuildTimelineLoader.select_tab(socket.assigns.selected_tab, run)
       |> assign_selected_tab_data(Query.query_params(URI.to_string(socket.assigns.uri)))
       |> assign_timeline(true)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_event, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_params(_params, uri, %{assigns: %{selected_project: project}} = socket) do
    params = Query.query_params(uri)

    if Project.gradle_project?(project) do
      {:noreply, TuistWeb.GradleBuildLive.assign_handle_params(socket, params)}
    else
      handle_params_xcode(params, socket)
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp handle_params_xcode(
         params,
         %{
           assigns: %{
             file_breakdown_available_filters: file_breakdown_available_filters,
             file_breakdown_active_filters: file_breakdown_active_filters,
             module_breakdown_available_filters: module_breakdown_available_filters,
             module_breakdown_active_filters: module_breakdown_active_filters,
             cacheable_tasks_available_filters: cacheable_tasks_available_filters,
             cacheable_tasks_active_filters: cacheable_tasks_active_filters,
             cas_outputs_available_filters: cas_outputs_available_filters,
             cas_outputs_active_filters: cas_outputs_active_filters,
             binary_cache_available_filters: binary_cache_available_filters,
             binary_cache_active_filters: binary_cache_active_filters
           }
         } = socket
       ) do
    uri = URI.new!("?" <> URI.encode_query(params))
    selected_breakdown_tab = params["breakdown-tab"] || "module"
    selected_cache_tab = params["cache-tab"] || "cacheable-tasks"

    selected_tab =
      if params["tab"] == "machine-metrics" and Enum.any?(socket.assigns.machine_metrics, &is_number(&1.offset_ms)),
        do: "timeline",
        else: params["tab"] || "overview"

    socket = TuistWeb.BuildTimelineLoader.select_tab(socket, selected_tab, socket.assigns.run)
    selected_tab = socket.assigns.selected_tab

    available_filters =
      case {selected_tab, selected_breakdown_tab, selected_cache_tab} do
        {"overview", "file", _} -> file_breakdown_available_filters
        {"overview", "module", _} -> module_breakdown_available_filters
        {"xcode-cache", _, "cacheable-tasks"} -> cacheable_tasks_available_filters
        {"xcode-cache", _, "cas-outputs"} -> cas_outputs_available_filters
        {"module-cache", _, _} -> binary_cache_available_filters
        _ -> []
      end

    active_filters =
      case {selected_tab, selected_breakdown_tab, selected_cache_tab} do
        {"overview", "file", _} -> file_breakdown_active_filters
        {"overview", "module", _} -> module_breakdown_active_filters
        {"xcode-cache", _, "cacheable-tasks"} -> cacheable_tasks_active_filters
        {"xcode-cache", _, "cas-outputs"} -> cas_outputs_active_filters
        {"module-cache", _, _} -> binary_cache_active_filters
        _ -> []
      end

    selected_read_latency_type = params["read-latency-type"] || "avg"
    selected_write_latency_type = params["write-latency-type"] || "avg"

    socket =
      socket
      |> assign(:selected_tab, selected_tab)
      |> assign(:uri, uri)
      |> assign(:available_filters, available_filters)
      |> assign(:active_filters, active_filters)
      |> assign(:selected_read_latency_type, selected_read_latency_type)
      |> assign(:selected_write_latency_type, selected_write_latency_type)
      |> assign(:selected_breakdown_tab, selected_breakdown_tab)
      |> assign(:selected_cache_tab, selected_cache_tab)
      |> assign_selected_tab_data(params)
      |> assign_timeline()

    {
      :noreply,
      socket
    }
  end

  def cacheable_task_row_id(key), do: "cacheable-task-" <> Base.url_encode64(key, padding: false)

  defp reset_task_cas_outputs(socket) do
    socket =
      Enum.reduce(socket.assigns.task_cas_outputs_map, socket, fn {key, _}, acc ->
        cancel_async(acc, {:task_cas_outputs, key})
      end)

    socket
    |> assign(:expanded_task_keys, MapSet.new())
    |> assign(:task_cas_outputs_map, %{})
  end

  defp load_task_cas_outputs(socket, key) do
    run_id = socket.assigns.run.id
    state = Map.get(socket.assigns.task_cas_outputs_map, key, %{page: 0, result: AsyncResult.loading()})
    page = state.page + 1
    state = %{state | result: AsyncResult.loading(state.result)}

    socket
    |> cancel_async({:task_cas_outputs, key})
    |> update(:task_cas_outputs_map, &Map.put(&1, key, state))
    |> start_async({:task_cas_outputs, key}, fn ->
      Builds.list_cacheable_task_cas_outputs(run_id, key, page)
    end)
  end

  @impl true
  def handle_async({:task_cas_outputs, key}, outcome, socket) do
    case socket.assigns.task_cas_outputs_map do
      %{^key => state} ->
        state =
          case outcome do
            {:ok, page} ->
              previous_outputs = if state.result.ok?, do: state.result.result.outputs, else: []
              result = AsyncResult.ok(state.result, %{page | outputs: previous_outputs ++ page.outputs})
              %{state | page: state.page + 1, result: result}

            {:exit, reason} ->
              %{state | result: AsyncResult.failed(state.result, {:exit, reason})}
          end

        socket =
          socket
          |> update(:task_cas_outputs_map, &Map.put(&1, key, state))
          |> disable_empty_task_expansion(key, state.result)

        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async(:timeline_log, {:ok, log}, socket) do
    {:noreply, push_event(socket, "timeline-log", %{request_id: socket.assigns.timeline_log_request, log: log})}
  end

  def handle_async(:timeline_log, {:exit, _reason}, socket) do
    {:noreply, push_event(socket, "timeline-log", %{request_id: socket.assigns.timeline_log_request, error: true})}
  end

  def handle_async(:timeline_step, {:ok, step}, socket) do
    {:noreply, push_event(socket, "timeline-step", %{request_id: socket.assigns.timeline_step_request, step: step})}
  end

  def handle_async(:timeline_step, {:exit, _reason}, socket) do
    {:noreply, push_event(socket, "timeline-step", %{request_id: socket.assigns.timeline_step_request, error: true})}
  end

  defp disable_empty_task_expansion(socket, key, %AsyncResult{ok?: true, result: %{outputs: []}}) do
    socket
    |> update(:expanded_task_keys, &MapSet.delete(&1, key))
    |> update(:cacheable_tasks, fn tasks ->
      Enum.map(tasks, fn task ->
        if task.key == key, do: %{task | has_cas_outputs: false}, else: task
      end)
    end)
  end

  defp disable_empty_task_expansion(socket, _key, _result), do: socket

  defp assign_selected_tab_data(socket, params) do
    socket = reset_task_cas_outputs(socket)

    case {socket.assigns.selected_tab, socket.assigns.selected_breakdown_tab, socket.assigns.selected_cache_tab} do
      {"overview", "file", _} ->
        assign_file_breakdown(socket, params)

      {"overview", _, _} ->
        assign_module_breakdown(socket, params)

      {"xcode-cache", _, "cas-outputs"} ->
        socket
        |> assign(:cas_metrics, Builds.cas_output_metrics(socket.assigns.run.id))
        |> assign_cas_outputs(params)

      {"xcode-cache", _, _} ->
        socket
        |> assign(:cas_metrics, Builds.cas_output_metrics(socket.assigns.run.id))
        |> assign(:cacheable_task_latency_metrics, Builds.cacheable_task_latency_metrics(socket.assigns.run.id))
        |> assign_cacheable_tasks(params)

      {"module-cache", _, _} ->
        command_event = socket.assigns.binary_cache_command_event

        socket
        |> assign(:module_cache_metrics, command_event && CommandEvents.module_cache_output_metrics(command_event))
        |> assign_binary_cache(params)

      _ ->
        socket
    end
  end

  defp assign_timeline(socket, force \\ false) do
    TuistWeb.BuildTimelineLoader.assign_timeline(socket, socket.assigns.selected_tab, socket.assigns.run, force)
  end

  @impl true
  def handle_event(event, _params, %{assigns: %{build: %Build{}}} = socket)
      when event in ["load-timeline-log", "load-timeline-step"], do: {:reply, %{error: true}, socket}

  def handle_event("load-timeline", params, socket) do
    TuistWeb.BuildTimelineLoader.handle_event("load-timeline", params, socket)
  end

  def handle_event(
        "load-timeline-step",
        %{"request_id" => request_id, "event_id" => event_id, "direction" => direction, "search" => search},
        socket
      )
      when is_integer(request_id) and
             (is_nil(event_id) or (is_integer(event_id) and event_id >= 0 and event_id <= 9_007_199_254_740_991)) and
             direction in ["next", "previous", "last"] and is_binary(search) do
    run_id = socket.assigns.run.id

    {:noreply,
     socket
     |> cancel_async(:timeline_step)
     |> assign(:timeline_step_request, request_id)
     |> start_async(:timeline_step, fn ->
       Builds.neighbor_build_step(run_id, event_id, direction, search: search)
     end)}
  end

  def handle_event("load-timeline-step", _params, socket), do: {:reply, %{error: true}, socket}

  def handle_event("load-timeline-log", %{"event_id" => event_id, "request_id" => request_id}, socket)
      when is_integer(event_id) and event_id >= 0 and event_id <= 9_007_199_254_740_991 and is_integer(request_id) and
             request_id >= 0 do
    run_id = socket.assigns.run.id

    {:noreply,
     socket
     |> cancel_async(:timeline_log)
     |> assign(:timeline_log_request, request_id)
     |> start_async(:timeline_log, fn -> Builds.build_step_log(run_id, event_id) end)}
  end

  def handle_event("load-timeline-log", _params, socket), do: {:reply, %{error: true}, socket}

  def handle_event("toggle-task-cas-outputs", %{"key" => key}, socket) do
    if socket.assigns.selected_tab == "xcode-cache" and socket.assigns.selected_cache_tab == "cacheable-tasks" and
         Enum.any?(socket.assigns.cacheable_tasks, &(&1.key == key and &1.has_cas_outputs)) do
      if MapSet.member?(socket.assigns.expanded_task_keys, key) do
        {:noreply, update(socket, :expanded_task_keys, &MapSet.delete(&1, key))}
      else
        socket = update(socket, :expanded_task_keys, &MapSet.put(&1, key))

        case socket.assigns.task_cas_outputs_map do
          %{^key => %{result: %{ok?: true}}} -> {:noreply, socket}
          %{^key => %{result: %{loading: loading}}} when not is_nil(loading) -> {:noreply, socket}
          _ -> {:noreply, load_task_cas_outputs(socket, key)}
        end
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("load-more-task-cas-outputs", %{"key" => key}, socket) do
    case socket.assigns.task_cas_outputs_map do
      %{^key => %{result: %{ok?: true, loading: nil, result: %{has_next?: true}}}} ->
        {:noreply, load_task_cas_outputs(socket, key)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("refresh_build", _params, %{assigns: %{run: run}} = socket) do
    {:ok, refreshed_run} = Builds.get_build(run.id, project_id: run.project_id)

    refreshed_run =
      refreshed_run
      |> Tuist.Repo.preload([:ran_by_account, project: [vcs_connection: :github_app_installation]])
      |> Tuist.ClickHouseRepo.preload([:issues, :machine_metrics])

    {:noreply,
     socket
     |> assign(:run, refreshed_run)
     |> assign(
       :failure_category,
       Tuist.BuildMetrics.failure_category(refreshed_run.project_id, "xcode", refreshed_run.id)
     )
     |> assign(:machine_metrics, refreshed_run.machine_metrics)
     |> assign_build_data(refreshed_run)
     |> TuistWeb.BuildTimelineLoader.select_tab(socket.assigns.selected_tab, refreshed_run)
     |> assign_selected_tab_data(Query.query_params(URI.to_string(socket.assigns.uri)))
     |> assign_timeline(true)}
  end

  def handle_event(event, params, %{assigns: %{selected_project: project}} = socket)
      when event in [
             "search-tasks",
             "search-cacheable-tasks",
             "search-configuration-operations",
             "search-artifact-transforms",
             "add_filter",
             "update_filter"
           ] and is_struct(project) do
    if Project.gradle_project?(project) do
      TuistWeb.GradleBuildLive.handle_event(event, params, socket)
    else
      handle_event_xcode(event, params, socket)
    end
  end

  def handle_event(
        "search-file-breakdown",
        %{"search" => search},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{uri.query |> Query.put("file-breakdown-search", search) |> Query.drop("file-breakdown-page")}"
      )

    {:noreply, socket}
  end

  def handle_event(
        "search-module-breakdown",
        %{"search" => search},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{uri.query |> Query.put("module-breakdown-search", search) |> Query.drop("module-breakdown-page")}"
      )

    {:noreply, socket}
  end

  def handle_event(
        "search-cas-outputs",
        %{"search" => search},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{uri.query |> Query.put("cas-outputs-search", search) |> Query.drop("cas-outputs-page")}"
      )

    {:noreply, socket}
  end

  def handle_event(
        "select_read_latency_type",
        %{"type" => type},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{Query.put(uri.query, "read-latency-type", type)}",
        replace: true
      )

    {:noreply, socket}
  end

  def handle_event(
        "select_write_latency_type",
        %{"type" => type},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{Query.put(uri.query, "write-latency-type", type)}",
        replace: true
      )

    {:noreply, socket}
  end

  def handle_event(
        "search-binary-cache",
        %{"search" => search},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} = socket
      ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{uri.query |> Query.put("binary-cache-filter", search) |> Query.put("binary-cache-page", "1")}"
      )

    {:noreply, socket}
  end

  defp handle_event_xcode(
         "search-cacheable-tasks",
         %{"search" => search},
         %{assigns: %{selected_account: selected_account, selected_project: selected_project, run: run, uri: uri}} =
           socket
       ) do
    socket =
      push_patch(
        socket,
        to:
          "/#{selected_account.name}/#{selected_project.name}/builds/build-runs/#{run.id}?#{uri.query |> Query.put("cacheable-tasks-search", search) |> Query.drop("cacheable-tasks-page")}"
      )

    {:noreply, socket}
  end

  defp handle_event_xcode("add_filter", %{"value" => filter_id}, socket) do
    updated_params =
      filter_id
      |> Filter.Operations.add_filter_to_query(socket)
      |> maybe_reset_filter_page([filter_id])

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/builds/build-runs/#{socket.assigns.run.id}?#{updated_params}"
     )
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  defp handle_event_xcode("update_filter", params, socket) do
    updated_query_params =
      params
      |> Filter.Operations.update_filters_in_query(socket)
      |> maybe_reset_filter_page(Filter.Operations.payload_filter_ids(params))

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/builds/build-runs/#{socket.assigns.run.id}?#{updated_query_params}"
     )
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  defp maybe_reset_filter_page(params, filter_ids) do
    if "binary_cache_hit" in filter_ids, do: Map.put(params, "binary-cache-page", "1"), else: params
  end

  defp file_breakdown_filters(run, params, available_filters, search) do
    base_filters =
      [
        %{field: :build_run_id, op: :==, value: run.id}
      ] ++
        Filter.Operations.convert_filters_to_flop(Filter.Operations.decode_filters_from_query(params, available_filters))

    if search && search != "" do
      base_filters ++
        [
          %{field: :path, op: :like, value: search}
        ]
    else
      base_filters
    end
  end

  defp module_breakdown_filters(run, params, available_filters, search) do
    base_filters =
      [%{field: :build_run_id, op: :==, value: run.id}] ++
        Filter.Operations.convert_filters_to_flop(Filter.Operations.decode_filters_from_query(params, available_filters))

    if search && search != "" do
      base_filters ++
        [
          %{field: :name, op: :like, value: search}
        ]
    else
      base_filters
    end
  end

  defp file_breakdown_order_by(sort_by) do
    case sort_by do
      "compilation-duration" -> [:compilation_duration, :path]
      "file" -> [:path]
      _ -> [:compilation_duration, :path]
    end
  end

  defp assign_file_breakdown(
         %{assigns: %{run: run, file_breakdown_available_filters: available_filters}} = socket,
         params
       ) do
    file_breakdown_search = params["file-breakdown-search"] || ""
    file_breakdown_sort_by = params["file-breakdown-sort-by"] || "compilation-duration"

    default_sort_order =
      case file_breakdown_sort_by do
        "file" -> "asc"
        _ -> "desc"
      end

    file_breakdown_sort_order = params["file-breakdown-sort-order"] || default_sort_order

    file_breakdown_page = Query.bounded_page(params["file-breakdown-page"])

    flop_filters = file_breakdown_filters(run, params, available_filters, file_breakdown_search)

    order_by = file_breakdown_order_by(file_breakdown_sort_by)

    order_directions = map_sort_order(file_breakdown_sort_order)

    options = %{
      filters: flop_filters,
      order_by: order_by,
      order_directions: order_directions,
      page: file_breakdown_page,
      page_size: 20
    }

    {files, files_meta} = Builds.list_build_files(options)

    filters =
      Filter.Operations.decode_filters_from_query(params, available_filters)

    socket
    |> assign(:file_breakdown_search, file_breakdown_search)
    |> assign(
      :file_breakdown_files,
      files
    )
    |> assign(:file_breakdown_page, file_breakdown_page)
    |> assign(:file_breakdown_sort_by, file_breakdown_sort_by)
    |> assign(:file_breakdown_sort_order, file_breakdown_sort_order)
    |> assign(:file_breakdown_files_meta, files_meta)
    |> assign(:file_breakdown_active_filters, filters)
  end

  defp map_sort_order(sort_order) do
    case sort_order do
      "asc" -> [:asc]
      "desc" -> [:desc]
      _ -> [:desc]
    end
  end

  defp module_breakdown_order_by(module_breakdown_sort_by) do
    case module_breakdown_sort_by do
      "build-duration" -> [:build_duration, :name]
      "compilation-duration" -> [:compilation_duration, :name]
      "name" -> [:name]
      _ -> [:name]
    end
  end

  defp cacheable_tasks_order_by(cacheable_tasks_sort_by) do
    case cacheable_tasks_sort_by do
      "description" -> [:description, :key]
      "key" -> [:key]
      _ -> [:description, :key]
    end
  end

  defp assign_module_breakdown(
         %{assigns: %{run: run, module_breakdown_available_filters: available_filters}} = socket,
         params
       ) do
    module_breakdown_search = params["module-breakdown-search"] || ""
    module_breakdown_sort_by = params["module-breakdown-sort-by"] || "name"

    default_sort_order =
      case module_breakdown_sort_by do
        "name" -> "asc"
        _ -> "desc"
      end

    module_breakdown_sort_order = params["module-breakdown-sort-order"] || default_sort_order

    module_breakdown_page = Query.bounded_page(params["module-breakdown-page"])

    flop_filters =
      module_breakdown_filters(run, params, available_filters, module_breakdown_search)

    order_by = module_breakdown_order_by(module_breakdown_sort_by)

    order_directions = map_sort_order(module_breakdown_sort_order)

    options = %{
      filters: flop_filters,
      order_by: order_by,
      order_directions: order_directions,
      page: module_breakdown_page,
      page_size: 20
    }

    {modules, modules_meta} = Builds.list_build_targets(options)

    filters =
      Filter.Operations.decode_filters_from_query(params, available_filters)

    socket
    |> assign(:module_breakdown_search, module_breakdown_search)
    |> assign(
      :module_breakdown_modules,
      modules
    )
    |> assign(:module_breakdown_page, module_breakdown_page)
    |> assign(:module_breakdown_sort_by, module_breakdown_sort_by)
    |> assign(:module_breakdown_sort_order, module_breakdown_sort_order)
    |> assign(:module_breakdown_modules_meta, modules_meta)
    |> assign(:module_breakdown_active_filters, filters)
  end

  attr(:issues, :list, required: true)
  attr(:path, :string, required: true)
  attr(:run, :map, required: true)
  attr(:type, :string, required: true, values: ~w(error warning))

  def issue_card(assigns) do
    ~H"""
    <div
      id={"#{@path |> String.replace("/", "-")}-issue-collapsible"}
      phx-hook="NooraCollapsible"
      data-part="collapsible"
      data-state="closed"
      data-type={@type}
      class="issue-card"
    >
      <div data-part="root">
        <div data-part="trigger">
          <div data-part="header">
            <div data-part="icon">
              <%= if @type == "error" do %>
                <.alert_circle />
              <% else %>
                <.alert_hexagon />
              <% end %>
            </div>
            <div data-part="title-and-subtitle">
              <h3 data-part="title">
                {issue_title_for_type(hd(@issues), @run, @type)}
              </h3>
              <span :if={hd(@issues).target != "" || hd(@issues).project != ""} data-part="subtitle">
                {[hd(@issues).target, hd(@issues).project]
                |> Enum.filter(&(&1 != ""))
                |> Enum.join(" • ")}
              </span>
            </div>
            <.badge
              label={format_number(Enum.count(@issues))}
              color={if @type == "error", do: "destructive", else: "warning"}
              style="light-fill"
              size="medium"
            />
          </div>
          <.ghost_button data-part="closed-collapsible-button" variant="secondary" size="medium">
            <.chevron_down />
          </.ghost_button>
          <.ghost_button data-part="open-collapsible-button" variant="secondary" size="medium">
            <.chevron_up />
          </.ghost_button>
        </div>
        <div data-part="content" data-state="closed" )>
          <%= for issue <- @issues do %>
            <span data-part="issue">
              {issue_message(issue, @run)}
            </span>
          <% end %>
        </div>
      </div>
    </div>
    """
  end

  defp issue_title(title, issue, run) do
    if not is_nil(issue.path) and issue.path != "" and String.contains?(title, issue.path) and
         not is_nil(run.project.vcs_connection) and
         run.project.vcs_connection.provider == :github and run.git_commit_sha not in [nil, ""] do
      href =
        "https://github.com/#{run.project.vcs_connection.repository_full_handle}/blob/#{run.git_commit_sha}/#{issue.path}"

      # The title, path, and commit SHA come from the client, so escape them
      # before building the link.
      title
      |> escape()
      |> String.replace(escape(issue.path), ~s(<a href="#{escape(href)}" target="_blank">#{escape(issue.path)}</a>))
      |> raw()
    else
      title
    end
  end

  defp issue_message(issue, run) do
    if not is_nil(issue.path) and issue.path != "" and
         not is_nil(run.project.vcs_connection) and
         run.project.vcs_connection.provider == :github and run.git_commit_sha not in [nil, ""] do
      location = "#{issue.path}#L#{issue.starting_line}"

      href =
        "https://github.com/#{run.project.vcs_connection.repository_full_handle}/blob/#{run.git_commit_sha}/#{location}"

      # The path comes from the client, so escape it before building the link.
      # translated_html/2 escapes the message.
      translated_html(&dgettext("dashboard_builds", "%{message} in %{link}", &1),
        message: issue.message,
        link: raw(~s(<a href="#{escape(href)}" target="_blank">#{escape(location)}</a>))
      )
    else
      issue.message
    end
  end

  defp escape(value), do: value |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp issue_title_for_type(issue, run, type) do
    title =
      case {type, issue.step_type} do
        {"error", "c_compilation"} ->
          dgettext("dashboard_builds", "Failed compiling C file %{path}", path: issue.path)

        {"error", "swift_compilation"} ->
          dgettext("dashboard_builds", "Failed compiling Swift file %{path}", path: issue.path)

        {"error", "script_execution"} ->
          dgettext("dashboard_builds", "Failed executing script %{script_name}", script_name: issue.path)

        {"error", "create_static_library"} ->
          dgettext("dashboard_builds", "Failed creating static library %{path}", path: issue.path)

        {"error", "linker"} ->
          dgettext("dashboard_builds", "Failed linking %{path}", path: issue.path)

        {"error", "copy_swift_libs"} ->
          dgettext("dashboard_builds", "Failed copying Swift libraries %{path}", path: issue.path)

        {"error", "compile_assets_catalog"} ->
          dgettext("dashboard_builds", "Failed compiling assets catalog %{path}", path: issue.path)

        {"error", "compile_storyboard"} ->
          dgettext("dashboard_builds", "Failed compiling storyboard %{path}", path: issue.path)

        {"error", "write_auxiliary_file"} ->
          dgettext("dashboard_builds", "Failed writing auxiliary file %{path}", path: issue.path)

        {"error", "link_storyboards"} ->
          dgettext("dashboard_builds", "Failed linking storyboards %{path}", path: issue.path)

        {"error", "copy_resource_file"} ->
          dgettext("dashboard_builds", "Failed copying resource file %{path}", path: issue.path)

        {"error", "merge_swift_module"} ->
          dgettext("dashboard_builds", "Failed merging Swift module %{path}", path: issue.path)

        {"error", "xib_compilation"} ->
          dgettext("dashboard_builds", "Failed compiling XIB file %{path}", path: issue.path)

        {"error", "swift_aggregated_compilation"} ->
          dgettext("dashboard_builds", "Failed compiling Swift file %{path}", path: issue.path)

        {"error", "precompile_bridging_header"} ->
          dgettext("dashboard_builds", "Failed precompiling bridging header %{path}", path: issue.path)

        {"error", "validate_embedded_binary"} ->
          dgettext("dashboard_builds", "Failed validating embedded binary %{path}", path: issue.path)

        {"error", "validate"} ->
          dgettext("dashboard_builds", "Failed validating %{path}", path: issue.path)

        {"error", "other"} ->
          if is_nil(issue.path) or issue.path == "" do
            issue.title
          else
            dgettext("dashboard_builds", "Failed processing %{path}", path: issue.path)
          end

        {"warning", "c_compilation"} ->
          dgettext("dashboard_builds", "Warning when compiling C file %{path}", path: issue.path)

        {"warning", "swift_compilation"} ->
          dgettext("dashboard_builds", "Warning when compiling Swift file %{path}", path: issue.path)

        {"warning", "script_execution"} ->
          dgettext("dashboard_builds", "Warning when executing script %{script_name}", script_name: issue.path)

        {"warning", "create_static_library"} ->
          dgettext("dashboard_builds", "Warning when creating static library %{path}", path: issue.path)

        {"warning", "linker"} ->
          dgettext("dashboard_builds", "Warning when linking %{path}", path: issue.path)

        {"warning", "copy_swift_libs"} ->
          dgettext("dashboard_builds", "Warning when copying Swift libraries %{path}", path: issue.path)

        {"warning", "compile_assets_catalog"} ->
          dgettext("dashboard_builds", "Warning when compiling assets catalog %{path}", path: issue.path)

        {"warning", "compile_storyboard"} ->
          dgettext("dashboard_builds", "Warning when compiling storyboard %{path}", path: issue.path)

        {"warning", "write_auxiliary_file"} ->
          dgettext("dashboard_builds", "Warning when writing auxiliary file %{path}", path: issue.path)

        {"warning", "link_storyboards"} ->
          dgettext("dashboard_builds", "Warning when linking storyboards %{path}", path: issue.path)

        {"warning", "copy_resource_file"} ->
          dgettext("dashboard_builds", "Warning when copying resource file %{path}", path: issue.path)

        {"warning", "merge_swift_module"} ->
          dgettext("dashboard_builds", "Warning when merging Swift module %{path}", path: issue.path)

        {"warning", "xib_compilation"} ->
          dgettext("dashboard_builds", "Warning when compiling XIB file %{path}", path: issue.path)

        {"warning", "swift_aggregated_compilation"} ->
          dgettext("dashboard_builds", "Warning when compiling Swift file %{path}", path: issue.path)

        {"warning", "precompile_bridging_header"} ->
          dgettext("dashboard_builds", "Warning when precompiling bridging header %{path}", path: issue.path)

        {"warning", "validate_embedded_binary"} ->
          dgettext("dashboard_builds", "Warning when validating embedded binary %{path}", path: issue.path)

        {"warning", "validate"} ->
          dgettext("dashboard_builds", "Warning when validating %{path}", path: issue.path)

        {"warning", "other"} ->
          if is_nil(issue.path) or issue.path == "" do
            issue.title
          else
            dgettext("dashboard_builds", "Warning when processing %{path}", path: issue.path)
          end
      end

    issue_title(title, issue, run)
  end

  def file_breakdown_column_patch_sort(
        %{uri: uri, file_breakdown_sort_by: file_breakdown_sort_by, file_breakdown_sort_order: file_breakdown_sort_order} =
          _assigns,
        column_value
      ) do
    sort_order =
      case {file_breakdown_sort_by == column_value, file_breakdown_sort_order} do
        {true, "asc"} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "asc"
      end

    "?#{uri.query |> Query.put("file-breakdown-sort-by", column_value) |> Query.put("file-breakdown-sort-order", sort_order) |> Query.drop("file-breakdown-page")}"
  end

  def file_breakdown_dropdown_item_patch_sort(file_breakdown_sort_by, uri) do
    query =
      uri.query
      |> Query.put("file-breakdown-sort-by", file_breakdown_sort_by)
      |> Query.drop("file-breakdown-page")
      |> Query.drop("file-breakdown-sort-order")

    "?#{query}"
  end

  def module_breakdown_column_patch_sort(
        %{
          uri: uri,
          module_breakdown_sort_by: module_breakdown_sort_by,
          module_breakdown_sort_order: module_breakdown_sort_order
        } = _assigns,
        column_value
      ) do
    sort_order =
      case {module_breakdown_sort_by == column_value, module_breakdown_sort_order} do
        {true, "asc"} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "asc"
      end

    "?#{uri.query |> Query.put("module-breakdown-sort-by", column_value) |> Query.put("module-breakdown-sort-order", sort_order) |> Query.drop("module-breakdown-page")}"
  end

  def module_breakdown_dropdown_item_patch_sort(module_breakdown_sort_by, uri) do
    query =
      uri.query
      |> Query.put("module-breakdown-sort-by", module_breakdown_sort_by)
      |> Query.drop("module-breakdown-page")
      |> Query.drop("module-breakdown-sort-order")

    "?#{query}"
  end

  def cacheable_tasks_column_patch_sort(
        %{
          uri: uri,
          cacheable_tasks_sort_by: cacheable_tasks_sort_by,
          cacheable_tasks_sort_order: cacheable_tasks_sort_order
        } = _assigns,
        column_value
      ) do
    sort_order =
      case {cacheable_tasks_sort_by == column_value, cacheable_tasks_sort_order} do
        {true, "asc"} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "asc"
      end

    "?#{uri.query |> Query.put("cacheable-tasks-sort-by", column_value) |> Query.put("cacheable-tasks-sort-order", sort_order) |> Query.drop("cacheable-tasks-page")}"
  end

  defp define_file_breakdown_filters do
    [
      %Filter.Filter{
        id: "file_breakdown_compilation_duration",
        field: :compilation_duration,
        display_name: dgettext("dashboard_builds", "Compilation duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "file_breakdown_target",
        field: :target,
        display_name: dgettext("dashboard_builds", "Target"),
        placeholder: dgettext("dashboard_builds", "Enter target"),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "file_breakdown_project",
        field: :project,
        display_name: dgettext("dashboard_builds", "Project"),
        placeholder: dgettext("dashboard_builds", "Enter project"),
        type: :text,
        operator: :=~,
        value: ""
      }
    ]
  end

  defp define_module_breakdown_filters do
    [
      %Filter.Filter{
        id: "module_breakdown_build_duration",
        field: :build_duration,
        display_name: dgettext("dashboard_builds", "Build duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "module_breakdown_compilation_duration",
        field: :compilation_duration,
        display_name: dgettext("dashboard_builds", "Compilation duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "module_breakdown_name",
        field: :name,
        display_name: dgettext("dashboard_builds", "Name"),
        placeholder: dgettext("dashboard_builds", "Enter name"),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "module_breakdown_project",
        field: :project,
        display_name: dgettext("dashboard_builds", "Project"),
        placeholder: dgettext("dashboard_builds", "Enter project"),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "status",
        field: :status,
        display_name: dgettext("dashboard_builds", "Status"),
        searchable: false,
        type: :option,
        options: ["success", "failure"],
        options_display_names: %{
          "success" => dgettext("dashboard_builds", "Passed"),
          "failure" => dgettext("dashboard_builds", "Failed")
        },
        operator: :==,
        value: nil
      }
    ]
  end

  defp assign_cacheable_tasks(
         %{assigns: %{run: run, cacheable_tasks_available_filters: available_filters}} = socket,
         params
       ) do
    cacheable_tasks_search = params["cacheable-tasks-search"] || ""
    cacheable_tasks_sort_by = params["cacheable-tasks-sort-by"] || "description"

    default_sort_order =
      case cacheable_tasks_sort_by do
        "description" -> "desc"
        "key" -> "desc"
        _ -> "desc"
      end

    cacheable_tasks_sort_order = params["cacheable-tasks-sort-order"] || default_sort_order

    cacheable_tasks_page = Query.bounded_page(params["cacheable-tasks-page"])

    flop_filters = cacheable_tasks_filters(run, params, available_filters, cacheable_tasks_search)

    order_by = cacheable_tasks_order_by(cacheable_tasks_sort_by)

    order_directions = map_sort_order(cacheable_tasks_sort_order)

    options = %{
      filters: flop_filters,
      page: cacheable_tasks_page,
      page_size: 50,
      order_by: order_by,
      order_directions: order_directions
    }

    {:ok, {tasks, tasks_meta}} =
      cached_build_run_query(run.id, :cacheable_task_summaries, options, fn ->
        Builds.list_cacheable_tasks(options, include_cas_output_node_ids: false)
      end)

    filters =
      Filter.Operations.decode_filters_from_query(params, available_filters)

    socket
    |> assign(:cacheable_tasks_search, cacheable_tasks_search)
    |> assign(:cacheable_tasks, tasks)
    |> assign(:cacheable_tasks_page, cacheable_tasks_page)
    |> assign(:cacheable_tasks_meta, tasks_meta)
    |> assign(:cacheable_tasks_active_filters, filters)
    |> assign(:cacheable_tasks_sort_by, cacheable_tasks_sort_by)
    |> assign(:cacheable_tasks_sort_order, cacheable_tasks_sort_order)
    |> preload_task_cas_outputs()
  end

  defp preload_task_cas_outputs(socket) do
    if connected?(socket) do
      socket.assigns.cacheable_tasks
      |> Enum.filter(& &1.has_cas_outputs)
      |> Enum.reduce(socket, fn task, acc -> load_task_cas_outputs(acc, task.key) end)
    else
      socket
    end
  end

  # Wraps ClickHouse-heavy Flop-driven queries the public build-run
  # dashboard fires (a `SELECT ...` plus a `count(*)` per request) in a
  # short-TTL cache. A scraper walking every permutation of
  # `page × sort_by × sort_order × filter` on these paths otherwise
  # pins the ClickHouse connection pool — see the residential-proxy
  # incident captured in Hive issue 58c2dd00-c05e-5cee-91e7-d28ef9b16f08.
  # Build-run data is effectively immutable once the run finishes, so
  # anonymous browsing can safely sit on a 30-second stale window in
  # exchange for collapsing the scraper's Cartesian query storm into
  # one query per unique aggregate.
  #
  # See `TuistWeb.TestRunLive.cached_run_query/4` for why the key is a
  # list with a SHA-256 flop_params fragment rather than a tuple with
  # a phash2.
  defp cached_build_run_query(run_id, tab, flop_params, func) do
    cache_key = [
      :build_run_flop,
      run_id,
      tab,
      :sha256 |> :crypto.hash(:erlang.term_to_binary(flop_params)) |> Base.url_encode64(padding: false)
    ]

    Tuist.KeyValueStore.get_or_update(
      cache_key,
      [ttl: to_timeout(second: 30), locking: false],
      func
    )
  end

  defp cacheable_tasks_filters(run, params, available_filters, search) do
    base_filters =
      [%{field: :build_run_id, op: :==, value: run.id}] ++
        (params
         |> Filter.Operations.decode_filters_from_query(available_filters)
         |> Filter.Operations.convert_filters_to_flop()
         |> Enum.map(&remap_cacheable_task_type_field/1))

    if search && search != "" do
      base_filters ++
        [
          %{field: :key, op: :like, value: search}
        ]
    else
      base_filters
    end
  end

  defp define_cacheable_tasks_filters do
    cacheable_task_type_options = ["clang", "swift"]

    [
      %Filter.Filter{
        id: "cacheable_task_type",
        field: :type,
        display_name: dgettext("dashboard_builds", "Type"),
        searchable: false,
        type: :option,
        options: cacheable_task_type_options,
        options_display_names: %{
          "clang" => "Clang",
          "swift" => "Swift"
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "status",
        field: :status,
        display_name: dgettext("dashboard_builds", "Hit"),
        searchable: false,
        type: :option,
        options: ["hit_local", "hit_remote", "miss"],
        options_display_names: %{
          "hit_local" => dgettext("dashboard_builds", "Local"),
          "hit_remote" => dgettext("dashboard_builds", "Remote"),
          "miss" => dgettext("dashboard_builds", "Missed")
        },
        operator: :==,
        value: nil
      }
    ]
  end

  defp define_cas_outputs_filters do
    cas_output_type_options = CASOutput.valid_types() |> List.delete("unknown") |> Enum.sort()

    [
      %Filter.Filter{
        id: "operation",
        field: :operation,
        display_name: dgettext("dashboard_builds", "Status"),
        searchable: false,
        type: :option,
        options: ["download", "upload"],
        options_display_names: %{
          "download" => dgettext("dashboard_builds", "Download"),
          "upload" => dgettext("dashboard_builds", "Upload")
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "cas_output_type",
        field: :type,
        display_name: dgettext("dashboard_builds", "Type"),
        type: :option,
        options: cas_output_type_options,
        options_display_names: Map.new(cas_output_type_options, &{&1, &1}),
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "cas_output_size",
        field: :size,
        display_name: dgettext("dashboard_builds", "Size (MB)"),
        type: :number,
        unit: :megabytes,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "cas_output_compressed_size",
        field: :compressed_size,
        display_name: dgettext("dashboard_builds", "Compressed Size (MB)"),
        type: :number,
        unit: :megabytes,
        operator: :>,
        value: ""
      }
    ]
  end

  defp cas_outputs_filters(run, params, available_filters, search) do
    base_filters =
      [%{field: :build_run_id, op: :==, value: run.id}] ++
        (params
         |> Filter.Operations.decode_filters_from_query(available_filters)
         |> Filter.Operations.convert_filters_to_flop()
         |> Enum.map(&convert_mb_to_bytes/1)
         |> Enum.map(&remap_cas_output_type_field/1))

    if search && search != "" do
      base_filters ++
        [
          %{field: :node_id, op: :like, value: search}
        ]
    else
      base_filters
    end
  end

  defp convert_mb_to_bytes(%{field: field, value: value} = filter) when field in [:size, :compressed_size] do
    case parse_number(value) do
      nil -> filter
      number -> %{filter | value: trunc(number * 1024 * 1024)}
    end
  end

  defp convert_mb_to_bytes(filter), do: filter

  defp remap_cas_output_type_field(%{field: :cas_output_type} = filter) do
    %{filter | field: :type}
  end

  defp remap_cas_output_type_field(filter), do: filter

  defp remap_cacheable_task_type_field(%{field: :cacheable_task_type} = filter) do
    %{filter | field: :type}
  end

  defp remap_cacheable_task_type_field(filter), do: filter

  defp parse_number(value) when is_number(value), do: value

  defp parse_number(value) when is_binary(value) do
    case Float.parse(value) do
      {number, _} -> number
      :error -> nil
    end
  end

  defp parse_number(_), do: nil

  defp cas_outputs_order_by(sort_by) do
    case sort_by do
      "node-id" -> [:node_id]
      "size" -> [:size, :node_id]
      "compressed-size" -> [:compressed_size, :node_id]
      _ -> [:compressed_size, :node_id]
    end
  end

  defp assign_cas_outputs(%{assigns: %{run: run, cas_outputs_available_filters: available_filters}} = socket, params) do
    cas_outputs_search = params["cas-outputs-search"] || ""
    cas_outputs_sort_by = params["cas-outputs-sort-by"] || "compressed-size"

    default_sort_order =
      case cas_outputs_sort_by do
        "node-id" -> "asc"
        _ -> "desc"
      end

    cas_outputs_sort_order = params["cas-outputs-sort-order"] || default_sort_order

    cas_outputs_page = Query.bounded_page(params["cas-outputs-page"])

    flop_filters = cas_outputs_filters(run, params, available_filters, cas_outputs_search)

    order_by = cas_outputs_order_by(cas_outputs_sort_by)

    order_directions = map_sort_order(cas_outputs_sort_order)

    options = %{
      filters: flop_filters,
      page: cas_outputs_page,
      page_size: 50,
      order_by: order_by,
      order_directions: order_directions
    }

    {outputs, outputs_meta} = Builds.list_cas_outputs(options)

    filters =
      Filter.Operations.decode_filters_from_query(params, available_filters)

    socket
    |> assign(:cas_outputs_search, cas_outputs_search)
    |> assign(:cas_outputs, outputs)
    |> assign(:cas_outputs_page, cas_outputs_page)
    |> assign(:cas_outputs_meta, outputs_meta)
    |> assign(:cas_outputs_active_filters, filters)
    |> assign(:cas_outputs_sort_by, cas_outputs_sort_by)
    |> assign(:cas_outputs_sort_order, cas_outputs_sort_order)
  end

  def cas_outputs_column_patch_sort(
        %{uri: uri, cas_outputs_sort_by: cas_outputs_sort_by, cas_outputs_sort_order: cas_outputs_sort_order} = _assigns,
        column_value
      ) do
    sort_order =
      case {cas_outputs_sort_by == column_value, cas_outputs_sort_order} do
        {true, "asc"} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "asc"
      end

    "?#{uri.query |> Query.put("cas-outputs-sort-by", column_value) |> Query.put("cas-outputs-sort-order", sort_order) |> Query.drop("cas-outputs-page")}"
  end

  def cas_outputs_dropdown_item_patch_sort(cas_outputs_sort_by, uri) do
    query =
      uri.query
      |> Query.put("cas-outputs-sort-by", cas_outputs_sort_by)
      |> Query.drop("cas-outputs-page")
      |> Query.drop("cas-outputs-sort-order")

    "?#{query}"
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def cache_chart_border_radius(local_hits, remote_hits, misses, category) do
    has_local = local_hits > 0
    has_remote = remote_hits > 0
    has_misses = misses > 0

    case category do
      :local when has_local ->
        if not has_remote and not has_misses do
          [6, 6, 6, 6]
        else
          [6, 0, 0, 6]
        end

      :remote when has_remote ->
        cond do
          not has_local and not has_misses -> [6, 6, 6, 6]
          not has_local and not has_misses -> [6, 6, 6, 6]
          not has_local and has_misses -> [6, 0, 0, 6]
          has_local and not has_misses -> [0, 6, 6, 0]
          true -> [0, 0, 0, 0]
        end

      :misses when has_misses ->
        if not has_local and not has_remote do
          [6, 6, 6, 6]
        else
          [0, 6, 6, 0]
        end

      _ ->
        [0, 0, 0, 0]
    end
  end

  defp define_binary_cache_filters do
    [
      %Filter.Filter{
        id: "binary_cache_hit",
        field: :binary_cache_hit,
        display_name: dgettext("dashboard_builds", "Hit"),
        searchable: false,
        type: :option,
        options: [:local, :remote, :miss],
        options_display_names: %{
          remote: dgettext("dashboard_builds", "Remote"),
          local: dgettext("dashboard_builds", "Local"),
          miss: dgettext("dashboard_builds", "Missed")
        },
        operator: :==,
        value: nil
      }
    ]
  end

  defp assign_binary_cache(
         %{
           assigns: %{
             selected_tab: "module-cache",
             binary_cache_command_event: command_event,
             binary_cache_available_filters: available_filters
           }
         } = socket,
         params
       )
       when not is_nil(command_event) do
    page = Query.bounded_page(params["binary-cache-page"])
    sort_by = params["binary-cache-sort-by"] || "name"
    sort_order = Atom.to_string(Query.sort_order(params["binary-cache-sort-order"], :asc))
    filter_text = params["binary-cache-filter"] || ""

    filters = Filter.Operations.decode_filters_from_query(params, available_filters)

    flop_params = %{
      filters: build_binary_cache_flop_filters(filter_text, filters),
      page: page,
      page_size: @binary_cache_page_size,
      order_by: [ensure_binary_cache_sort_by(sort_by)],
      order_directions: [Query.sort_order(sort_order, :asc)]
    }

    {filtered_analytics, meta} = Xcode.binary_cache_analytics(command_event, flop_params)
    counts = Xcode.binary_cache_counts(command_event)
    analytics = Map.merge(filtered_analytics, counts)

    socket
    |> assign(:binary_cache_analytics, analytics)
    |> assign(:binary_cache_page_count, meta.total_pages)
    |> assign(:binary_cache_page, page)
    |> assign(:binary_cache_sort_by, sort_by)
    |> assign(:binary_cache_sort_order, sort_order)
    |> assign(:binary_cache_filter, filter_text)
    |> assign(:binary_cache_active_filters, filters)
  end

  defp assign_binary_cache(%{assigns: %{binary_cache_available_filters: available_filters}} = socket, params) do
    filters = Filter.Operations.decode_filters_from_query(params, available_filters)

    socket
    |> assign(:binary_cache_page, Query.bounded_page(params["binary-cache-page"]))
    |> assign(:binary_cache_sort_by, params["binary-cache-sort-by"] || "name")
    |> assign(:binary_cache_sort_order, Atom.to_string(Query.sort_order(params["binary-cache-sort-order"], :asc)))
    |> assign(:binary_cache_filter, params["binary-cache-filter"] || "")
    |> assign(:binary_cache_active_filters, filters)
  end

  defp build_binary_cache_flop_filters(filter_text, filters) do
    text_filters =
      if filter_text == "" do
        []
      else
        [%{field: :name, op: :=~, value: filter_text}]
      end

    filter_flop_filters =
      filters
      |> Enum.map(fn filter ->
        case filter.id do
          "binary_cache_hit" ->
            %{filter | value: if(filter.value, do: Atom.to_string(filter.value))}

          _ ->
            filter
        end
      end)
      |> Filter.Operations.convert_filters_to_flop()

    text_filters ++ filter_flop_filters
  end

  defp ensure_binary_cache_sort_by("name"), do: :name
  defp ensure_binary_cache_sort_by(_), do: :name
end
