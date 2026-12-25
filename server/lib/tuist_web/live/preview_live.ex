defmodule TuistWeb.PreviewLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.Terminal
  import TuistWeb.Previews.PlatformTag
  import TuistWeb.Previews.RanByBadge

  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.AppBuild
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Simulators
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.Helpers.PreviewInstallURLs
  alias TuistWeb.Utilities.SHA

  def mount(%{"id" => preview_id} = _params, _session, %{assigns: %{selected_project: selected_project}} = socket) do
    preview = get_current_preview(preview_id, selected_project, socket.assigns[:current_user])

    layout =
      if TuistWeb.Authentication.authenticated?(socket.assigns) or
           selected_project.visibility == :public do
        {TuistWeb.Layouts, :project}
      else
        false
      end

    preview = Tuist.Repo.preload(preview, :project)

    user_agent = UAParser.parse(get_connect_info(socket, :user_agent))
    current_user = Map.get(socket.assigns, :current_user)

    can_delete_preview = Authorization.authorize(:preview_delete, current_user, preview.project) == :ok
    desktop_preview = AppBuilds.desktop_preview?(preview)
    preview_path = path(%URI{}, ~p"/#{preview.project.account.name}/#{preview.project.name}/previews/#{preview.id}")

    {
      :ok,
      socket
      |> assign(
        :head_title,
        dgettext("dashboard_previews", "%{display_name} · Tuist", display_name: preview.display_name)
      )
      |> assign(
        :preview,
        preview
      )
      |> assign(:desktop_preview, desktop_preview)
      |> assign(:cli_preview, Enum.any?(preview.app_builds, &(&1.type == :executable)))
      |> assign(
        OpenGraph.project_image_assigns(selected_project,
          title: preview.display_name || dgettext("dashboard_previews", "Preview"),
          subtitle:
            Enum.map_join(
              preview.supported_platforms || [],
              " · ",
              &(&1 |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize())
            ),
          badge: dgettext("dashboard_previews", "App preview")
        )
      )
      |> assign(
        :user_agent,
        user_agent
      )
      |> assign(
        :run_button_href,
        if(desktop_preview, do: nil, else: run_button_href(preview, user_agent))
      )
      |> assign(
        :preview_url,
        url(~p"/#{preview.project.account.name}/#{preview.project.name}/previews/#{preview.id}")
      )
      |> assign(
        :mobile_app_href,
        {:tuist, "//app#{preview_path}?#{URI.encode_query(%{"server" => String.trim_trailing(url(~p"/"), "/")})}"}
      )
      |> assign(:can_delete_preview, can_delete_preview)
      # Phones install the app instead, so they get no browser option.
      |> assign(
        :simulator_run,
        if(user_agent.os.family not in ["iOS", "Android"], do: simulator_run(preview, current_user))
      )
      |> assign(:starting_simulator, false)
      |> assign(:simulator_error, nil),
      layout: layout
    }
  end

  attr(:title, :string, required: true)
  attr(:value, :string, required: true)

  def preview_metadata_item(assigns) do
    ~H"""
    <div class="preview__extra-metadata-item">
      <p class="preview__extra-metadata-item__title">
        {@title}
      </p>
      <p class="preview__extra-metadata-item__value">
        {@value}
      </p>
    </div>
    """
  end

  defp run_button_href(preview, user_agent) do
    case {user_agent.os.family, AppBuilds.latest_ipa_app_build_for_preview(preview)} do
      {"iOS", %AppBuild{}} ->
        {String.to_atom("itms-services"),
         PreviewInstallURLs.itms_services_path(preview.project.account.name, preview.project.name, preview)}

      {"iOS", _} ->
        nil

      _ ->
        {:tuist,
         "open-preview?server_url=#{TuistWeb.Endpoint.url()}&preview_id=#{preview.id}&full_handle=#{preview.project.account.name}/#{preview.project.name}"}
    end
  end

  def handle_event(
        "delete_preview",
        _params,
        %{assigns: %{preview: preview, selected_project: selected_project}} = socket
      ) do
    current_user = Map.get(socket.assigns, :current_user)

    if Authorization.authorize(:preview_delete, current_user, preview.project) == :ok do
      AppBuilds.delete_preview!(preview)

      {
        :noreply,
        push_navigate(socket,
          to: ~p"/#{selected_project.account.name}/#{selected_project.name}/previews"
        )
      }
    else
      {:noreply, socket}
    end
  end

  # Runs the preview on one of the person's own simulators of its platform
  # when one is ready or booting, else on a new one, which answers as soon as
  # its row exists. Either way the simulator's page follows the boot,
  # installs and launches the preview (`?preview=`), then streams the device.
  # Access is rechecked, since an open page can outlive it.
  def handle_event("run_in_simulator", _params, %{assigns: %{starting_simulator: false}} = socket) do
    %{preview: preview} = socket.assigns
    user = Map.get(socket.assigns, :current_user)
    account = preview.project.account

    case simulator_run(preview, user) do
      platform when platform in [:ios, :android] ->
        {:noreply,
         socket
         |> assign(starting_simulator: true, simulator_error: nil)
         |> start_async(:run_in_simulator, fn ->
           case Simulators.reusable(account, user, platform) do
             nil ->
               body = %{
                 "platform" => Atom.to_string(platform),
                 "device" => Simulators.default_device(platform),
                 "wait_seconds" => 0
               }

               :create_simulator
               |> Query.run(account, body, user)
               |> Query.audit(:create_simulator, account, user, nil)
               |> Query.record_activity(:create_simulator, account, body, user, :dashboard)

             simulator ->
               {:ok, simulator}
           end
         end)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("run_in_simulator", _params, socket), do: {:noreply, socket}

  def handle_async(:run_in_simulator, {:ok, {:ok, simulator}}, %{assigns: %{preview: preview}} = socket) do
    {:noreply,
     push_navigate(socket,
       to: ~p"/#{preview.project.account.name}/simulators/#{simulator.id}?#{[preview: preview.id]}"
     )}
  end

  def handle_async(:run_in_simulator, result, socket) do
    message =
      case result do
        {:ok, {:error, reason}} -> Query.error(reason).message
        _ -> dgettext("dashboard_previews", "The simulator could not be started. Please retry.")
      end

    {:noreply, assign(socket, starting_simulator: false, simulator_error: message)}
  end

  # The simulator platform the preview runs on, or nil when the person may
  # not run simulators in the account or the preview has no build a
  # simulator runs, in which case the page offers no button.
  defp simulator_run(preview, user) do
    account = preview.project.account

    if FeatureFlags.sandboxes_enabled?(account) and FeatureFlags.cloud_simulators_enabled?(account) and
         Authorization.authorize(:sandboxes_write, user, account) == :ok do
      Simulators.preview_platform(preview)
    end
  end

  # The project's page already let the visitor in, which a public project does
  # for everyone; a remote build's preview is its members' only.
  defp get_current_preview(preview_id, selected_project, user) do
    case AppBuilds.preview_by_id(preview_id,
           project_id: selected_project.id,
           preload: [:created_by_account, :app_builds, project: [:account]]
         ) do
      {:error, :not_found} ->
        raise NotFoundError, "Preview not found."

      {:ok, preview} ->
        if AppBuilds.remote_build_preview?(preview) and
             Authorization.authorize(:remote_build_preview_read, user, selected_project) != :ok do
          raise NotFoundError, "Preview not found."
        end

        preview

      {:error, _} ->
        raise NotFoundError,
              "Preview not found."
    end
  end
end
