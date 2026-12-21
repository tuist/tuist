defmodule TuistWeb.SimulatorLive do
  @moduledoc """
  A cloud simulator's live view on the dashboard: the `SimulatorScreen` hook
  plays simstream's H.264 stream and sends touches and keys back. The page
  connects to the sandbox-ports gateway from the Tuist origin with a grant for
  the viewer's sign-in session (`Simulators.page_view/2`), so a teammate an
  agent sends the link to can use the simulator without any setup. Beside the
  device, the page shows the simulator's details and follows an app's log,
  which simstream streams over the same socket. A simulator created here
  (`TuistWeb.SimulatorsLive`) arrives still booting, so the page polls it
  until it is ready. Members who may create sandboxes also delete the
  simulator and install a Preview on it from here.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, relative_time: 1, time: 1]

  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Simulators
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SimulatorLive.DeviceFrame

  @custom_log_app "__custom__"
  @boot_poll_ms 2_000

  @impl true
  def mount(%{"simulator_id" => id}, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)
    if !FeatureFlags.cloud_simulators_enabled?(account), do: raise(NotFoundError)

    simulator =
      case Simulators.get(account, id) do
        {:ok, simulator} -> simulator
        {:error, _} -> raise NotFoundError
      end

    socket =
      assign(socket,
        head_title:
          "#{simulator.device_type} · #{dgettext("dashboard_sandboxes", "Simulators")} · #{account.name} · Tuist",
        simulator: simulator,
        creator: Simulators.creator(simulator),
        logs_idle: logs_idle(simulator),
        installed_apps: [],
        apps_loading: false,
        selected_log_app: nil,
        log_app_options: log_app_options(simulator, []),
        frame: DeviceFrame.for_simulator(simulator),
        can_manage: can_manage?(user, account),
        previews: nil,
        installing: nil,
        deleting: false,
        state: :starting
      )

    {:ok, if(connected?(socket), do: open_when_ready(socket), else: socket)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] == "logs", do: :logs, else: :live
    {:noreply, socket |> assign(selected_tab: tab) |> refresh_apps_on_logs_tab(tab)}
  end

  @impl true
  # The hook asks again when its socket drops, for a fresh grant.
  def handle_event("reopen", _params, %{assigns: %{state: state}} = socket) when state not in [:starting, :booting] do
    {:noreply, open(socket)}
  end

  def handle_event("select_log_app", %{"value" => [value]}, socket) when is_binary(value) and value != "" do
    socket = assign(socket, selected_log_app: value)

    if value == @custom_log_app do
      {:noreply, socket}
    else
      {:noreply, push_event(socket, "simulator-logs-select", %{app: value, follow: true})}
    end
  end

  def handle_event("open_install", _params, %{assigns: %{can_manage: true, simulator: simulator}} = socket) do
    {:noreply,
     socket
     |> assign(previews: Simulators.installable_previews(simulator))
     |> push_event("open-modal", %{id: "simulator-install-modal"})}
  end

  def handle_event("dismiss_install", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "simulator-install-modal"})}

  def handle_event("install_preview", %{"id" => id}, %{assigns: %{installing: nil}} = socket) do
    if allowed?(socket) do
      simulator = socket.assigns.simulator
      user = socket.assigns.current_user

      {:noreply,
       socket
       |> assign(installing: id)
       |> start_async(:install, fn ->
         Simulators.install(simulator, {:preview, id}, launch: true, subject: user)
       end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("request_delete", _params, %{assigns: %{can_manage: true}} = socket),
    do: {:noreply, push_event(socket, "open-modal", %{id: "simulator-confirm-delete"})}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "simulator-confirm-delete"})}

  def handle_event("delete", _params, %{assigns: %{deleting: false}} = socket) do
    if allowed?(socket) do
      %{selected_account: account, current_user: user, simulator: simulator} = socket.assigns
      params = %{"simulator_id" => simulator.id}

      {:noreply,
       socket
       |> assign(deleting: true)
       |> push_event("close-modal", %{id: "simulator-confirm-delete"})
       |> start_async(:delete, fn ->
         :delete_simulator |> Query.run(account, params) |> Query.audit(:delete_simulator, account, user, nil)
       end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:poll_boot, socket), do: {:noreply, open_when_ready(socket)}

  @impl true
  def handle_async(:install, {:ok, {:ok, _result}}, socket) do
    {:noreply,
     socket
     |> assign(installing: nil)
     |> push_event("close-modal", %{id: "simulator-install-modal"})
     |> put_flash(:info, dgettext("dashboard_sandboxes", "The preview was installed and launched."))
     |> load_apps()}
  end

  def handle_async(:install, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        _ -> :unknown
      end

    {:noreply,
     socket
     |> assign(installing: nil)
     |> push_event("close-modal", %{id: "simulator-install-modal"})
     |> put_flash(:error, action_error_message(reason))}
  end

  def handle_async(:delete, {:ok, {:ok, _deleted}}, %{assigns: %{selected_account: account}} = socket) do
    {:noreply,
     socket
     |> put_flash(:info, dgettext("dashboard_sandboxes", "Simulator deleted."))
     |> push_navigate(to: ~p"/#{account.name}/simulators")}
  end

  def handle_async(:delete, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        _ -> :unknown
      end

    {:noreply, socket |> assign(deleting: false) |> put_flash(:error, action_error_message(reason))}
  end

  def handle_async(:view, {:ok, {:ok, view}}, socket) do
    {:noreply,
     socket
     |> assign(state: :streaming)
     |> push_event("simulator-view", %{url: view.websocket_url, token: view.stream_token})
     |> load_apps()}
  end

  def handle_async(:view, {:ok, {:error, reason}}, socket), do: {:noreply, fail(socket, error_message(reason))}
  def handle_async(:view, {:exit, _reason}, socket), do: {:noreply, fail(socket, error_message(:unknown))}

  def handle_async(:apps, {:ok, {:ok, %{apps: apps}}}, %{assigns: %{simulator: simulator}} = socket) do
    socket =
      assign(socket,
        installed_apps: apps,
        apps_loading: false,
        log_app_options: log_app_options(simulator, apps)
      )

    case {socket.assigns.selected_log_app, apps} do
      {nil, [first | _]} ->
        {:noreply,
         socket
         |> assign(selected_log_app: first.app_id)
         |> push_event("simulator-logs-select", %{app: first.app_id, follow: true})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async(:apps, {:ok, {:error, _reason}}, socket), do: {:noreply, assign(socket, apps_loading: false)}
  def handle_async(:apps, {:exit, _reason}, socket), do: {:noreply, assign(socket, apps_loading: false)}

  defp fail(socket, message) do
    socket |> assign(state: :failed) |> push_event("simulator-failed", %{message: message})
  end

  # A booting simulator has no device to stream yet: the page checks on it
  # until it is ready, and shows why when its boot failed.
  defp open_when_ready(%{assigns: %{simulator: %{state: :creating} = simulator, selected_account: account}} = socket) do
    case Simulators.get(account, simulator.id) do
      {:ok, %{state: :creating}} ->
        Process.send_after(self(), :poll_boot, @boot_poll_ms)

        socket
        |> assign(state: :booting)
        |> push_event("simulator-status", %{message: dgettext("dashboard_sandboxes", "Booting the simulator…")})

      {:ok, current} ->
        open_when_ready(assign(socket, simulator: current, frame: DeviceFrame.for_simulator(current)))

      {:error, _} ->
        socket
        |> put_flash(:error, dgettext("dashboard_sandboxes", "The simulator could not boot and was removed."))
        |> push_navigate(to: ~p"/#{account.name}/simulators")
    end
  end

  defp open_when_ready(%{assigns: %{simulator: %{state: :failed} = simulator}} = socket) do
    fail(
      socket,
      simulator.error_message || dgettext("dashboard_sandboxes", "The simulator could not boot.")
    )
  end

  defp open_when_ready(socket), do: open(socket)

  # Authorization and the flag are rechecked on every action, since an open
  # page can outlive both.
  defp allowed?(%{assigns: %{selected_account: account, current_user: user}}),
    do: FeatureFlags.cloud_simulators_enabled?(account) and can_manage?(user, account)

  defp can_manage?(user, account), do: Authorization.authorize(:sandboxes_write, user, account) == :ok

  # Starting simstream on the Mac takes a few seconds, so it runs outside
  # the LiveView process. Access is checked again in `page_view/2`.
  defp open(%{assigns: %{simulator: simulator, current_user_session: session}} = socket) do
    socket
    |> assign(state: :starting)
    |> start_async(:view, fn -> Simulators.page_view(simulator, session) end)
  end

  # Opening the Logs tab reloads the installed apps, so an app installed
  # since the page opened shows up in the picker.
  defp refresh_apps_on_logs_tab(%{assigns: %{state: :streaming, apps_loading: false}} = socket, :logs),
    do: load_apps(socket)

  defp refresh_apps_on_logs_tab(socket, _tab), do: socket

  defp load_apps(%{assigns: %{simulator: simulator, current_user_session: session}} = socket) do
    socket
    |> assign(apps_loading: true)
    |> start_async(:apps, fn -> Simulators.page_apps(simulator, session) end)
  end

  def short_id(id), do: String.slice(id, 0, 8)

  @doc """
  The device toolbar's buttons beside the device, in groups: navigation,
  then (on iOS) orientation and shake, then lock and screenshot. Each has a
  tooltip with its name and shortcut, as BrowserStack and Genymotion label
  theirs.
  """
  def device_control_groups(simulator) do
    android? = simulator.platform == :android

    [
      [
        android? &&
          control("back", "arrow_left", dgettext("dashboard_sandboxes", "Back"), nil, %{
            "data-simulator-button" => "back"
          }),
        control("home", "smart_home", dgettext("dashboard_sandboxes", "Home"), "⇧⌘H", %{
          "data-simulator-button" => "home"
        }),
        control("app-switcher", "stack_2", dgettext("dashboard_sandboxes", "App switcher"), "⌃⇧⌘H", %{
          "data-simulator-action" => "appswitcher"
        })
      ],
      [
        !android? &&
          control("rotate-left", "reload", dgettext("dashboard_sandboxes", "Rotate left"), "⌘←", %{
            "data-simulator-action" => "rotate",
            "data-direction" => "left"
          }),
        !android? &&
          control("rotate-right", "reload", dgettext("dashboard_sandboxes", "Rotate right"), "⌘→", %{
            "data-simulator-action" => "rotate",
            "data-direction" => "right"
          }),
        !android? &&
          control("shake", "arrows_exchange", dgettext("dashboard_sandboxes", "Shake"), "⌃⌘Z", %{
            "data-simulator-action" => "shake"
          })
      ],
      [
        control("lock", "lock", dgettext("dashboard_sandboxes", "Lock"), "⌘L", %{
          "data-simulator-button" => "lock"
        }),
        control("screenshot", "photo", dgettext("dashboard_sandboxes", "Save screenshot"), nil, %{
          "data-simulator-screenshot" => true
        })
      ]
    ]
    |> Enum.map(fn group -> Enum.filter(group, & &1) end)
    |> Enum.reject(&(&1 == []))
  end

  defp control(id, icon, label, shortcut, data) do
    %{
      id: "simulator-#{id}",
      icon: icon,
      label: label,
      title: if(shortcut, do: "#{label} (#{shortcut})", else: label),
      data: data
    }
  end

  def custom_log_app_value, do: @custom_log_app

  def log_app_options(simulator, installed_apps) do
    installed =
      Enum.map(installed_apps, fn app ->
        label = if app.name, do: "#{app.name} (#{app.app_id})", else: app.app_id
        %{value: app.app_id, label: label, icon: "apps"}
      end)

    installed_ids = MapSet.new(installed_apps, & &1.app_id)
    builtins = Enum.reject(builtin_log_apps(simulator), &MapSet.member?(installed_ids, &1.value))

    custom =
      if simulator.platform == :android do
        %{value: @custom_log_app, label: dgettext("dashboard_sandboxes", "Other package name…"), icon: "pencil"}
      else
        %{value: @custom_log_app, label: dgettext("dashboard_sandboxes", "Other bundle ID…"), icon: "pencil"}
      end

    installed ++ builtins ++ [custom]
  end

  defp builtin_log_apps(%{platform: :android}) do
    [
      %{value: "com.android.settings", label: "Settings (com.android.settings)", icon: "settings"},
      %{value: "com.android.chrome", label: "Chrome (com.android.chrome)", icon: "world"}
    ]
  end

  defp builtin_log_apps(_simulator) do
    [
      %{value: "com.apple.mobilesafari", label: "Safari (com.apple.mobilesafari)", icon: "world"},
      %{value: "com.apple.Preferences", label: "Settings (com.apple.Preferences)", icon: "settings"}
    ]
  end

  defp logs_idle(_simulator), do: dgettext("dashboard_sandboxes", "Pick an app to follow its log live.")

  defp action_error_message(:unknown), do: dgettext("dashboard_sandboxes", "Something went wrong. Please retry.")

  defp action_error_message(reason), do: Query.error(reason).message

  defp error_message({:invalid_state, _}),
    do: dgettext("dashboard_sandboxes", "The simulator is still booting. Reload the page in a moment.")

  defp error_message(reason) when reason in [:forbidden, :creator_only, :integration_sandbox, :guest_grant_exceeded],
    do: dgettext("dashboard_sandboxes", "You don't have access to this simulator's Mac.")

  defp error_message(:view_unavailable),
    do: dgettext("dashboard_sandboxes", "This simulator's host predates live view. Create a new simulator to watch it.")

  defp error_message(:ports_unavailable),
    do: dgettext("dashboard_sandboxes", "Live view is not available on this server.")

  defp error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The live view could not start. Reload the page to retry.")
end
