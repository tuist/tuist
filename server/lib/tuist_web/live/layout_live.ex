defmodule TuistWeb.LayoutLive do
  @moduledoc """
  Does necessary preprocessing before showing an app view.
  """

  use TuistWeb, :live_view

  import Phoenix.Component
  import TuistWeb.AppLayoutComponents

  alias Tuist.Accounts
  alias Tuist.AppBuilds
  alias Tuist.Authorization
  alias Tuist.Authorization.Access
  alias Tuist.CommandEvents
  alias Tuist.GitHub.Releases
  alias Tuist.Observability
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.OpenGraph

  def on_mount(:observability, _params, _session, socket) do
    Observability.clear()
    socket = put_observability_context(socket)

    socket =
      socket
      |> attach_hook(:observability, :handle_event, &observability_callback/3)
      |> attach_hook(:observability, :handle_async, &observability_callback/3)
      |> attach_hook(:observability, :handle_info, &observability_callback/2)

    socket =
      if socket.router do
        attach_hook(socket, :observability, :handle_params, &observability_callback/3)
      else
        socket
      end

    {:cont, socket}
  end

  def on_mount(
        :optional_project,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = params,
        session,
        socket
      ) do
    selected_project =
      Projects.get_project_by_account_and_project_handles(account_handle, project_handle, preload: [:account])

    socket = assign(socket, :selected_project, selected_project)

    if TuistWeb.Authentication.authenticated?(socket.assigns) or
         selected_project.visibility == :public do
      on_mount(:project, params, session, socket)
    else
      {:cont, socket}
    end
  end

  def on_mount(
        :project,
        %{"account_handle" => account_handle, "project_handle" => project_handle} = params,
        _session,
        socket
      )
      when is_binary(account_handle) and is_binary(project_handle) do
    current_user = socket.assigns[:current_user]

    selected_project =
      case Map.get(socket.assigns, :selected_project) do
        nil ->
          TuistWeb.Authorization.require_user_can_read_project(%{
            user: current_user,
            account_handle: account_handle,
            project_handle: project_handle
          })

        project ->
          if project_matches_handles?(project, account_handle, project_handle) do
            TuistWeb.Authorization.require_user_can_read_project(%{user: current_user, project: project})
          else
            TuistWeb.Authorization.require_user_can_read_project(%{
              user: current_user,
              account_handle: account_handle,
              project_handle: project_handle
            })
          end
      end

    %{account: selected_account} = selected_project
    Observability.set_context(current_user, %{selected_account: selected_account, selected_project: selected_project})

    # Dropdown contents only matter once the user can click them, so defer
    # the queries until the LiveView is connected.
    {selected_projects, current_user_accounts} =
      if connected?(socket) do
        organization_accounts =
          if is_nil(current_user) do
            []
          else
            user_accounts(current_user)
          end

        {get_projects(selected_account, current_user), organization_accounts}
      else
        {[], []}
      end

    {:cont,
     socket
     |> assign_current_path()
     |> append_breadcrumb(account_breadcrumb(selected_account, current_user_accounts))
     |> append_breadcrumb(project_breadcrumb(selected_project, selected_projects))
     |> assign_latest_app_release()
     |> assign(:selected_account, selected_account)
     |> assign(:selected_project, selected_project)
     |> assign(
       :previews_available,
       Project.supports_previews?(selected_project) or AppBuilds.has_previews?(selected_project)
     )
     |> assign(:current_user, current_user)
     |> assign(
       OpenGraph.project_image_assigns(selected_project,
         title: selected_project.name,
         subtitle: dgettext("dashboard_projects", "Project dashboard")
       )
     )
     |> assign(
       :selected_projects,
       selected_projects
     )
     |> assign_selected_run(params)}
  end

  def on_mount(:account, params, _session, socket) do
    current_user = socket.assigns[:current_user]

    # Deferred until connected — see :project.
    current_user_accounts =
      if connected?(socket) and not is_nil(current_user) do
        user_accounts(current_user)
      else
        []
      end

    selected_account =
      case {Map.get(params, "account_handle"), current_user} do
        {handle, _} when is_binary(handle) -> Accounts.get_account_by_handle(handle)
        {_, nil} -> nil
        {_, user} -> user.account
      end

    if is_nil(selected_account) do
      raise NotFoundError,
            dgettext("dashboard", "The account you are looking for doesn't exist or has been moved.")
    end

    Observability.set_context(current_user, %{selected_account: selected_account})

    {:cont,
     socket
     |> assign_current_path()
     |> append_breadcrumb(account_breadcrumb(selected_account, current_user_accounts))
     |> assign(
       :can_read_billing,
       Authorization.authorize(:billing_read, current_user, selected_account) == :ok
     )
     |> assign_latest_app_release()
     |> assign(:selected_account, selected_account)
     |> assign(:current_user, current_user)
     |> assign(:current_user_accounts, current_user_accounts)}
  end

  def on_mount(:ops, _params, _session, socket) do
    current_user = socket.assigns[:current_user]

    {:cont,
     socket
     |> assign_current_path()
     |> assign_latest_app_release()
     |> assign(:current_user, current_user)}
  end

  @doc """
  The account and project selectors for pages that belong to no account, such
  as personal settings. They stay on the project the user visited last while
  they can still open it, and otherwise on the account they land on.
  """
  def assign_personal_breadcrumbs(%{assigns: %{current_user: user}} = socket) do
    project = last_visited_project(socket, user)
    account = if project, do: project.account, else: Accounts.home_account(user)

    # Deferred until connected, as in the :project mount.
    {accounts, projects} =
      if connected?(socket),
        do: {user_accounts(user), if(project, do: get_projects(account, user), else: [])},
        else: {[], []}

    home =
      cond do
        project -> ~p"/#{account.name}/#{project.name}"
        account -> ~p"/#{account.name}/projects"
        true -> ~p"/organizations/new"
      end

    socket = assign(socket, :personal_home, home)
    socket = if account, do: append_breadcrumb(socket, account_breadcrumb(account, accounts)), else: socket
    if project, do: append_breadcrumb(socket, project_breadcrumb(project, projects)), else: socket
  end

  defp last_visited_project(_socket, %{last_visited_project_id: nil}), do: nil

  defp last_visited_project(socket, user) do
    with %Project{} = project <- Projects.get_project_by_id(user.last_visited_project_id),
         :ok <- Authorization.authorize(:dashboard_read, user, project),
         true <- TuistWeb.Authentication.account_requirement_met?(socket, project.account) do
      project
    else
      _ -> nil
    end
  end

  defp account_breadcrumb(selected_account, accounts) do
    %{
      label: selected_account.name,
      show_avatar: true,
      avatar_color: Accounts.avatar_color(selected_account),
      items:
        Enum.map(accounts, fn account ->
          %{
            label: account.name,
            value: account.id,
            selected: account.id == selected_account.id,
            href: ~p"/#{account.name}/projects",
            show_avatar: true,
            avatar_color: Accounts.avatar_color(account)
          }
        end),
      footer_items: [
        %{
          label: dgettext("dashboard", "Create organization"),
          value: "create-organization",
          href: ~p"/organizations/new",
          icon: "building_plus",
          selected: false
        }
      ]
    }
  end

  defp project_breadcrumb(%{account: account} = selected_project, projects) do
    %{
      label: selected_project.name,
      image: build_system_image(selected_project.build_system),
      items:
        Enum.map(projects, fn project ->
          %{
            label: project.name,
            value: project.id,
            selected: selected_project.id == project.id,
            href: ~p"/#{account.name}/#{project.name}",
            image: build_system_image(project.build_system)
          }
        end),
      footer_items: [
        %{
          label: dgettext("dashboard", "Create project"),
          value: "create-project",
          href: ~p"/projects/new?account_id=#{account.id}",
          icon: "circle_plus",
          selected: false
        }
      ]
    }
  end

  def observability_callback(_arg, _arg2, socket), do: {:cont, put_observability_context(socket)}
  def observability_callback(_arg, socket), do: {:cont, put_observability_context(socket)}

  defp put_observability_context(socket) do
    subject = socket.assigns[:current_user] || socket.assigns[:current_project] || socket.assigns[:current_subject]
    Observability.set_context(subject, socket.assigns)
    socket
  end

  defp user_accounts(user) do
    organization_accounts = user |> Accounts.get_user_organization_accounts() |> Enum.map(& &1.account)

    (organization_accounts ++ List.wrap(user.account))
    |> Enum.uniq_by(& &1.id)
    |> Enum.reject(&Accounts.organization_deleted?/1)
  end

  defp project_matches_handles?(
         %{account: %{name: account_handle}, name: project_handle},
         account_handle,
         project_handle
       ), do: true

  defp project_matches_handles?(_project, _account_handle, _project_handle), do: false

  defp assign_current_path(socket) do
    attach_hook(socket, :assign_current_path, :handle_params, fn _params, url, socket ->
      %{path: current_path, query: query} = URI.parse(url)

      # The page as it is shown, for links out of it to come back to
      # (such as a test run's back button, `TestRunLive.href/5`).
      current_path_and_query = if query in [nil, ""], do: current_path, else: current_path <> "?" <> query

      {:cont,
       socket
       |> assign(:current_path, current_path)
       |> assign(:current_path_and_query, current_path_and_query)}
    end)
  end

  defp get_projects(account, current_user) do
    # All projects share `account`, so the membership half of
    # `:project_url_access` is identical for every row. Resolve it once
    # rather than re-querying accounts/organizations/users_roles per project.
    user_belongs_to_account? =
      not is_nil(current_user) and
        Access.member?(Access.for(current_user, %{id: account.id}))

    account
    |> Projects.get_all_project_accounts()
    |> Enum.filter(fn %{project: project} ->
      user_belongs_to_account? or project.visibility == :public
    end)
    |> Enum.map(&%{&1.project | account: &1.account})
    |> Enum.sort_by(& &1.name)
  end

  defp assign_selected_run(socket, params) do
    if is_nil(params["run_id"]) do
      assign(socket, :selected_run, nil)
    else
      # The URL's project is the only one authorized, so a run of any other
      # project is treated as missing rather than shown under it.
      case CommandEvents.get_command_event_by_id(params["run_id"]) do
        {:ok, %{project_id: project_id} = run} when project_id == socket.assigns.selected_project.id ->
          assign(socket, :selected_run, run)

        _ ->
          raise NotFoundError,
                dgettext("dashboard", "The run you are looking for doesn't exist or has been moved.")
      end
    end
  end

  def assign_latest_app_release(socket) do
    assign_async(socket, :latest_app_release, &get_latest_app_release/0)
  end

  defp get_latest_app_release do
    latest_app_release = Releases.get_latest_app_release()

    latest_app_release =
      if not is_nil(latest_app_release) do
        latest_app_release.assets
        |> Enum.find(&String.ends_with?(&1.browser_download_url, "dmg"))
        |> Map.get(:browser_download_url)
      end

    {:ok, %{latest_app_release: latest_app_release}}
  end

  # The build system's logo, shown in the project breadcrumb in the avatar's
  # place. Cargo has no logo yet.
  defp build_system_image(:xcode), do: ~p"/images/build-systems/xcode.png"
  defp build_system_image(:gradle), do: ~p"/images/build-systems/gradle.png"
  defp build_system_image(:bazel), do: ~p"/images/build-systems/bazel.png"
  defp build_system_image(:mix), do: ~p"/images/build-systems/mix.png"
  defp build_system_image(:once), do: ~p"/images/build-systems/once.png"
  defp build_system_image(_), do: nil
end
