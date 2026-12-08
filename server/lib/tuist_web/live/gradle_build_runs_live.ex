defmodule TuistWeb.GradleBuildRunsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.EmptyCardSection
  import TuistWeb.Runs.ProjectWithTags
  import TuistWeb.Runs.RanByBadge

  alias Noora.Filter
  alias Tuist.Accounts
  alias Tuist.Gradle
  alias Tuist.Repo
  alias TuistWeb.Components.BuildHealth
  alias TuistWeb.Utilities.Query
  alias TuistWeb.Utilities.SHA

  @page_size 20

  def assign_mount(socket) do
    project = socket.assigns.selected_project
    tags = Gradle.project_build_tags(project)
    assign(socket, :available_filters, define_filters(project, tags))
  end

  def assign_handle_params(socket, params) do
    build_runs_sort_by = params["build-runs-sort-by"] || "ran-at"
    build_runs_sort_order = params["build-runs-sort-order"] || "desc"
    search = params["search"] || ""
    uri = URI.new!("?" <> URI.encode_query(params))

    socket
    |> assign(:uri, uri)
    |> assign(:current_params, params)
    |> assign(:build_runs_sort_by, build_runs_sort_by)
    |> assign(:build_runs_sort_order, build_runs_sort_order)
    |> assign(:build_runs_search, search)
    |> assign_build_runs(params)
  end

  def handle_event_add_filter(filter_id, socket) do
    updated_params =
      filter_id
      |> Filter.Operations.add_filter_to_query(socket)
      |> Map.put("page", "1")

    account_name = socket.assigns.selected_project.account.name
    project_name = socket.assigns.selected_project.name

    socket
    |> push_patch(to: ~p"/#{account_name}/#{project_name}/builds/build-runs?#{updated_params}")
    |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
    |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})
  end

  def handle_event_search(search, socket) do
    account_name = socket.assigns.selected_project.account.name
    project_name = socket.assigns.selected_project.name

    query =
      (socket.assigns.uri.query || "")
      |> URI.decode_query()
      |> Map.put("search", search)
      |> Map.put("page", "1")

    push_patch(
      socket,
      to: ~p"/#{account_name}/#{project_name}/builds/build-runs?#{query}",
      replace: true
    )
  end

  def handle_event_update_filter(params, socket) do
    updated_query_params =
      params
      |> Filter.Operations.update_filters_in_query(socket)
      |> Map.put("page", "1")

    account_name = socket.assigns.selected_project.account.name
    project_name = socket.assigns.selected_project.name

    socket
    |> push_patch(to: ~p"/#{account_name}/#{project_name}/builds/build-runs?#{updated_query_params}")
    |> push_event("close-dropdown", %{id: "all", all: true})
    |> push_event("close-popover", %{id: "all", all: true})
  end

  defp assign_build_runs(
         %{
           assigns: %{
             selected_project: project,
             build_runs_sort_by: build_runs_sort_by,
             build_runs_sort_order: build_runs_sort_order,
             build_runs_search: search,
             available_filters: available_filters
           }
         } = socket,
         params
       ) do
    filters = Filter.Operations.decode_filters_from_query(params, available_filters)

    base_flop_filters = [
      %{field: :project_id, op: :==, value: project.id}
    ]

    base_flop_filters =
      if search == "" do
        base_flop_filters
      else
        base_flop_filters ++ [%{field: :root_project_name, op: :=~, value: search}]
      end

    {ran_by_filters, remaining_filters} = Enum.split_with(filters, &(&1.id == "ran_by"))
    {is_ci_filters, remaining_filters} = Enum.split_with(remaining_filters, &(&1.id == "is_ci"))
    {requested_tasks_filters, remaining_filters} = Enum.split_with(remaining_filters, &(&1.id == "requested_tasks"))

    filter_flop_filters = Filter.Operations.convert_filters_to_flop(remaining_filters)

    ran_by_flop_filters =
      Enum.flat_map(ran_by_filters, fn
        %{value: :ci, operator: op} ->
          [%{field: :is_ci, op: op, value: true}]

        %{value: value, operator: :==} when not is_nil(value) ->
          [
            %{field: :is_ci, op: :==, value: false},
            %{field: :verified_actor, op: :==, value: value}
          ]

        %{value: value, operator: op} when not is_nil(value) ->
          [%{field: :verified_actor, op: op, value: value}]

        _ ->
          []
      end)

    is_ci_flop_filters =
      Enum.flat_map(is_ci_filters, fn
        %{value: :ci, operator: op} ->
          [%{field: :is_ci, op: op, value: true}]

        %{value: :local, operator: op} ->
          [%{field: :is_ci, op: op, value: false}]

        _ ->
          []
      end)

    requested_tasks_query_filters =
      Enum.flat_map(requested_tasks_filters, fn
        %{value: value, operator: :=~} when is_binary(value) and value != "" ->
          [{:has, value}]

        %{value: value, operator: :"!=~"} when is_binary(value) and value != "" ->
          [{:not_has, value}]

        _ ->
          []
      end)

    flop_filters = base_flop_filters ++ filter_flop_filters ++ ran_by_flop_filters ++ is_ci_flop_filters

    order_by = sort_fields(build_runs_sort_by)

    order_directions =
      case build_runs_sort_order do
        "asc" -> [:asc]
        _ -> [:desc]
      end

    page = String.to_integer(params["page"] || "1")

    flop_params = %{
      filters: flop_filters,
      page: page,
      page_size: @page_size,
      order_by: order_by,
      order_directions: List.duplicate(hd(order_directions), length(order_by))
    }

    {builds, meta} =
      Gradle.list_builds(project.id, flop_params,
        requested_tasks_filters: requested_tasks_query_filters,
        failure_category: true
      )

    builds = Repo.preload(builds, :built_by_account)

    socket
    |> assign(:active_filters, filters)
    |> assign(:build_runs, builds)
    |> assign(:build_runs_page, meta.current_page)
    |> assign(:build_runs_page_count, meta.total_pages)
  end

  def column_patch_sort(
        %{uri: uri, build_runs_sort_by: build_runs_sort_by, build_runs_sort_order: build_runs_sort_order},
        column_value
      ) do
    sort_order =
      case {build_runs_sort_by == column_value, build_runs_sort_order} do
        {true, "asc"} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "desc"
      end

    query_params =
      uri.query
      |> URI.decode_query()
      |> Map.put("build-runs-sort-by", column_value)
      |> Map.put("build-runs-sort-order", sort_order)
      |> Map.put("page", "1")

    "?#{URI.encode_query(query_params)}"
  end

  defp sort_fields("failure-category"), do: [:failure_category, :inserted_at, :id]
  defp sort_fields("duration"), do: [:duration_ms]
  defp sort_fields(_), do: [:inserted_at]

  defp define_filters(project, tags) do
    base = [
      BuildHealth.category_filter(),
      %Filter.Filter{
        id: "status",
        field: :status,
        display_name: dgettext("dashboard_gradle", "Status"),
        searchable: false,
        type: :option,
        options: ["success", "failure", "cancelled"],
        options_display_names: %{
          "success" => dgettext("dashboard_gradle", "Passed"),
          "failure" => dgettext("dashboard_gradle", "Failed"),
          "cancelled" => dgettext("dashboard_gradle", "Cancelled")
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "claimed_actor_id",
        field: :claimed_actor_id,
        display_name: dgettext("dashboard_gradle", "Reported name"),
        placeholder: dgettext("dashboard_gradle", "Enter reported name"),
        type: :text,
        operator: :==,
        value: ""
      },
      %Filter.Filter{
        id: "git_branch",
        field: :git_branch,
        display_name: dgettext("dashboard_gradle", "Branch"),
        placeholder: dgettext("dashboard_gradle", "Enter branch"),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "requested_tasks",
        field: :requested_tasks,
        display_name: dgettext("dashboard_gradle", "Requested tasks"),
        placeholder: dgettext("dashboard_gradle", "Enter requested tasks"),
        type: :list,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "is_ci",
        field: :is_ci,
        display_name: dgettext("dashboard_gradle", "Environment"),
        searchable: false,
        type: :option,
        options: [:ci, :local],
        options_display_names: %{
          ci: dgettext("dashboard_gradle", "CI"),
          local: dgettext("dashboard_gradle", "Local")
        },
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "gradle_version",
        field: :gradle_version,
        display_name: dgettext("dashboard_gradle", "Gradle version"),
        placeholder: dgettext("dashboard_gradle", "Enter Gradle version"),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "java_version",
        field: :java_version,
        display_name: dgettext("dashboard_gradle", "Java version"),
        placeholder: dgettext("dashboard_gradle", "Enter Java version"),
        type: :text,
        operator: :=~,
        value: ""
      }
    ]

    ran_by_filter =
      if Accounts.organization?(project.account) do
        {:ok, organization} = Accounts.get_organization_by_id(project.account.organization_id)

        users = Accounts.get_organization_members(organization)

        [
          %Filter.Filter{
            id: "ran_by",
            field: :ran_by,
            display_name: dgettext("dashboard_gradle", "Ran by"),
            type: :option,
            searchable: true,
            options: [:ci] ++ Enum.map(users, fn user -> user.account.id end),
            options_display_names:
              Map.merge(
                %{ci: "CI"},
                Map.new(users, fn user -> {user.account.id, user.account.name} end)
              ),
            operator: :==,
            value: nil
          }
        ]
      else
        []
      end

    tag_filter =
      if Enum.empty?(tags) do
        []
      else
        [
          %Filter.Filter{
            id: "custom_tags",
            field: :custom_tags,
            display_name: dgettext("dashboard_gradle", "Tags"),
            type: :option,
            searchable: true,
            options: tags,
            options_display_names: Map.new(tags, &{&1, &1}),
            operator: :contains,
            value: nil
          }
        ]
      end

    base ++ tag_filter ++ ran_by_filter
  end
end
