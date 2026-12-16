defmodule TuistWeb.TestRunLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Helpers.AttachmentHelpers
  import TuistWeb.Helpers.FailureMessage
  import TuistWeb.Helpers.StackFrames
  import TuistWeb.Helpers.TestLabels
  import TuistWeb.Helpers.VCSLinks
  import TuistWeb.Previews.PlatformIcon
  import TuistWeb.Runs.CIContextCard
  import TuistWeb.Runs.CIProviderIcon
  import TuistWeb.Runs.ModuleCacheTab
  import TuistWeb.Runs.PullRequestButton
  import TuistWeb.Runs.RanByBadge
  import TuistWeb.Runs.SelectiveTestingTab

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.Bazel
  alias Tuist.ClickHouseRepo
  alias Tuist.CommandEvents
  alias Tuist.Projects
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.JobSteps
  alias Tuist.Shards.ShardPlan
  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Selections
  alias Tuist.Tests.StressNewTests
  alias Tuist.Tests.TestRunDestination
  alias Tuist.Xcode
  alias TuistWeb.Coverage.Components, as: CoverageComponents
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.RunnerJobLive
  alias TuistWeb.RunnerWorkflowsLive
  alias TuistWeb.TestSelection.RunTab
  alias TuistWeb.Utilities.Query

  @table_page_size 20
  @flaky_runs_page_size 20
  @overview_flaky_groups_count 4

  # A run finishing on the isolated, non-clustered xcresult-processor pushes its
  # completion through BroadcastTestCreatedWorker, and web-origin runs broadcast
  # in process, but either can be missed. Poll while the run is in any transient
  # state so a connected viewer's spinner clears on its own, then do one delayed
  # refresh after it settles so buffered ClickHouse rows have had time to land.
  @transient_statuses ~w(processing in_progress)
  @run_poll_interval to_timeout(second: 5)
  @settle_delay to_timeout(second: 5)

  @doc """
  A test run's page opened from `from`, the path and query of the page
  linking to it (`@current_path_and_query`), whose back button leads back
  there (`back/3`). `query` adds the run page's own parameters, such as its tab.
  """
  def href(account, project, test_run_id, from, query \\ []) do
    "/#{account.name}/#{project.name}/tests/test-runs/#{test_run_id}?" <> URI.encode_query(query ++ [from: from])
  end

  @doc """
  Where a test run's back button leads: the page it was opened from, named
  for what it is, when `from` is one of the project's pages, and the Test
  Runs page otherwise. Only a relative path under the project is followed,
  so a crafted link can't lead anywhere else.
  """
  def back(from, account, project) do
    base = project_path(account, project)

    case origin(from, account, project) do
      nil ->
        %{label: dgettext("dashboard_tests", "Test Runs"), href: base <> "/tests/test-runs"}

      from ->
        segments =
          from |> URI.parse() |> Map.fetch!(:path) |> String.replace_prefix(base, "") |> String.split("/", trim: true)

        %{label: back_label(segments, from, account, project), href: from}
    end
  end

  @doc """
  Where a page under a test run (one of its test case runs, or a test its
  selection skipped) leads back to the run: the run's page as it was shown
  when `from` is that page, so its tab and its own back button are kept, and
  the run's page with `query` otherwise.
  """
  def run_back_href(from, account, project, test_run_id, query \\ []) do
    path = "#{project_path(account, project)}/tests/test-runs/#{test_run_id}"
    from = origin(from, account, project)

    cond do
      from && URI.parse(from).path == path -> from
      query == [] -> path
      true -> path <> "?" <> URI.encode_query(query)
    end
  end

  defp origin(from, account, project) when is_binary(from) do
    base = project_path(account, project)

    case URI.parse(from) do
      %URI{scheme: nil, host: nil, path: path} when is_binary(path) ->
        if (path == base or String.starts_with?(path, base <> "/")) and not String.contains?(from, ["//", "\\"]),
          do: from

      _ ->
        nil
    end
  end

  defp origin(_from, _account, _project), do: nil

  defp project_path(account, project), do: "/#{account.name}/#{project.name}"

  defp back_label([], _from, _account, _project), do: dgettext("dashboard_tests", "Overview")
  defp back_label(["tests"], _from, _account, _project), do: dgettext("dashboard_tests", "Tests")
  defp back_label(["tests", "test-runs"], _from, _account, _project), do: dgettext("dashboard_tests", "Test Runs")
  defp back_label(["tests", "test-runs", _id], _from, _account, _project), do: dgettext("dashboard_tests", "Test Run")

  defp back_label(["tests", "test-selection"], _from, _account, _project),
    do: dgettext("dashboard_tests", "Test Selection")

  defp back_label(["tests", "coverage" | _], from, account, project),
    do: CoverageComponents.back_to(from, account.name, project.name).label

  defp back_label(["tests", "test-cases", "runs", _id], _from, _account, _project),
    do: dgettext("dashboard_tests", "Test Case Run")

  defp back_label(["tests", "test-cases", _id], _from, _account, _project), do: dgettext("dashboard_tests", "Test Case")
  defp back_label(["tests", "flaky-tests"], _from, _account, _project), do: dgettext("dashboard_tests", "Flaky Tests")
  defp back_label(["tests", "shards"], _from, _account, _project), do: dgettext("dashboard_tests", "Shards")
  defp back_label(["builds", "build-runs", _id], _from, _account, _project), do: dgettext("dashboard_tests", "Build Run")
  defp back_label(_segments, _from, _account, _project), do: dgettext("dashboard_tests", "Back")

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def mount(params, _session, %{assigns: %{selected_project: project}} = socket) do
    run =
      case Tests.get_test(params["test_run_id"],
             preload: [:ran_by_account, :build_run, :gradle_build, :shard_plan, :run_destinations]
           ) do
        {:ok, test} ->
          test

        {:error, :not_found} ->
          raise NotFoundError, dgettext("dashboard_tests", "Test run not found.")
      end

    if run.project_id != project.id do
      raise NotFoundError, dgettext("dashboard_tests", "Test run not found.")
    end

    slug = Projects.get_project_slug_from_id(project.id)

    project = Tuist.Repo.preload(project, vcs_connection: :github_app_installation)

    ci_run_url = Tests.test_ci_run_url(run)
    ci_context = test_ci_context(run, socket.assigns.selected_account, ci_run_url)
    run = Map.put(run, :project, project)

    [command_event, test_metrics, failures_count] =
      Tuist.Tasks.parallel_tasks([
        fn ->
          if is_nil(run.shard_plan_id) do
            case CommandEvents.get_command_event_by_test_run_id(run.id, project_id: run.project_id) do
              {:ok, event} -> event
              {:error, :not_found} -> nil
            end
          end
        end,
        fn -> Tests.Analytics.get_test_run_metrics(run) end,
        fn -> Tests.get_test_run_failures_count(run) end
      ])

    binary_cache_event = binary_cache_command_event(run, command_event)

    can_download_session? =
      Authorization.authorize(:run_read_session, socket.assigns[:current_user], project) == :ok

    socket =
      socket
      |> assign(:selected_project, project)
      |> assign(:run, run)
      |> assign(:command_event, command_event)
      |> assign(:binary_cache_command_event, binary_cache_event)
      |> assign(:ci_run_url, ci_run_url)
      |> assign(:ci_context, ci_context)
      |> assign(
        :module_cache_metrics,
        binary_cache_event && CommandEvents.module_cache_output_metrics(binary_cache_event.id)
      )
      |> assign(:head_title, "#{dgettext("dashboard_tests", "Test Run")} · #{slug} · Tuist")
      |> assign(:test_metrics, test_metrics)
      |> assign(:failures_count, failures_count)
      |> assign(:run_errors, Tests.list_run_errors(run.id))
      |> assign_stress_gate(run)
      |> assign(:is_sharded, not is_nil(run.shard_plan_id))
      |> assign_selection_run(project, run)
      |> RunTab.assign_defaults()
      |> assign(:show_test_suites, project.build_system != :bazel)
      |> assign_initial_analytics_state()
      |> assign_initial_test_cases_state()
      |> assign_initial_failures_state()
      |> assign_initial_flaky_runs_state()
      |> assign(:bazel_invocation_logs, [])
      |> assign(:bazel_invocation_logs_meta, %{current_page: 1, total_pages: 1})
      |> assign(:available_filters, [])
      |> assign(:active_filters, [])
      |> assign(:has_selective_testing_data, command_event && Xcode.has_selective_testing_data?(command_event))
      |> assign(:has_binary_cache_data, not is_nil(binary_cache_event))
      |> assign(
        OpenGraph.project_image_assigns(project,
          title:
            if(project.build_system in [:mix, :cargo],
              do: test_run_label(project, run.scheme),
              else: if(run.scheme == "", do: dgettext("dashboard_tests", "Test Run"), else: run.scheme)
            ),
          subtitle: run.git_branch,
          badge: run.status |> to_string() |> String.capitalize()
        )
      )
      |> assign_shard_rows(run)
      |> assign_async(:has_result_bundle, fn ->
        {:ok, %{has_result_bundle: resolve_result_bundle_run_id(command_event, run, project)}}
      end)
      |> assign_async(:has_session, fn ->
        {:ok,
         %{
           has_session: (can_download_session? && command_event && CommandEvents.has_session?(command_event)) || false
         }}
      end)

    if connected?(socket) and transient?(run.status) do
      Tuist.PubSub.subscribe("#{project.account.name}/#{project.name}")
      schedule_run_poll()
    end

    {:ok, socket}
  end

  # An impact run without a baseline has nothing for coverage to show, so the Selective Testing
  # tab shows module hashing's table alone when the run has one.
  defp hash_only_selection?(selection_run, has_selective_testing_data),
    do: has_selective_testing_data == true and Selections.counted_by_module?(selection_run)

  # Read the original build's lookups without attributing them to this test command.
  defp binary_cache_command_event(run, command_event) do
    if command_event && Xcode.has_binary_cache_data?(command_event) do
      command_event
    else
      with build_run_id when not is_nil(build_run_id) <- run.build_run_id,
           {:ok, event} <- CommandEvents.get_command_event_by_build_run_id(build_run_id, project_id: run.project_id),
           true <- Xcode.has_binary_cache_data?(event) do
        event
      else
        _ -> nil
      end
    end
  end

  # The gate's verdict rides the badge on each stressed test case. Its findings need
  # no surface of their own: a test case whose reruns disagreed is flaky, and those
  # reruns are repetitions of its test case run, so it appears with the run's flaky
  # tests through the same path as any other.
  defp assign_stress_gate(socket, %{stress_mode: ""}) do
    assign(socket, :stress_candidates_by_identity, %{})
  end

  defp assign_stress_gate(socket, run) do
    assign(socket, :stress_candidates_by_identity, StressNewTests.candidates_by_identity(run.id))
  end

  @doc false
  def stress_candidate_for(candidates_by_identity, test_case_run) do
    Map.get(
      candidates_by_identity,
      {test_case_run.module_name, test_case_run.suite_name || "", test_case_run.name}
    )
  end

  @doc false
  def stress_badge_label(%{outcome: "disagreed"} = candidate) do
    dgettext("dashboard_tests", "%{failed} of %{total} repetitions failed",
      failed: candidate.failed_repetitions,
      total: candidate.repetitions
    )
  end

  def stress_badge_label(%{outcome: "passed"} = candidate) do
    dngettext(
      "dashboard_tests",
      "%{count} repetition",
      "%{count} repetitions",
      candidate.repetitions,
      count: candidate.repetitions
    )
  end

  def stress_badge_label(%{outcome: "excluded_too_slow"}), do: dgettext("dashboard_tests", "Too slow to stress")

  def stress_badge_label(%{outcome: "excluded_candidate_cap"}),
    do: dgettext("dashboard_tests", "Beyond the candidate cap")

  def stress_badge_label(_), do: dgettext("dashboard_tests", "Not stressed")

  @doc false
  def stress_badge_color(%{outcome: "disagreed", is_quarantined: false}), do: "attention"
  def stress_badge_color(%{outcome: "passed"}), do: "neutral"
  def stress_badge_color(_), do: "neutral"

  # Immutable runs keep their canonical route; the download controller resolves
  # the first available shard bundle using its original, case-sensitive upload ID.
  defp resolve_result_bundle_run_id(command_event, run, project) do
    cond do
      command_event && CommandEvents.has_result_bundle?(command_event) -> command_event.id
      Enum.any?(Tests.result_bundle_run_ids(run), &CommandEvents.has_result_bundle?(&1, project)) -> run.id
      true -> nil
    end
  end

  defp test_ci_context(run, selected_account, ci_run_url) when not is_nil(ci_run_url) do
    with "github" <- normalize_ci_provider(Map.get(run, :ci_provider)),
         repository when is_binary(repository) and repository != "" <- Map.get(run, :ci_project_handle),
         workflow_run_id when is_integer(workflow_run_id) <- parse_workflow_run_id(Map.get(run, :ci_run_id)),
         jobs when jobs != [] <- Jobs.list_for_workflow_run(selected_account.id, repository, workflow_run_id),
         runner_job when not is_nil(runner_job) <- matching_test_job(jobs) do
      steps = JobSteps.list_for_job(runner_job.workflow_job_id)
      matched_step = matching_test_step(steps)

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

  defp test_ci_context(_, _, _), do: nil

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

  defp matching_test_job(jobs), do: find_ci_job_by_name(jobs, ["test"])
  defp matching_test_step(steps), do: find_ci_step_by_name(steps, ["test"])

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

  def handle_params(_params, uri, socket) do
    params = Query.query_params(uri)
    uri = build_uri(params)
    selected_tab = selected_tab(params)
    selected_test_tab = selected_test_tab(params, socket.assigns.show_test_suites)

    {available_filters, active_filters} =
      case {selected_tab, selected_test_tab} do
        {"overview", "test-cases"} ->
          {socket.assigns.test_cases_available_filters, socket.assigns.test_cases_active_filters}

        {"overview", "test-suites"} ->
          {socket.assigns.test_suites_available_filters, socket.assigns.test_suites_active_filters}

        {"overview", "test-modules"} ->
          {socket.assigns.test_modules_available_filters, socket.assigns.test_modules_active_filters}

        {"module-cache", _} ->
          {socket.assigns.binary_cache_available_filters, socket.assigns.binary_cache_active_filters}

        {"test-optimizations", _} ->
          {socket.assigns.selective_testing_available_filters, socket.assigns.selective_testing_active_filters}

        _ ->
          {[], []}
      end

    socket =
      socket
      |> assign(:selected_tab, selected_tab)
      |> assign(:uri, uri)
      |> assign(:back, back(params["from"], socket.assigns.selected_account, socket.assigns.selected_project))
      |> assign(:available_filters, available_filters)
      |> assign(:active_filters, active_filters)
      |> assign_tab_data(selected_tab, params)

    {:noreply, socket}
  end

  def handle_info({:test_created, test}, %{assigns: %{run: run}} = socket) do
    if test.id == run.id do
      {:noreply, reload_run_state(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:poll_run_state, socket) do
    socket = reload_run_state(socket)

    if transient?(socket.assigns.run.status) do
      schedule_run_poll()
    else
      schedule_settle_refresh()
    end

    {:noreply, socket}
  end

  def handle_info(:settle_run_state, socket) do
    {:noreply, reload_run_state(socket)}
  end

  # The account/project PubSub topic carries broadcasts from siblings (Xcode
  # builds, command events, ...). Ignore anything unrelated to this test run
  # rather than crashing the LiveView.
  def handle_info(_event, socket) do
    {:noreply, socket}
  end

  def handle_event("refresh_test_run", _params, socket) do
    {:noreply, reload_run_state(socket)}
  end

  def handle_event("search-selection", %{"search" => search}, socket) do
    {:noreply,
     push_patch(socket,
       to: socket.assigns.current_path <> "?" <> RunTab.search_query(socket.assigns.uri, search),
       replace: true
     )}
  end

  def handle_event("search-selective-testing", %{"search" => search}, socket) do
    socket =
      push_patch(
        socket,
        to:
          "/#{socket.assigns.selected_account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{socket.assigns.uri.query |> Query.put("selective-testing-filter", search) |> Query.put("selective-testing-page", "1")}"
      )

    {:noreply, socket}
  end

  def handle_event("search-binary-cache", %{"search" => search}, socket) do
    socket =
      push_patch(
        socket,
        to:
          "/#{socket.assigns.selected_account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{socket.assigns.uri.query |> Query.put("binary-cache-filter", search) |> Query.put("binary-cache-page", "1")}"
      )

    {:noreply, socket}
  end

  def handle_event("search-test-cases", %{"search" => search}, socket) do
    socket =
      push_patch(
        socket,
        to:
          "/#{socket.assigns.selected_account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{socket.assigns.uri.query |> Query.put("test-cases-filter", search) |> Query.put("test-cases-page", "1")}"
      )

    {:noreply, socket}
  end

  def handle_event("search-test-suites", %{"search" => search}, socket) do
    socket =
      push_patch(
        socket,
        to:
          "/#{socket.assigns.selected_account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{socket.assigns.uri.query |> Query.put("test-suites-filter", search) |> Query.put("test-suites-page", "1")}"
      )

    {:noreply, socket}
  end

  def handle_event("search-test-modules", %{"search" => search}, socket) do
    socket =
      push_patch(
        socket,
        to:
          "/#{socket.assigns.selected_account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{socket.assigns.uri.query |> Query.put("test-modules-filter", search) |> Query.put("test-modules-page", "1")}"
      )

    {:noreply, socket}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    updated_params =
      filter_id
      |> Filter.Operations.add_filter_to_query(socket)
      |> reset_test_tab_page(socket)

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{updated_params}"
     )
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    updated_query_params =
      params
      |> Filter.Operations.update_filters_in_query(socket)
      |> reset_test_tab_page(socket)

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/tests/test-runs/#{socket.assigns.run.id}?#{updated_query_params}"
     )
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  defp selected_tab(params) do
    tab = params["tab"]

    if is_nil(tab) do
      "overview"
    else
      tab
    end
  end

  def sort_order_patch_value(category, current_category, current_order) do
    if category == current_category do
      if current_order == "asc" do
        "desc"
      else
        "asc"
      end
    else
      "asc"
    end
  end

  defp reload_run_state(%{assigns: %{run: run, selected_project: project, selected_tab: selected_tab, uri: uri}} = socket) do
    case Tests.get_test(run.id, preload: [:ran_by_account, :build_run, :gradle_build, :shard_plan, :run_destinations]) do
      {:ok, refreshed_run} ->
        ci_run_url = Tests.test_ci_run_url(refreshed_run)
        ci_context = test_ci_context(refreshed_run, socket.assigns.selected_account, ci_run_url)
        refreshed_run = Map.put(refreshed_run, :project, project)
        params = URI.decode_query(uri.query || "")

        [test_metrics, failures_count] =
          Tuist.Tasks.parallel_tasks([
            fn -> Tests.Analytics.get_test_run_metrics(refreshed_run) end,
            fn -> Tests.get_test_run_failures_count(refreshed_run) end
          ])

        socket
        |> assign(:run, refreshed_run)
        |> assign(:ci_run_url, ci_run_url)
        |> assign(:ci_context, ci_context)
        |> assign(:test_metrics, test_metrics)
        |> assign(:failures_count, failures_count)
        |> assign_initial_analytics_state()
        |> assign_initial_test_cases_state()
        |> assign_initial_failures_state()
        |> assign_initial_flaky_runs_state()
        |> assign_shard_rows(refreshed_run)
        |> assign_tab_data(selected_tab, params)

      {:error, :not_found} ->
        socket
    end
  end

  defp transient?(status), do: status in @transient_statuses

  defp schedule_run_poll do
    Process.send_after(self(), :poll_run_state, @run_poll_interval)
  end

  defp schedule_settle_refresh do
    Process.send_after(self(), :settle_run_state, @settle_delay)
  end

  defp assign_initial_analytics_state(socket) do
    socket
    |> assign(:selective_testing_analytics, %{})
    |> assign(:selective_testing_page_count, 0)
    |> assign(:binary_cache_analytics, %{})
    |> assign(:binary_cache_page_count, 0)
    |> assign(:binary_cache_available_filters, define_binary_cache_filters())
    |> assign(:binary_cache_active_filters, [])
    |> assign(:selective_testing_available_filters, define_selective_testing_filters())
    |> assign(:selective_testing_active_filters, [])
    |> assign(:expanded_target_names, MapSet.new())
  end

  defp assign_initial_test_cases_state(
         %{assigns: %{selected_project: project, run: run, is_sharded: is_sharded}} = socket
       ) do
    socket
    |> assign(:selected_test_tab, "test-cases")
    |> assign(:test_cases, [])
    |> assign(:test_cases_meta, %{})
    |> assign(:test_cases_page, 1)
    |> assign(:test_cases_search, "")
    |> assign(:test_cases_sort_by, "name")
    |> assign(:test_cases_sort_order, "asc")
    |> assign(:test_cases_available_filters, define_test_cases_filters(run, is_sharded))
    |> assign(:test_cases_active_filters, [])
    |> assign(:test_suites, [])
    |> assign(:test_suites_meta, %{})
    |> assign(:test_suites_page, 1)
    |> assign(:test_suites_search, "")
    |> assign(:test_suites_sort_by, "name")
    |> assign(:test_suites_sort_order, "asc")
    |> assign(:test_suites_available_filters, define_test_suites_filters(run, is_sharded))
    |> assign(:test_suites_active_filters, [])
    |> assign(:test_modules, [])
    |> assign(:test_modules_meta, %{})
    |> assign(:test_modules_page, 1)
    |> assign(:test_modules_search, "")
    |> assign(:test_modules_sort_by, "name")
    |> assign(:test_modules_sort_order, "asc")
    |> assign(
      :test_modules_available_filters,
      define_test_modules_filters(project, run, is_sharded)
    )
    |> assign(:test_modules_active_filters, [])
  end

  defp assign_initial_failures_state(socket) do
    socket
    |> assign(:failed_test_case_runs, [])
    |> assign(:failures_meta, %{})
    |> assign(:failures_page, 1)
    |> assign(:text_attachment_urls, %{})
  end

  defp assign_initial_flaky_runs_state(socket) do
    socket
    |> assign(:flaky_runs_grouped, [])
    |> assign(:flaky_runs_meta, %{total_groups_count: 0, total_runs_count: 0, total_pages: 1, current_page: 1})
    |> assign(:flaky_runs_page, 1)
  end

  defp build_uri(params) do
    URI.new!("?" <> URI.encode_query(params))
  end

  defp reset_test_tab_page(params, socket) do
    selected_tab = socket.assigns.selected_tab

    cond do
      selected_tab == "module-cache" ->
        Map.put(params, "binary-cache-page", "1")

      selected_tab == "test-optimizations" ->
        Map.put(params, "selective-testing-page", "1")

      true ->
        test_tab = selected_test_tab(URI.decode_query(socket.assigns.uri.query), socket.assigns.show_test_suites)

        page_param =
          case test_tab do
            "test-cases" -> "test-cases-page"
            "test-suites" -> "test-suites-page"
            "test-modules" -> "test-modules-page"
            _ -> "test-cases-page"
          end

        Map.put(params, page_param, "1")
    end
  end

  defp assign_tab_data(socket, "test-optimizations", params) do
    socket =
      if socket.assigns.selection_run,
        do: RunTab.assign_data(socket, socket.assigns.selection_run, socket.assigns.run.id, params),
        else: socket

    if socket.assigns.command_event do
      {analytics, meta} = load_selective_testing_data(socket.assigns.command_event, params)
      assign_selective_testing_data(socket, analytics, meta, params)
    else
      socket |> assign_selective_testing_defaults() |> assign_param_defaults(params)
    end
  end

  defp assign_tab_data(socket, "module-cache", params) do
    if socket.assigns.binary_cache_command_event do
      {analytics, meta} = load_binary_cache_data(socket.assigns.binary_cache_command_event, params)
      assign_binary_cache_data(socket, analytics, meta, params)
    else
      socket |> assign_binary_cache_defaults() |> assign_param_defaults(params)
    end
  end

  defp assign_tab_data(socket, "overview", params) do
    selected_test_tab = selected_test_tab(params, socket.assigns.show_test_suites)
    run = socket.assigns.run

    [
      {failed_test_case_runs, failures_meta},
      {flaky_runs_grouped, flaky_runs_meta},
      {tab_type, {tab_data, tab_meta}}
    ] =
      Tuist.Tasks.parallel_tasks([
        fn -> load_failures_data(run, params) end,
        fn -> load_flaky_runs_data(run, 1, @overview_flaky_groups_count) end,
        fn -> load_tab_data(selected_test_tab, run, params) end
      ])

    socket =
      socket
      |> assign(:selected_test_tab, selected_test_tab)
      |> assign(:failed_test_case_runs, failed_test_case_runs)
      |> assign(:failures_meta, failures_meta)
      |> assign(:flaky_runs_grouped, flaky_runs_grouped)
      |> assign(:flaky_runs_meta, flaky_runs_meta)
      |> assign_selective_testing_defaults()
      |> assign_binary_cache_defaults()
      |> assign_param_defaults(params)
      |> assign_text_attachment_urls(failed_test_case_runs)

    case tab_type do
      :test_cases -> assign_test_cases_data(socket, tab_data, tab_meta, params)
      :test_suites -> assign_test_suites_data(socket, tab_data, tab_meta, params)
      :test_modules -> assign_test_modules_data(socket, tab_data, tab_meta, params)
    end
  end

  defp assign_tab_data(socket, "failures", params) do
    {failed_test_case_runs, meta} = load_failures_data(socket.assigns.run, params)
    assign_failures_data(socket, failed_test_case_runs, meta, params)
  end

  defp assign_tab_data(socket, "flaky-runs", params) do
    page = Query.bounded_page(params["flaky-runs-page"])
    {flaky_runs, meta} = load_flaky_runs_data(socket.assigns.run, page, @flaky_runs_page_size)
    assign_flaky_runs_data(socket, flaky_runs, meta, params)
  end

  defp assign_tab_data(
         %{assigns: %{run: %{build_system: "bazel", bazel_invocation_id: invocation_id}}} = socket,
         "logs",
         params
       )
       when invocation_id not in [nil, ""] do
    page = Query.positive_integer(params["logs-page"])

    {logs, meta} =
      case Bazel.get_invocation(socket.assigns.selected_project.id, invocation_id, include_cache_summary: false) do
        {:ok, invocation} ->
          Bazel.list_invocation_logs(
            socket.assigns.selected_project.id,
            invocation_id,
            %{
              order_by: [:sequence_number],
              order_directions: [:asc],
              page: page,
              page_size: @table_page_size
            },
            Bazel.invocation_log_query_options(invocation)
          )

        {:error, :not_found} ->
          {[], %{current_page: 1, total_pages: 0}}
      end

    socket
    |> assign(:bazel_invocation_logs, Enum.map(logs, &bazel_log/1))
    |> assign(:bazel_invocation_logs_meta, meta)
  end

  defp assign_tab_data(socket, _tab, params) do
    socket
    |> assign_selective_testing_defaults()
    |> assign_binary_cache_defaults()
    |> assign_param_defaults(params)
  end

  defp bazel_log(log) do
    %{
      id: log.id,
      type: log.stream,
      message: log.message,
      timestamp: Calendar.strftime(log.observed_at, "%H:%M:%S")
    }
  end

  defp load_tab_data(selected_test_tab, run, params) do
    case selected_test_tab do
      "test-cases" -> {:test_cases, load_test_cases_data(run, params)}
      "test-suites" -> {:test_suites, load_test_suites_data(run, params)}
      "test-modules" -> {:test_modules, load_test_modules_data(run, params)}
      _ -> {:test_cases, load_test_cases_data(run, params)}
    end
  end

  defp selected_test_tab(%{"test-tab" => "test-suites"}, true), do: "test-suites"
  defp selected_test_tab(%{"test-tab" => "test-modules"}, _show_test_suites), do: "test-modules"
  defp selected_test_tab(_params, _show_test_suites), do: "test-cases"

  defp assign_selective_testing_data(socket, analytics, meta, params) do
    filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.selective_testing_available_filters)

    socket
    |> assign(:selective_testing_analytics, analytics)
    |> assign(:selective_testing_meta, meta)
    |> assign(:selective_testing_page_count, meta.total_pages)
    |> assign(:selective_testing_filter, params["selective-testing-filter"] || "")
    |> assign(:selective_testing_active_filters, filters)
    |> assign(:selective_testing_page, Query.bounded_page(params["selective-testing-page"]))
    |> assign(:selective_testing_sort_by, params["selective-testing-sort-by"] || "name")
    |> assign(:selective_testing_sort_order, params["selective-testing-sort-order"] || "asc")
  end

  defp assign_binary_cache_data(socket, analytics, meta, params) do
    filters = Filter.Operations.decode_filters_from_query(params, socket.assigns.binary_cache_available_filters)

    socket
    |> assign(:binary_cache_analytics, analytics)
    |> assign(:binary_cache_meta, meta)
    |> assign(:binary_cache_page_count, meta.total_pages)
    |> assign(:binary_cache_filter, params["binary-cache-filter"] || "")
    |> assign(:binary_cache_active_filters, filters)
    |> assign(:binary_cache_page, Query.bounded_page(params["binary-cache-page"]))
    |> assign(:binary_cache_sort_by, params["binary-cache-sort-by"] || "name")
    |> assign(:binary_cache_sort_order, params["binary-cache-sort-order"] || "asc")
  end

  defp assign_selective_testing_defaults(socket) do
    socket
    |> assign(:selective_testing_analytics, socket.assigns.selective_testing_analytics)
    |> assign(:selective_testing_page_count, socket.assigns.selective_testing_page_count)
    |> assign(:selective_testing_active_filters, [])
  end

  defp assign_binary_cache_defaults(socket) do
    socket
    |> assign(:binary_cache_analytics, socket.assigns.binary_cache_analytics)
    |> assign(:binary_cache_page_count, socket.assigns.binary_cache_page_count)
    |> assign(:binary_cache_active_filters, [])
  end

  defp assign_test_cases_data(socket, test_cases, meta, params) do
    filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.test_cases_available_filters)

    socket
    |> assign(:test_cases, test_cases)
    |> assign(:test_cases_meta, meta)
    |> assign(:test_cases_filter, params["test-cases-filter"] || "")
    |> assign(:test_cases_page, Query.bounded_page(params["test-cases-page"]))
    |> assign(:test_cases_sort_by, params["test-cases-sort-by"] || "name")
    |> assign(:test_cases_sort_order, params["test-cases-sort-order"] || "asc")
    |> assign(:test_cases_active_filters, filters)
  end

  defp assign_test_suites_data(socket, test_suites, meta, params) do
    filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.test_suites_available_filters)

    socket
    |> assign(:test_suites, test_suites)
    |> assign(:test_suites_meta, meta)
    |> assign(:test_suites_filter, params["test-suites-filter"] || "")
    |> assign(:test_suites_page, Query.bounded_page(params["test-suites-page"]))
    |> assign(:test_suites_sort_by, params["test-suites-sort-by"] || "name")
    |> assign(:test_suites_sort_order, params["test-suites-sort-order"] || "asc")
    |> assign(:test_suites_active_filters, filters)
  end

  defp assign_test_modules_data(socket, test_modules, meta, params) do
    filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.test_modules_available_filters)

    socket
    |> assign(:test_modules, test_modules)
    |> assign(:test_modules_meta, meta)
    |> assign(:test_modules_filter, params["test-modules-filter"] || "")
    |> assign(:test_modules_page, Query.bounded_page(params["test-modules-page"]))
    |> assign(:test_modules_sort_by, params["test-modules-sort-by"] || "name")
    |> assign(:test_modules_sort_order, params["test-modules-sort-order"] || "asc")
    |> assign(:test_modules_active_filters, filters)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp assign_param_defaults(socket, params) do
    binary_cache_filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.binary_cache_available_filters)

    selective_testing_filters =
      Filter.Operations.decode_filters_from_query(params, socket.assigns.selective_testing_available_filters)

    socket
    |> assign(:selective_testing_filter, params["selective-testing-filter"] || "")
    |> assign(:selective_testing_active_filters, selective_testing_filters)
    |> assign(:selective_testing_page, Query.bounded_page(params["selective-testing-page"]))
    |> assign(:selective_testing_sort_by, params["selective-testing-sort-by"] || "name")
    |> assign(:selective_testing_sort_order, params["selective-testing-sort-order"] || "desc")
    |> assign(:binary_cache_filter, params["binary-cache-filter"] || "")
    |> assign(:binary_cache_active_filters, binary_cache_filters)
    |> assign(:binary_cache_page, Query.bounded_page(params["binary-cache-page"]))
    |> assign(:binary_cache_sort_by, params["binary-cache-sort-by"] || "name")
    |> assign(:binary_cache_sort_order, params["binary-cache-sort-order"] || "desc")
    |> assign(:test_cases_filter, params["test-cases-filter"] || "")
    |> assign(:test_cases_page, Query.bounded_page(params["test-cases-page"]))
    |> assign(:test_cases_sort_by, params["test-cases-sort-by"] || "name")
    |> assign(:test_cases_sort_order, params["test-cases-sort-order"] || "asc")
  end

  defp load_selective_testing_data(run, params) do
    counts = Xcode.selective_testing_counts(run)
    filters = Filter.Operations.decode_filters_from_query(params, define_selective_testing_filters())

    text_filters = build_flop_filters(params["selective-testing-filter"])
    filter_flop_filters = build_selective_testing_flop_filters(filters)

    flop_params = %{
      filters: text_filters ++ filter_flop_filters,
      page: Query.bounded_page(params["selective-testing-page"]),
      page_size: @table_page_size,
      order_by: [ensure_allowed_params("selective-testing-sort-by", params)],
      order_directions: [ensure_allowed_sort_order(params["selective-testing-sort-order"])]
    }

    {filtered_analytics, meta} = Xcode.selective_testing_analytics(run, flop_params)

    analytics = Map.merge(filtered_analytics, counts)

    {analytics, meta}
  end

  defp load_binary_cache_data(run, params) do
    counts = Xcode.binary_cache_counts(run)
    filters = Filter.Operations.decode_filters_from_query(params, define_binary_cache_filters())

    text_filters = build_flop_filters(params["binary-cache-filter"])
    filter_flop_filters = build_binary_cache_flop_filters(filters)

    flop_params = %{
      filters: text_filters ++ filter_flop_filters,
      page: Query.bounded_page(params["binary-cache-page"]),
      page_size: @table_page_size,
      order_by: [ensure_allowed_params("binary-cache-sort-by", params)],
      order_directions: [ensure_allowed_sort_order(params["binary-cache-sort-order"])]
    }

    {filtered_analytics, meta} = Xcode.binary_cache_analytics(run, flop_params)

    analytics = Map.merge(filtered_analytics, counts)

    {analytics, meta}
  end

  defp ensure_allowed_params("binary-cache-sort-by", %{"binary-cache-sort-by" => value}) when value in ["name"],
    do: String.to_existing_atom(value)

  defp ensure_allowed_params("binary-cache-sort-by", _value), do: :name

  defp ensure_allowed_params("selective-testing-sort-by", %{"selective-testing-sort-by" => value}) when value in ["name"],
    do: String.to_existing_atom(value)

  defp ensure_allowed_params("selective-testing-sort-by", _value), do: :name

  defp load_test_cases_data(run, params, available_filters \\ nil) do
    is_sharded = not is_nil(run.shard_plan_id)
    available_filters = available_filters || define_test_cases_filters(run, is_sharded)

    flop_params = %{
      filters: test_cases_filters(run, params, available_filters, params["test-cases-filter"]),
      page: Query.bounded_page(params["test-cases-page"]),
      page_size: @table_page_size,
      order_by: [ensure_allowed_test_cases_sort_params(params["test-cases-sort-by"])],
      order_directions: [ensure_allowed_sort_order(params["test-cases-sort-order"])]
    }

    cached_run_query(run, :test_cases, flop_params, fn ->
      Tests.list_test_case_runs(flop_params, test_run: run)
    end)
  end

  defp load_test_suites_data(run, params, available_filters \\ nil) do
    is_sharded = not is_nil(run.shard_plan_id)
    available_filters = available_filters || define_test_suites_filters(run, is_sharded)

    flop_params = %{
      filters: test_suites_filters(run, params, available_filters, params["test-suites-filter"]),
      page: Query.bounded_page(params["test-suites-page"]),
      page_size: @table_page_size,
      order_by: [ensure_allowed_test_suites_sort_params(params["test-suites-sort-by"])],
      order_directions: [ensure_allowed_sort_order(params["test-suites-sort-order"])]
    }

    cached_run_query(run, :test_suites, flop_params, fn ->
      Tests.list_test_suite_runs(flop_params)
    end)
  end

  defp load_test_modules_data(run, params, available_filters \\ nil) do
    is_sharded = not is_nil(run.shard_plan_id)

    available_filters =
      available_filters || define_test_modules_filters(run.project, run, is_sharded)

    flop_params = %{
      filters: test_modules_filters(run, params, available_filters, params["test-modules-filter"]),
      page: Query.bounded_page(params["test-modules-page"]),
      page_size: @table_page_size,
      order_by: [ensure_allowed_test_modules_sort_params(params["test-modules-sort-by"])],
      order_directions: [ensure_allowed_sort_order(params["test-modules-sort-order"])]
    }

    cached_run_query(run, :test_modules, flop_params, fn ->
      Tests.list_test_module_runs(flop_params)
    end)
  end

  # Wraps the ClickHouse-heavy Flop-driven queries the public test-run
  # dashboard fires (a `SELECT ...` plus a `count(*)` per request) in a
  # short-TTL cache. A scraper walking every `page × sort_by ×
  # sort_order × filter` permutation of these paths otherwise pins the
  # ClickHouse connection pool — see the residential-proxy incident
  # captured in Hive issue 58c2dd00-c05e-5cee-91e7-d28ef9b16f08. The
  # TTL is short because test-run data is effectively immutable once
  # the run finishes; anonymous browsing can safely sit on a 30-second
  # stale window in exchange for collapsing the scraper's Cartesian
  # query storm into one query per unique aggregate.
  #
  # Cache key is a list (matches KeyValueStore.cache_key/1's list
  # clause, which tuples do not) whose flop_params fragment is a
  # SHA-256 of :erlang.term_to_binary(flop_params). Using
  # :erlang.phash2 instead would give a 27-bit hash and start
  # colliding across permutations at ~11k unique keys — well under
  # what a busy scraper generates in a session — so two different
  # sort/filter combos would share one cache slot and return each
  # other's rows for the TTL.
  #
  # `locking: false` skips de-duplicating concurrent misses of one key,
  # which the path did not have before caching was added anyway.
  # Scope cached rows to the latest report timestamp so a later shard or retry
  # cannot reuse an earlier partial result while retaining scraper protection.
  defp cached_run_query(run, tab, flop_params, func) do
    cache_key = [
      :test_run_flop,
      run.id,
      run.inserted_at,
      tab,
      :sha256 |> :crypto.hash(:erlang.term_to_binary(flop_params)) |> Base.url_encode64(padding: false)
    ]

    Tuist.KeyValueStore.get_or_update(
      cache_key,
      [ttl: to_timeout(second: 30), locking: false],
      func
    )
  end

  defp ensure_allowed_test_cases_sort_params(value) when value in ["name", "duration"], do: String.to_existing_atom(value)
  defp ensure_allowed_test_cases_sort_params(_value), do: :name

  defp ensure_allowed_test_suites_sort_params(value)
       when value in ["name", "duration", "avg_test_case_duration", "test_case_count"], do: String.to_existing_atom(value)

  defp ensure_allowed_test_suites_sort_params(_value), do: :name

  defp ensure_allowed_test_modules_sort_params(value)
       when value in ["name", "duration", "avg_test_case_duration", "test_case_count", "test_suite_count"],
       do: String.to_existing_atom(value)

  defp ensure_allowed_test_modules_sort_params(_value), do: :name

  defp ensure_allowed_sort_order("desc"), do: :desc
  defp ensure_allowed_sort_order(_value), do: :asc

  defp load_failures_data(run, params) do
    page = Query.bounded_page(params["failures-page"])
    page_size = 30

    attrs = %{
      filters: [
        %{field: :test_run_id, op: :==, value: run.id},
        %{field: :status, op: :==, value: "failure"}
      ],
      page: page,
      page_size: page_size,
      order_by: [:inserted_at],
      order_directions: [:desc]
    }

    Tests.list_test_case_runs(attrs,
      test_run: run,
      preload: [
        :failures,
        :repetitions,
        :attachments,
        crash_report: :test_case_run_attachment,
        arguments: [:failures, :repetitions, :attachments]
      ]
    )
  end

  defp assign_failures_data(socket, failed_test_case_runs, meta, params) do
    socket
    |> assign(:failed_test_case_runs, failed_test_case_runs)
    |> assign(:failures_meta, meta)
    |> assign(:failures_page, Query.bounded_page(params["failures-page"]))
    |> assign_text_attachment_urls(failed_test_case_runs)
  end

  defp load_flaky_runs_data(run, page, page_size) do
    all_flaky_runs = Tests.get_flaky_runs_for_test_run(run.id, details: false)
    total_groups_count = length(all_flaky_runs)
    total_runs_count = Enum.reduce(all_flaky_runs, 0, fn group, acc -> acc + length(group.runs) end)
    total_pages = max(1, ceil(total_groups_count / page_size))

    paginated_flaky_runs =
      all_flaky_runs
      |> Enum.drop((page - 1) * page_size)
      |> Enum.take(page_size)
      |> Tests.put_flaky_run_details()

    meta = %{
      total_groups_count: total_groups_count,
      total_runs_count: total_runs_count,
      total_pages: total_pages,
      current_page: page
    }

    {paginated_flaky_runs, meta}
  end

  defp assign_flaky_runs_data(socket, flaky_runs_grouped, meta, params) do
    socket
    |> assign(:flaky_runs_grouped, flaky_runs_grouped)
    |> assign(:flaky_runs_meta, meta)
    |> assign(:flaky_runs_page, Query.bounded_page(params["flaky-runs-page"]))
  end

  defp test_cases_dropdown_item_patch_sort(sort_by, uri) do
    query_params = URI.decode_query(uri.query)
    current_sort_by = query_params["test-cases-sort-by"]
    current_sort_order = query_params["test-cases-sort-order"] || "asc"

    new_sort_order =
      if current_sort_by == sort_by do
        if current_sort_order == "asc", do: "desc", else: "asc"
      else
        if sort_by == "name", do: "asc", else: "desc"
      end

    "?#{uri.query |> Query.put("test-cases-sort-by", sort_by) |> Query.put("test-cases-sort-order", new_sort_order)}"
  end

  defp test_cases_column_patch_sort(assigns, sort_by) do
    current_sort_order = assigns.test_cases_sort_order
    new_sort_order = if current_sort_order == "asc", do: "desc", else: "asc"

    "?#{assigns.uri.query |> Query.put("test-cases-sort-by", sort_by) |> Query.put("test-cases-sort-order", new_sort_order)}"
  end

  defp test_suites_dropdown_item_patch_sort(sort_by, uri) do
    query_params = URI.decode_query(uri.query)
    current_sort_by = query_params["test-suites-sort-by"]
    current_sort_order = query_params["test-suites-sort-order"] || "asc"

    new_sort_order =
      if current_sort_by == sort_by do
        if current_sort_order == "asc", do: "desc", else: "asc"
      else
        if sort_by == "name", do: "asc", else: "desc"
      end

    "?#{uri.query |> Query.put("test-suites-sort-by", sort_by) |> Query.put("test-suites-sort-order", new_sort_order)}"
  end

  defp test_suites_column_patch_sort(assigns, sort_by) do
    current_sort_order = assigns.test_suites_sort_order
    new_sort_order = if current_sort_order == "asc", do: "desc", else: "asc"

    "?#{assigns.uri.query |> Query.put("test-suites-sort-by", sort_by) |> Query.put("test-suites-sort-order", new_sort_order)}"
  end

  defp test_modules_dropdown_item_patch_sort(sort_by, uri) do
    query_params = URI.decode_query(uri.query)
    current_sort_by = query_params["test-modules-sort-by"]
    current_sort_order = query_params["test-modules-sort-order"] || "asc"

    new_sort_order =
      if current_sort_by == sort_by do
        if current_sort_order == "asc", do: "desc", else: "asc"
      else
        if sort_by == "name", do: "asc", else: "desc"
      end

    "?#{uri.query |> Query.put("test-modules-sort-by", sort_by) |> Query.put("test-modules-sort-order", new_sort_order)}"
  end

  defp test_modules_column_patch_sort(assigns, sort_by) do
    current_sort_order = assigns.test_modules_sort_order
    new_sort_order = if current_sort_order == "asc", do: "desc", else: "asc"

    "?#{assigns.uri.query |> Query.put("test-modules-sort-by", sort_by) |> Query.put("test-modules-sort-order", new_sort_order)}"
  end

  defp build_flop_filters(nil), do: []
  defp build_flop_filters(""), do: []

  defp build_flop_filters(filter_text) do
    [%{field: :name, op: :=~, value: filter_text}]
  end

  defp test_cases_filters(run, params, available_filters, search) do
    scope_filter = scope_filter(run, :test_run_id)

    base_filters =
      [scope_filter] ++
        (params
         |> Filter.Operations.decode_filters_from_query(available_filters)
         |> Filter.Operations.convert_filters_to_flop()
         |> Enum.map(&remap_test_case_filter_fields/1)
         |> map_filter_status_value())

    if search && search != "" do
      base_filters ++ [%{field: :name, op: :=~, value: search}]
    else
      base_filters
    end
  end

  defp test_suites_filters(run, params, available_filters, search) do
    base_filters =
      [%{field: :test_run_id, op: :==, value: run.id}] ++
        (params
         |> Filter.Operations.decode_filters_from_query(available_filters)
         |> Filter.Operations.convert_filters_to_flop()
         |> Enum.map(&remap_test_suite_filter_fields/1)
         |> map_filter_status_value())

    if search && search != "" do
      base_filters ++ [%{field: :name, op: :=~, value: search}]
    else
      base_filters
    end
  end

  defp test_modules_filters(run, params, available_filters, search) do
    base_filters =
      [%{field: :test_run_id, op: :==, value: run.id}] ++
        (params
         |> Filter.Operations.decode_filters_from_query(available_filters)
         |> Filter.Operations.convert_filters_to_flop()
         |> Enum.map(&remap_test_module_filter_fields/1)
         |> map_filter_status_value())

    if search && search != "" do
      base_filters ++ [%{field: :name, op: :=~, value: search}]
    else
      base_filters
    end
  end

  defp scope_filter(run, _field) do
    case Map.get(run, :shard_plan) do
      %{id: shard_id} when shard_id != nil ->
        %{field: :shard_id, op: :==, value: shard_id}

      _ ->
        %{field: :test_run_id, op: :==, value: run.id}
    end
  end

  defp map_filter_status_value(filters) do
    Enum.map(filters, fn filter ->
      if filter.field == :status do
        %{filter | value: filter.value}
      else
        filter
      end
    end)
  end

  defp remap_test_case_filter_fields(%{field: :test_case_duration} = filter), do: %{filter | field: :duration}
  defp remap_test_case_filter_fields(%{field: :test_case_status} = filter), do: %{filter | field: :status}
  defp remap_test_case_filter_fields(%{field: :test_case_shard} = filter), do: %{filter | field: :shard_index}

  defp remap_test_case_filter_fields(%{field: :test_case_trait, value: :new} = filter),
    do: %{filter | field: :is_new, value: true}

  defp remap_test_case_filter_fields(%{field: :test_case_trait, value: :flaky} = filter),
    do: %{filter | field: :is_flaky, value: true}

  defp remap_test_case_filter_fields(filter), do: filter

  defp remap_test_suite_filter_fields(%{field: :test_suite_test_case_count} = filter),
    do: %{filter | field: :test_case_count}

  defp remap_test_suite_filter_fields(%{field: :test_suite_avg_test_case_duration} = filter),
    do: %{filter | field: :avg_test_case_duration}

  defp remap_test_suite_filter_fields(%{field: :test_suite_duration} = filter), do: %{filter | field: :duration}
  defp remap_test_suite_filter_fields(%{field: :test_suite_status} = filter), do: %{filter | field: :status}
  defp remap_test_suite_filter_fields(%{field: :test_suite_shard} = filter), do: %{filter | field: :shard_index}
  defp remap_test_suite_filter_fields(filter), do: filter

  defp remap_test_module_filter_fields(%{field: :test_module_test_suite_count} = filter),
    do: %{filter | field: :test_suite_count}

  defp remap_test_module_filter_fields(%{field: :test_module_test_case_count} = filter),
    do: %{filter | field: :test_case_count}

  defp remap_test_module_filter_fields(%{field: :test_module_avg_test_case_duration} = filter),
    do: %{filter | field: :avg_test_case_duration}

  defp remap_test_module_filter_fields(%{field: :test_module_duration} = filter), do: %{filter | field: :duration}
  defp remap_test_module_filter_fields(%{field: :test_module_status} = filter), do: %{filter | field: :status}
  defp remap_test_module_filter_fields(%{field: :test_module_shard} = filter), do: %{filter | field: :shard_index}
  defp remap_test_module_filter_fields(filter), do: filter

  defp define_test_cases_filters(run, is_sharded) do
    base = [
      %Filter.Filter{
        id: "test_case_duration",
        field: :test_case_duration,
        display_name: dgettext("dashboard_tests", "Duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_case_status",
        field: :test_case_status,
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
        id: "test_case_trait",
        field: :test_case_trait,
        display_name: dgettext("dashboard_tests", "Test Case"),
        searchable: false,
        type: :option,
        options: [:new, :flaky],
        options_display_names: %{
          :new => dgettext("dashboard_tests", "New"),
          :flaky => dgettext("dashboard_tests", "Flaky")
        },
        operator: :==,
        value: nil
      }
    ]

    if is_sharded do
      base ++ [shard_filter("test_case_shard", :test_case_shard, run)]
    else
      base
    end
  end

  defp define_test_suites_filters(run, is_sharded) do
    base = [
      %Filter.Filter{
        id: "test_suite_test_case_count",
        field: :test_suite_test_case_count,
        display_name: dgettext("dashboard_tests", "Test cases"),
        type: :number,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_suite_avg_test_case_duration",
        field: :test_suite_avg_test_case_duration,
        display_name: dgettext("dashboard_tests", "Avg. test case duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_suite_duration",
        field: :test_suite_duration,
        display_name: dgettext("dashboard_tests", "Duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_suite_status",
        field: :test_suite_status,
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
      }
    ]

    if is_sharded do
      base ++ [shard_filter("test_suite_shard", :test_suite_shard, run)]
    else
      base
    end
  end

  defp define_test_modules_filters(project, run, is_sharded) do
    base = [
      %Filter.Filter{
        id: "test_module_test_suite_count",
        field: :test_module_test_suite_count,
        display_name: test_suites_label(project),
        type: :number,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_module_test_case_count",
        field: :test_module_test_case_count,
        display_name: dgettext("dashboard_tests", "Test cases"),
        type: :number,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_module_avg_test_case_duration",
        field: :test_module_avg_test_case_duration,
        display_name: dgettext("dashboard_tests", "Avg. test case duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_module_duration",
        field: :test_module_duration,
        display_name: dgettext("dashboard_tests", "Duration"),
        type: :number,
        unit: :milliseconds,
        operator: :>,
        value: ""
      },
      %Filter.Filter{
        id: "test_module_status",
        field: :test_module_status,
        display_name: dgettext("dashboard_tests", "Status"),
        searchable: false,
        type: :option,
        options: ["success", "failure"],
        options_display_names: %{
          "success" => dgettext("dashboard_tests", "Passed"),
          "failure" => dgettext("dashboard_tests", "Failed")
        },
        operator: :==,
        value: nil
      }
    ]

    shard_plan = Map.get(run, :shard_plan)

    if is_sharded and match?(%{granularity: "module"}, shard_plan) do
      base ++ [shard_filter("test_module_shard", :test_module_shard, run)]
    else
      base
    end
  end

  defp shard_filter(id, field, run) do
    shard_count =
      case Map.get(run, :shard_plan) do
        %{shard_count: count} when count > 0 -> count
        _ -> 0
      end

    options = Enum.to_list(0..(max(shard_count, 1) - 1))

    display_names =
      Map.new(options, fn i ->
        {i, dgettext("dashboard_tests", "Shard %{index}", index: i)}
      end)

    %Filter.Filter{
      id: id,
      field: field,
      display_name: dgettext("dashboard_tests", "Shard"),
      type: :option,
      options: options,
      options_display_names: display_names,
      operator: :==,
      value: nil
    }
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

  defp define_selective_testing_filters do
    [
      %Filter.Filter{
        id: "selective_testing_hit",
        field: :selective_testing_hit,
        display_name: dgettext("dashboard_tests", "Hit"),
        searchable: false,
        type: :option,
        options: [:local, :remote, :miss],
        options_display_names: %{
          remote: dgettext("dashboard_tests", "Remote"),
          local: dgettext("dashboard_tests", "Local"),
          miss: dgettext("dashboard_tests", "Missed")
        },
        operator: :==,
        value: nil
      }
    ]
  end

  defp build_selective_testing_flop_filters(filters) do
    filters
    |> Enum.map(fn filter ->
      case filter.id do
        "selective_testing_hit" ->
          %{filter | value: if(filter.value, do: Atom.to_string(filter.value))}

        _ ->
          filter
      end
    end)
    |> Filter.Operations.convert_filters_to_flop()
  end

  defp build_binary_cache_flop_filters(filters) do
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
  end

  # Renders a failure message span without whitespace around the content.
  # Using ~H[] on a single line prevents the HEEx formatter from splitting
  # the tag across lines, which would introduce visible leading whitespace.
  attr :failure, :map, required: true
  attr :context, :map, required: true

  defp failure_message_span(assigns) do
    ~H[<span data-part="repetition-failure">{format_failure_message(@failure, @context)}</span>]
  end

  attr :attachments, :list, required: true
  attr :test_case_run, :map, required: true
  attr :project, :map, required: true
  attr :id_prefix, :string, required: true
  attr :text_attachment_urls, :map, required: true

  defp inline_attachment_items(assigns) do
    ~H"""
    <div :for={{att, att_index} <- Enum.with_index(@attachments)}>
      <div
        :if={attachment_type(att.file_name) == :image}
        id={"#{@id_prefix}-attachment-#{att_index}"}
        phx-hook="NooraCollapsible"
        data-part="collapsible"
        data-state="closed"
        class="test-failure-card"
      >
        <div data-part="root">
          <div data-part="trigger">
            <div data-part="header">
              <div data-part="icon">
                <.photo />
              </div>
              <div data-part="title-and-subtitle">
                <h3 data-part="title">{att.file_name}</h3>
              </div>
              <.badge
                label={attachment_type_label(:image)}
                color="primary"
                style="light-fill"
                size="small"
              />
            </div>
            <.ghost_button
              variant="secondary"
              href={
                ~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@test_case_run.id}/attachments/#{att.file_name}"
              }
              target="_blank"
              size="small"
            >
              <.download />
            </.ghost_button>
            <.ghost_button data-part="closed-collapsible-button" variant="secondary" size="small">
              <.chevron_down />
            </.ghost_button>
            <.ghost_button data-part="open-collapsible-button" variant="secondary" size="small">
              <.chevron_up />
            </.ghost_button>
          </div>
          <div data-part="content">
            <a
              href={
                ~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@test_case_run.id}/attachments/#{att.file_name}"
              }
              target="_blank"
            >
              <img
                src={
                  ~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@test_case_run.id}/attachments/#{att.file_name}"
                }
                data-part="attachment-image"
                loading="lazy"
              />
            </a>
          </div>
        </div>
      </div>
      <div
        :if={text_attachment_type?(attachment_type(att.file_name))}
        id={"#{@id_prefix}-text-attachment-#{att_index}"}
        phx-hook="NooraCollapsible"
        data-part="collapsible"
        data-state="closed"
        class="test-failure-card"
      >
        <div data-part="root">
          <div data-part="trigger">
            <div data-part="header">
              <div data-part="icon">
                <.file_text />
              </div>
              <div data-part="title-and-subtitle">
                <h3 data-part="title">{att.file_name}</h3>
              </div>
              <.badge
                label={attachment_type_label(attachment_type(att.file_name))}
                color="primary"
                style="light-fill"
                size="small"
              />
            </div>
            <.ghost_button
              variant="secondary"
              href={
                ~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@test_case_run.id}/attachments/#{att.file_name}"
              }
              target="_blank"
              size="small"
            >
              <.download />
            </.ghost_button>
            <.ghost_button data-part="closed-collapsible-button" variant="secondary" size="small">
              <.chevron_down />
            </.ghost_button>
            <.ghost_button data-part="open-collapsible-button" variant="secondary" size="small">
              <.chevron_up />
            </.ghost_button>
          </div>
          <div data-part="content">
            <div
              id={"#{@id_prefix}-text-content-#{att_index}"}
              phx-hook="TextAttachmentContent"
              data-url={@text_attachment_urls[att.id]}
            >
              <pre data-part="text-attachment-content">{dgettext("dashboard_tests", "Loading...")}</pre>
            </div>
          </div>
        </div>
      </div>
      <div
        :if={attachment_type(att.file_name) == :file}
        class="test-failure-card"
        data-part="collapsible"
      >
        <div data-part="root">
          <div data-part="trigger">
            <div data-part="header">
              <div data-part="icon">
                <.file />
              </div>
              <div data-part="title-and-subtitle">
                <h3 data-part="title">{att.file_name}</h3>
              </div>
              <.badge
                label={attachment_type_label(:file)}
                color="primary"
                style="light-fill"
                size="small"
              />
            </div>
            <.ghost_button
              variant="secondary"
              href={
                ~p"/#{@project.account.name}/#{@project.name}/tests/test-cases/runs/#{@test_case_run.id}/attachments/#{att.file_name}"
              }
              target="_blank"
              size="small"
            >
              <.download />
            </.ghost_button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp attachments_for_repetition(attachments, repetition_number) do
    Enum.filter(attachments, fn att ->
      attachment_type(att.file_name) != :ips and att.repetition_number == repetition_number
    end)
  end

  defp attachments_without_repetition(attachments) do
    Enum.filter(attachments, fn att ->
      attachment_type(att.file_name) != :ips and is_nil(att.repetition_number)
    end)
  end

  defp assign_text_attachment_urls(socket, test_case_runs) do
    project = socket.assigns.selected_project

    urls =
      test_case_runs
      |> Enum.flat_map(fn tcr ->
        tcr.attachments
        |> Enum.filter(fn att -> text_attachment_type?(attachment_type(att.file_name)) end)
        |> Enum.map(fn att ->
          s3_key =
            Tests.attachment_storage_key(%{
              account_handle: project.account.name,
              project_handle: project.name,
              test_run_id: att.test_run_id,
              test_case_run_id: tcr.id,
              attachment_id: att.id,
              file_name: att.file_name
            })

          {att.id, Storage.generate_download_url(s3_key, project.account, expires_in: 3600)}
        end)
      end)
      |> Map.new()

    assign(socket, :text_attachment_urls, urls)
  end

  # The tab shows for a run that points to an impact run, also once that
  # run expired, so it can say so.
  defp assign_selection_run(socket, project, run) do
    {selection_run, expired?} =
      case Selections.run_for_test_run(project.id, run) do
        {:ok, selection_run} -> {selection_run, false}
        {:error, :expired} -> {nil, true}
        {:error, :none} -> {nil, false}
      end

    socket
    |> assign(:selection_run, selection_run)
    |> assign(:selection_expired?, expired?)
  end

  defp assign_shard_rows(socket, run) do
    shard_plan =
      case Map.get(run, :shard_plan) do
        nil -> nil
        plan -> ClickHouseRepo.preload(plan, [:modules, :test_suites])
      end

    expected_shard_count =
      case shard_plan do
        %{shard_count: count} -> count
        _ -> 0
      end

    target_counts = target_counts_by_shard(shard_plan)

    reported_shards = Tuist.Shards.Analytics.shard_metrics(run.id)

    reported_indices = MapSet.new(reported_shards, & &1.shard_index)

    unreported_status = unreported_shard_status(run)

    pending_rows =
      if expected_shard_count > 0 do
        0..(expected_shard_count - 1)
        |> Enum.reject(&MapSet.member?(reported_indices, &1))
        |> Enum.map(fn index ->
          %{shard_index: index, actual_duration_ms: nil, status: unreported_status}
        end)
      else
        []
      end

    all_shards =
      (reported_shards ++ pending_rows)
      |> Enum.sort_by(& &1.shard_index)
      |> Enum.map(fn shard ->
        Map.put(shard, :target_count, Map.get(target_counts, shard.shard_index, 0))
      end)
      |> Enum.with_index(fn shard, idx -> Map.put(shard, :id, idx) end)

    socket
    |> assign(:shard_rows, all_shards)
    |> assign(:expected_shard_count, expected_shard_count)
    |> assign(:display_duration, run.duration)
  end

  # A shard that is still executing has no `shard_runs` row yet, since its
  # first report is the one it sends on finishing. A run also goes terminal as
  # soon as any single shard fails, so shards still outstanding on a run that
  # just failed are as likely to be running as to be lost. Only once the run
  # has outlived the window the reaper gives up on can a missing row be read
  # as a shard that will never report.
  defp unreported_shard_status(run) do
    if transient?(run.status) or within_reporting_window?(run) do
      "pending"
    else
      "not_reported"
    end
  end

  defp within_reporting_window?(%{ran_at: %NaiveDateTime{} = ran_at}) do
    cutoff = NaiveDateTime.add(NaiveDateTime.utc_now(), -Tests.stale_run_window_hours(), :hour)
    NaiveDateTime.after?(ran_at, cutoff)
  end

  defp within_reporting_window?(_run), do: false

  defp target_counts_by_shard(%ShardPlan{granularity: "suite"} = plan) do
    Enum.frequencies_by(plan.test_suites, & &1.shard_index)
  end

  defp target_counts_by_shard(%ShardPlan{} = plan) do
    Enum.frequencies_by(plan.modules, & &1.shard_index)
  end

  defp target_counts_by_shard(_), do: %{}
end
