defmodule TuistWeb.RepositorySnapshotBuildsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  alias Tuist.Authorization
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Query
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive

  @impl true
  def mount(_params, _session, socket) do
    authorize!(socket)
    if connected?(socket), do: Process.send_after(self(), :refresh, 5_000)
    {:ok, assign(socket, head_title: dgettext("dashboard_sandboxes", "Snapshot builds"))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    page =
      case Integer.parse(params["page"] || "1") do
        {page, ""} when page in 1..100_000 -> page
        _ -> 1
      end

    {:noreply, socket |> assign(page: page, build_id: params["build_id"]) |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, 5_000)
    {:noreply, load(socket)}
  end

  # Every event rechecks the page's authorization: a repository setup runs its
  # script with the account's CI cache access.
  @impl true
  def handle_event("save_repository_setup", %{"repository" => repository, "setup_script" => script}, socket) do
    authorize!(socket)

    case Query.run(:put_repository_setup, socket.assigns.selected_account, %{
           "repository" => String.trim(repository),
           "setup_script" => script
         }) do
      {:ok, setup} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("dashboard_sandboxes", "Saved the setup of %{repository}. Its snapshot is building.",
             repository: setup.repository
           )
         )
         |> load()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, Query.error(reason).message)}
    end
  end

  def handle_event("delete_repository_setup", %{"repository" => repository}, socket) do
    authorize!(socket)

    case Query.run(:delete_repository_setup, socket.assigns.selected_account, %{"repository" => repository}) do
      {:ok, _deleted} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("dashboard_sandboxes", "Deleted the setup of %{repository}.", repository: repository)
         )
         |> load()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, Query.error(reason).message)}
    end
  end

  def handle_event("rebuild", %{"repository" => repository, "platform" => platform} = params, socket) do
    authorize!(socket)

    params = %{"repository" => repository, "platform" => platform, "template" => params["template"]}

    case Query.run(:create_snapshot_build, socket.assigns.selected_account, params) do
      {:ok, build} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("dashboard_sandboxes", "Rebuilding the snapshot of %{repository}.", repository: repository)
         )
         |> push_navigate(to: ~p"/#{socket.assigns.selected_account.name}/sandboxes/snapshot-builds/#{build.id}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, Query.error(reason).message)}
    end
  end

  defp authorize!(socket) do
    %{selected_account: account, current_user: user} = socket.assigns
    SandboxesLive.ensure_available!(user, account)
    if Authorization.authorize(:account_update, user, account) != :ok, do: raise(NotFoundError)
  end

  defp load(socket) do
    authorize!(socket)
    account = socket.assigns.selected_account

    if id = socket.assigns.build_id do
      case Query.run(:show_snapshot_build, account, %{"build_id" => id}) do
        {:ok, build} -> assign(socket, build: build)
        {:error, _} -> raise NotFoundError
      end
    else
      {:ok, page} = Query.run(:list_snapshot_builds, account, %{"page" => socket.assigns.page})
      {:ok, %{repository_setups: setups}} = Query.run(:list_repository_setups, account, %{})

      assign(socket,
        builds: page.builds,
        pagination: page.pagination_metadata,
        build: nil,
        repository_setups: setups
      )
    end
  end

  defp state_color("ready"), do: "success"
  defp state_color("failed"), do: "destructive"
  defp state_color("building"), do: "warning"
  defp state_color(_), do: "neutral"

  defp state_label("ready"), do: dgettext("dashboard_sandboxes", "Ready")
  defp state_label("failed"), do: dgettext("dashboard_sandboxes", "Failed")
  defp state_label("building"), do: dgettext("dashboard_sandboxes", "Building")
  defp state_label(_), do: dgettext("dashboard_sandboxes", "Cancelled")

  defp timing(build) do
    if build.started_at do
      "#{DateTime.diff(build.finished_at || DateTime.utc_now(), build.started_at)}s"
    else
      dgettext("dashboard_sandboxes", "Not started")
    end
  end

  defp setup_script_placeholder do
    """
    mise install
    tuist install
    tuist generate --no-open
    xcodebuild build -workspace App.xcworkspace -scheme App -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
    """
  end
end
