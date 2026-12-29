defmodule TuistWeb.SimulatorLive do
  @moduledoc """
  A cloud simulator's live view on the dashboard: the `SimulatorScreen` hook
  plays simstream's H.264 stream and sends touches and keys back. The page
  connects to the sandbox-ports gateway from the Tuist origin with a grant for
  the viewer's sign-in session (`Simulators.page_view/2`), so a teammate an
  agent sends the link to can use the simulator without any setup. Beside the
  device, the page shows the simulator's details and follows an app's log,
  which simstream streams over the same socket, and its activity timeline:
  what agents and people did to it, from where, as it happens
  (`Simulators.record_activity/3`). The page records its own viewer's
  gestures, which go to simstream without passing the server, from the
  hook's `activity` events. A simulator created here
  (`TuistWeb.SimulatorsLive`) arrives still booting, and one paused while
  unused is restored as the page opens (`Simulators.resume/1`), so the page
  polls it until it is ready. One paused from here (`Simulators.pause/2`) stays
  paused on every open page until someone resumes it. Members who may create
  sandboxes also pause or delete the simulator and install a Preview on it
  from here.

  The Artifacts tab lists the simulator's kept screenshots and recordings
  (`TuistWeb.SimulatorLive.Artifacts`), a page at a time. They outlive the
  simulator, so once it is deleted the page still opens with that tab alone
  while any are kept.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, relative_time: 1, time: 1]

  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Runners.Allowance
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.SimulatorArtifacts
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Utilities.ByteFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SimulatorLive.Artifacts
  alias TuistWeb.SimulatorLive.DeviceFrame
  alias TuistWeb.SimulatorLive.Network

  @custom_log_app "__custom__"
  @boot_poll_ms 2_000
  # Entries loaded at first and per "Show more" past them; the hook shows as
  # many as fit beside the device.
  @activity_page 100
  # What the hook reports of the viewer's gestures, and the details each
  # keeps with their values, those of `device_control_groups/1`'s buttons.
  @dashboard_activities %{
    "tap" => %{},
    "swipe" => %{},
    "type" => %{},
    "paste" => %{},
    "button" => %{"button" => ~w(back home lock)},
    "rotate" => %{"direction" => ~w(left right)},
    "shake" => %{},
    "app_switcher" => %{},
    "screenshot" => %{}
  }

  @previews_page 20
  @artifacts_page 24
  # The Network tab's rows per "Show more".
  @network_page 100
  # How often the Network tab asks the Mac for new requests while it shows.
  @network_poll_ms 2_000
  # The share of a free account's minutes from which the page warns that its
  # simulators will be paused, and how often it checks while open.
  @minutes_warning_percent 80
  @minutes_check_ms 60_000
  # Why `Simulators` refuses a viewer the simulator's Mac.
  @no_access [:forbidden, :creator_only, :integration_sandbox, :guest_grant_exceeded]

  @impl true
  def mount(
        %{"simulator_id" => id} = params,
        _session,
        %{assigns: %{selected_account: account, current_user: user}} = socket
      ) do
    SandboxesLive.ensure_available!(user, account)
    if !FeatureFlags.cloud_simulators_enabled?(account), do: raise(NotFoundError)

    case Simulators.get(account, id) do
      {:ok, simulator} -> {:ok, mount_simulator(socket, simulator, params)}
      {:error, _} -> {:ok, mount_ended(socket, id)}
    end
  end

  # A deleted simulator's page shows what it kept, while anything is kept.
  defp mount_ended(%{assigns: %{selected_account: account}} = socket, id) do
    case SimulatorArtifacts.list(account, id, limit: 1) do
      [] ->
        raise NotFoundError

      [latest] ->
        socket
        |> clear_flash()
        |> assign(
          head_title:
            "#{latest.device_type} · #{dgettext("dashboard_sandboxes", "Simulators")} · #{account.name} · Tuist",
          simulator: nil,
          simulator_id: id,
          device: %{device_type: latest.device_type, platform: latest.platform},
          can_manage: false,
          can_capture: false,
          confirm_preview: nil,
          capturing: false,
          minutes_used: nil
        )
        |> load_artifacts()
    end
  end

  defp mount_simulator(%{assigns: %{selected_account: account, current_user: user}} = socket, simulator, params) do
    # A flash left over from another page, such as the login's "Welcome
    # back!", would otherwise surface here: the page only shows its own.
    socket =
      socket
      |> clear_flash()
      |> assign(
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
        recent_previews?: can_manage?(user, account) and Simulators.recent_installable_previews?(simulator),
        install_projects: [],
        install_project: nil,
        install_search: "",
        install_limit: @previews_page,
        install_more?: false,
        installing: nil,
        installing_name: nil,
        install_progress: nil,
        # A Preview to launch once the device is ready, which the preview
        # page's Run in simulator sends as `?preview=`.
        launch_preview: if(is_binary(params["preview"]) and can_manage?(user, account), do: params["preview"]),
        confirm_preview: nil,
        deleting: false,
        restoring_since: nil,
        moving?: false,
        state: :starting,
        viewed?: false,
        simulator_id: simulator.id,
        device: %{device_type: simulator.device_type, platform: simulator.platform},
        artifact_entries: [],
        artifact_count: 0,
        can_capture: Authorization.authorize(:sandboxes_update, user, account) == :ok,
        capturing: false,
        panel_tab: :activity,
        activity_marks: [],
        network_state: :loading,
        network_requests: [],
        network_cursor: nil,
        network_polling?: false,
        network_paused: false,
        network_full: false,
        network_filter: "",
        network_kind: "all",
        network_range: nil,
        network_limit: @network_page,
        network_selected: nil,
        network_detail_tab: "headers",
        network_exporting: false
      )
      |> load_activity(@activity_page)
      |> check_minutes()

    if connected?(socket), do: Simulators.subscribe_activity(simulator)

    if connected?(socket), do: open_on_mount(socket), else: socket
  end

  @impl true
  def handle_params(_params, _uri, %{assigns: %{simulator: nil}} = socket),
    do: {:noreply, assign(socket, selected_tab: :artifacts)}

  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        "logs" -> :logs
        "artifacts" -> :artifacts
        _ -> :live
      end

    {:noreply,
     socket
     |> assign(selected_tab: tab)
     |> refresh_apps_on_logs_tab(tab)
     |> load_artifacts_on_tab(tab)
     |> drop_preview_param(params)}
  end

  # Opening the page restores a paused simulator, but a page that only
  # reconnected, such as after a deploy, leaves it paused: nobody asked for it.
  defp open_on_mount(%{assigns: %{simulator: %{state: state}}} = socket) when state in [:pausing, :paused] do
    if (get_connect_params(socket)["_mounts"] || 0) > 0, do: stay_paused(socket), else: open_when_ready(socket)
  end

  defp open_on_mount(socket), do: open_when_ready(socket)

  # The connected mount took the Preview to launch, so a reload or a shared
  # link does not launch it again. The dead render keeps the parameter for it.
  defp drop_preview_param(socket, %{"preview" => _} = params) do
    if connected?(socket) do
      %{selected_account: account, simulator: simulator} = socket.assigns
      query = Map.take(params, ["tab"])
      push_patch(socket, to: ~p"/#{account.name}/simulators/#{simulator.id}?#{query}", replace: true)
    else
      socket
    end
  end

  defp drop_preview_param(socket, _params), do: socket

  @impl true
  # The hook asks again when its socket drops, for a fresh grant. Watching
  # keeps a simulator from pausing when idle, so one that paused meanwhile
  # lost its Mac at the end of the Mac's day: it is restored on another.
  def handle_event(
        "reopen",
        _params,
        %{assigns: %{state: state, selected_account: account, simulator: simulator}} = socket
      )
      when state not in [:starting, :booting, :pausing, :paused] do
    case Simulators.get(account, simulator.id) do
      {:ok, %{state: :ready} = current} ->
        {:noreply, socket |> assign(simulator: current) |> open()}

      {:ok, current} ->
        {:noreply, socket |> assign(simulator: current, moving?: true) |> open_when_ready()}

      {:error, _} ->
        {:noreply, fail(socket, dgettext("dashboard_sandboxes", "The simulator was deleted."))}
    end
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
     |> assign(
       install_projects: Simulators.installable_projects(simulator),
       install_project: nil,
       install_search: "",
       install_limit: @previews_page
     )
     |> load_previews()
     |> push_event("open-modal", %{id: "simulator-install-modal"})}
  end

  def handle_event("select_install_project", %{"value" => [value]}, socket) do
    project_id = Enum.find_value(socket.assigns.install_projects, &(to_string(&1.id) == value && &1.id))
    {:noreply, socket |> assign(install_project: project_id, install_limit: @previews_page) |> load_previews()}
  end

  def handle_event("search_install", %{"search" => search}, socket),
    do: {:noreply, socket |> assign(install_search: search, install_limit: @previews_page) |> load_previews()}

  # The list's bottom scrolled into view: the next page.
  def handle_event("more_previews", _params, %{assigns: %{install_more?: true}} = socket),
    do: {:noreply, socket |> assign(install_limit: socket.assigns.install_limit + @previews_page) |> load_previews()}

  def handle_event("dismiss_install", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "simulator-install-modal"})}

  def handle_event("install_preview", %{"id" => id}, %{assigns: %{installing: nil}} = socket) do
    if allowed?(socket) do
      preview = Enum.find(socket.assigns.previews || [], &(&1.id == id))

      # The modal closes at once; the stage shows the launch until it ends.
      {:noreply,
       socket
       |> push_event("close-modal", %{id: "simulator-install-modal"})
       |> launch(id, preview && preview_name(preview))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("pause", _params, %{assigns: %{simulator: %{state: :ready}, installing: nil}} = socket) do
    %{simulator: simulator, current_user: user} = socket.assigns

    if allowed?(socket) and can_pause?(socket.assigns) do
      # The save runs in a task of the server's; the page only polls the row.
      with {:ok, task} <- Simulators.pause(simulator, source: :dashboard, user_id: user.id), do: Task.ignore(task)
      {:noreply, socket |> clear_flash(:error) |> stay_paused()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("resume", _params, %{assigns: %{simulator: %{state: :paused}}} = socket),
    do: {:noreply, socket |> assign(restoring_since: nil, moving?: false) |> open_when_ready()}

  def handle_event(
        "confirm_launch",
        _params,
        %{assigns: %{installing: nil, launch_preview: id, confirm_preview: %{} = preview}} = socket
      )
      when is_binary(id) do
    socket = socket |> assign(launch_preview: nil) |> push_event("close-modal", %{id: "simulator-confirm-launch"})
    {:noreply, if(allowed?(socket), do: launch(socket, id, preview_name(preview)), else: socket)}
  end

  def handle_event("cancel_launch", _params, socket),
    do: {:noreply, socket |> assign(launch_preview: nil) |> push_event("close-modal", %{id: "simulator-confirm-launch"})}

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

  # The hook asks for older entries once every loaded one shows.
  def handle_event("show_more_activity", _params, %{assigns: %{activity_more?: true}} = socket),
    do: {:noreply, load_activity(socket, socket.assigns.activity_limit + @activity_page)}

  # The viewer's own gestures, which go to simstream without passing the
  # server: only the kinds and details the hook sends, never their text, and
  # only from who may use the simulator, as its stream requires.
  def handle_event("activity", %{"action" => action} = params, socket) when is_map_key(@dashboard_activities, action) do
    if allowed?(socket) do
      %{simulator: simulator, current_user: user} = socket.assigns
      kept = @dashboard_activities[action]
      details = params |> Map.take(Map.keys(kept)) |> Map.filter(fn {key, value} -> value in kept[key] end)
      Simulators.record_activity(simulator, action, source: :dashboard, user_id: user.id, details: details)
    end

    {:noreply, socket}
  end

  # The toolbar's Save screenshot downloads the frame in the browser; this
  # keeps a full capture of the device as an artifact beside it.
  def handle_event("keep_screenshot", _params, %{assigns: %{simulator: %{} = simulator, capturing: false}} = socket) do
    %{selected_account: account, current_user: user} = socket.assigns

    if Authorization.authorize(:sandboxes_update, user, account) == :ok do
      {:noreply,
       socket
       |> assign(capturing: true)
       |> start_async(:keep_screenshot, fn -> Simulators.screenshot(simulator) end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("panel_tab", %{"tab" => tab}, socket) when tab in ["activity", "network"] do
    {:noreply, socket |> assign(panel_tab: String.to_existing_atom(tab)) |> poll_network()}
  end

  def handle_event("show_more_requests", _params, socket),
    do: {:noreply, update(socket, :network_limit, &min(&1 + @network_page, Network.max_requests()))}

  def handle_event("network_filter", %{"filter" => filter}, socket),
    do: {:noreply, assign(socket, network_filter: filter)}

  def handle_event("network_kind", %{"kind" => kind}, socket) do
    if kind in Network.kinds(), do: {:noreply, assign(socket, network_kind: kind)}, else: {:noreply, socket}
  end

  # The waterfall's drag, in milliseconds since the epoch on the requests' clock.
  def handle_event("network_range", %{"from" => from, "to" => to}, socket) when is_integer(from) and is_integer(to) do
    {:noreply, assign(socket, network_range: if(to > from, do: {from, to}))}
  end

  def handle_event("network_range_clear", _params, socket), do: {:noreply, assign(socket, network_range: nil)}

  def handle_event("network_select", %{"id" => id}, socket) do
    %{simulator: simulator, current_user_session: session} = socket.assigns

    {:noreply,
     socket
     |> assign(network_selected: :loading, network_detail_tab: "headers")
     |> start_async(:network_detail, fn ->
       Simulators.page_network(simulator, session, :request, %{"request_id" => id})
     end)}
  end

  def handle_event("network_back", _params, socket), do: {:noreply, assign(socket, network_selected: nil)}

  def handle_event("network_detail_tab", %{"tab" => tab}, socket) when tab in ~w(headers request response timing),
    do: {:noreply, assign(socket, network_detail_tab: tab)}

  # The toggle sends `checked` as a boolean, the detail's Turn on button as text.
  def handle_event("network_full", %{"checked" => checked}, socket),
    do: {:noreply, network_settings(socket, %{"headers_and_bodies" => checked in [true, "true"]})}

  def handle_event("network_pause", %{"paused" => paused}, socket),
    do: {:noreply, network_settings(socket, %{"paused" => paused == "true"})}

  def handle_event("network_clear", _params, socket) do
    if allowed?(socket) do
      case network_query(socket, :network_clear, %{}) do
        {:ok, _} -> {:noreply, assign(socket, network_requests: [], network_range: nil, network_limit: @network_page)}
        _error -> {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("load_more_artifacts", _params, %{assigns: %{artifact_entries: [_ | _] = entries}} = socket) do
    %{selected_account: account, simulator_id: id} = socket.assigns
    last = List.last(entries).artifact

    more =
      account
      |> SimulatorArtifacts.list(id, limit: @artifacts_page, before: last)
      |> Artifacts.entries(account)

    {:noreply, assign(socket, artifact_entries: entries ++ more)}
  end

  def handle_event("network_har", _params, %{assigns: %{network_exporting: false}} = socket) do
    %{simulator: simulator, current_user_session: session} = socket.assigns

    {:noreply,
     socket
     |> assign(network_exporting: true)
     |> start_async(:network_har, fn -> Simulators.page_network(simulator, session, :har) end)}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:poll_network, socket), do: {:noreply, socket |> assign(network_polling?: false) |> poll_network()}

  def handle_info(:poll_boot, socket), do: {:noreply, open_when_ready(socket)}
  def handle_info(:check_minutes, socket), do: {:noreply, check_minutes(socket)}
  def handle_info(:poll_pause, %{assigns: %{state: :pausing}} = socket), do: {:noreply, stay_paused(socket)}
  def handle_info(:poll_pause, socket), do: {:noreply, socket}

  # Someone paused it, here or on another page.
  def handle_info(:simulator_pausing, %{assigns: %{state: state}} = socket) when state not in [:pausing, :paused],
    do: {:noreply, stay_paused(socket)}

  def handle_info(:simulator_pausing, socket), do: {:noreply, socket}

  # Someone else, or an agent's action, restored it.
  def handle_info(:simulator_resuming, %{assigns: %{state: :paused}} = socket),
    do: {:noreply, socket |> assign(restoring_since: nil, moving?: false) |> open_when_ready()}

  def handle_info(:simulator_resuming, socket), do: {:noreply, socket}

  def handle_info({:install_progress, id, bytes, total}, %{assigns: %{installing: id}} = socket) do
    {:noreply, assign(socket, install_progress: {bytes, total})}
  end

  # Left over from a launch that already ended.
  def handle_info({:install_progress, _id, _bytes, _total}, socket), do: {:noreply, socket}

  # At the limit, the stream drops its oldest entry, which "Show more" loads again.
  def handle_info({:simulator_activity, activity}, %{assigns: %{activity_limit: limit}} = socket) do
    count = socket.assigns.activity_count + 1

    {:noreply,
     socket
     |> assign(activity_empty?: false, activity_count: min(count, limit))
     |> assign(activity_marks: Enum.take([activity_mark(activity) | socket.assigns.activity_marks], @activity_page))
     |> assign(activity_more?: socket.assigns.activity_more? or count > limit)
     |> stream_insert(:activity, activity, at: 0, limit: limit)}
  end

  @impl true
  def handle_async(:install, {:ok, {:ok, _result}}, socket) do
    {:noreply,
     socket
     |> assign(installing: nil, installing_name: nil)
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
     |> assign(installing: nil, installing_name: nil)
     |> put_flash(:error, action_error_message(reason))}
  end

  def handle_async(:delete, {:ok, {:ok, _deleted}}, %{assigns: %{selected_account: account}} = socket) do
    {:noreply, push_navigate(socket, to: ~p"/#{account.name}/simulators")}
  end

  def handle_async(:delete, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        _ -> :unknown
      end

    {:noreply, socket |> assign(deleting: false) |> put_flash(:error, action_error_message(reason))}
  end

  def handle_async(:keep_screenshot, {:ok, {:ok, _shot}}, socket) do
    {:noreply, socket |> assign(capturing: false) |> load_artifacts()}
  end

  def handle_async(:keep_screenshot, _result, socket) do
    {:noreply,
     socket
     |> assign(capturing: false)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "The screenshot could not be kept. Try again in a moment."))}
  end

  # Paused while its stream was starting.
  def handle_async(:view, _result, %{assigns: %{state: state}} = socket) when state in [:pausing, :paused],
    do: {:noreply, socket}

  def handle_async(:view, {:ok, {:ok, view}}, socket) do
    {:noreply,
     socket
     |> record_view()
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

  def handle_async(:network, {:ok, {:ok, read}}, socket) do
    socket =
      assign(socket,
        network_state: :ready,
        network_requests: Network.merge(socket.assigns.network_requests, read),
        network_cursor: read.cursor,
        network_paused: read.paused,
        network_full: read.headers_and_bodies
      )

    {:noreply, schedule_network(socket, if(read.more, do: 0, else: @network_poll_ms))}
  end

  def handle_async(:network, {:ok, {:error, :network_unavailable}}, socket),
    do: {:noreply, assign(socket, network_state: :unavailable, network_polling?: false)}

  # Access the viewer lost takes what the page already read with it.
  def handle_async(:network, {:ok, {:error, reason}}, socket) when reason in @no_access do
    {:noreply,
     assign(socket, network_state: :forbidden, network_polling?: false, network_requests: [], network_selected: nil)}
  end

  def handle_async(:network, _result, socket) do
    state = if socket.assigns.network_state == :ready, do: :ready, else: :error
    {:noreply, socket |> assign(network_state: state) |> schedule_network(@network_poll_ms * 3)}
  end

  def handle_async(:network_detail, {:ok, {:ok, request}}, %{assigns: %{network_selected: :loading}} = socket),
    do: {:noreply, assign(socket, network_selected: request)}

  def handle_async(:network_detail, _result, socket), do: {:noreply, assign(socket, network_selected: nil)}

  def handle_async(:network_har, {:ok, {:ok, %{url: url}}}, socket) do
    {:noreply, socket |> assign(network_exporting: false) |> push_event("simulator-network-download", %{url: url})}
  end

  def handle_async(:network_har, _result, socket) do
    {:noreply,
     socket
     |> assign(network_exporting: false)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "Couldn't export the requests. Try again."))}
  end

  # Reads past the cursor while the Network tab shows, one read at a time.
  defp poll_network(%{assigns: %{panel_tab: :network, network_polling?: false, network_state: state}} = socket)
       when state not in [:unavailable, :forbidden] do
    %{simulator: simulator, network_cursor: cursor, current_user_session: session} = socket.assigns

    if simulator.state == :ready do
      socket
      |> assign(network_polling?: true)
      |> start_async(:network, fn -> Simulators.page_network(simulator, session, :requests, %{"cursor" => cursor}) end)
    else
      schedule_network(socket, @network_poll_ms)
    end
  end

  defp poll_network(socket), do: socket

  defp schedule_network(%{assigns: %{panel_tab: :network}} = socket, delay) do
    Process.send_after(self(), :poll_network, delay)
    assign(socket, network_polling?: true)
  end

  defp schedule_network(socket, _delay), do: assign(socket, network_polling?: false)

  defp network_settings(socket, params) do
    if allowed?(socket) do
      case network_query(socket, :network_settings, params) do
        {:ok, %{paused: paused, headers_and_bodies: full}} -> assign(socket, network_paused: paused, network_full: full)
        _ -> socket
      end
    else
      socket
    end
  end

  # A change the timeline shows, as one through the API would.
  defp network_query(%{assigns: %{selected_account: account, current_user: user, simulator: simulator}}, action, params) do
    params = Map.put(params, "simulator_id", simulator.id)

    {:simulator, action}
    |> Query.run(account, params)
    |> Query.record_activity({:simulator, action}, account, params, user, :dashboard)
  end

  defp activity_mark(activity), do: %{at: activity.inserted_at, label: activity_title(activity)}

  # A dropped socket reopens the view; the timeline shows the page opening it once.
  defp record_view(%{assigns: %{viewed?: true}} = socket), do: socket

  defp record_view(%{assigns: %{simulator: simulator, current_user: user}} = socket) do
    Simulators.record_activity(simulator, "viewed", source: :dashboard, user_id: user.id)
    assign(socket, viewed?: true)
  end

  # One more than shown says whether older entries remain.
  defp load_activity(%{assigns: %{simulator: simulator}} = socket, limit) do
    {activities, older} = simulator |> Simulators.activity(limit + 1) |> Enum.split(limit)

    socket
    |> assign(
      activity_limit: limit,
      activity_count: length(activities),
      activity_more?: older != [],
      activity_empty?: activities == [],
      activity_marks: Enum.map(activities, &activity_mark/1)
    )
    |> stream(:activity, activities, limit: limit, reset: true)
  end

  defp fail(socket, message) do
    socket |> assign(state: :failed) |> push_event("simulator-failed", %{message: message})
  end

  # A booting simulator has no device to stream yet: the page checks on it
  # until it is ready, and shows why when its boot failed.
  defp open_when_ready(%{assigns: %{simulator: %{state: :creating} = simulator, selected_account: account}} = socket) do
    case Simulators.get(account, simulator.id) do
      {:ok, %{state: :creating}} ->
        Process.send_after(self(), :poll_boot, @boot_poll_ms)
        seconds = max(DateTime.diff(DateTime.utc_now(), simulator.inserted_at), 0)

        socket
        |> assign(state: :booting)
        |> push_event("simulator-status", %{
          message: dgettext("dashboard_sandboxes", "Booting the simulator… %{seconds}\u00A0s", seconds: seconds)
        })

      {:ok, current} ->
        open_when_ready(assign(socket, simulator: current, frame: DeviceFrame.for_simulator(current)))

      {:error, _} ->
        fail(socket, dgettext("dashboard_sandboxes", "The simulator could not boot and was removed."))
    end
  end

  # A paused simulator is restored on a Mac of the account as the page opens,
  # and the page checks on it as on a booting one. One still being saved is
  # restored once it is paused. A restore that failed (no Mac had room, the
  # account's limits) leaves it paused, which the page reports. For who may
  # not use the simulator it stays paused.
  defp open_when_ready(%{assigns: %{simulator: %{state: state} = simulator, selected_account: account}} = socket)
       when state in [:pausing, :paused, :resuming] do
    case Simulators.get(account, simulator.id) do
      {:ok, %{state: :paused} = current} when not is_nil(socket.assigns.restoring_since) and state == :resuming ->
        fail(assign(socket, simulator: current), restore_failure(current))

      {:ok, %{state: :paused} = current} ->
        if allowed?(socket), do: restore(socket, current), else: stay_paused(socket)

      {:ok, %{state: current_state} = current} when current_state in [:pausing, :resuming] ->
        restoring(socket, current)

      {:ok, current} ->
        open_when_ready(assign(socket, simulator: current, frame: DeviceFrame.for_simulator(current)))

      {:error, _} ->
        fail(socket, dgettext("dashboard_sandboxes", "The simulator was deleted."))
    end
  end

  defp open_when_ready(%{assigns: %{simulator: %{state: :failed} = simulator}} = socket) do
    fail(
      socket,
      simulator.error_message || dgettext("dashboard_sandboxes", "The simulator could not boot.")
    )
  end

  # The page opened to launch a Preview streams the device and launches it
  # at once, under the stage's launching banner. Anyone can write such a
  # link, so on a simulator the viewer did not create, which
  # `Simulators.reusable/3` leaves alone too, the page asks first.
  defp open_when_ready(%{assigns: %{launch_preview: id}} = socket) when is_binary(id) do
    %{simulator: simulator, current_user: user} = socket.assigns
    socket = open(socket)

    cond do
      not allowed?(socket) -> assign(socket, launch_preview: nil)
      simulator.created_by_user_id == user.id -> socket |> assign(launch_preview: nil) |> launch(id, nil)
      true -> confirm_launch(socket, id)
    end
  end

  defp open_when_ready(socket), do: open(socket)

  # A simulator someone paused stays paused on the page until they resume it.
  # The hook closes its stream, so its drop does not reopen the view.
  defp stay_paused(%{assigns: %{simulator: simulator, selected_account: account}} = socket) do
    case Simulators.get(account, simulator.id) do
      {:ok, %{state: :pausing} = current} ->
        Process.send_after(self(), :poll_pause, @boot_poll_ms)

        socket
        |> assign(state: :pausing, simulator: current)
        |> push_event("simulator-paused", %{
          state: "pausing",
          message: dgettext("dashboard_sandboxes", "Saving the simulator's apps and data…")
        })

      {:ok, %{state: :paused} = current} ->
        socket
        |> assign(state: :paused, simulator: current)
        |> push_event("simulator-paused", %{state: "paused", message: paused_message(current)})

      # The save failed, which left it running on its Mac.
      {:ok, %{state: :ready} = current} ->
        socket
        |> assign(simulator: current)
        |> put_flash(
          :error,
          dgettext("dashboard_sandboxes", "The simulator could not be paused and is still running. Please retry.")
        )
        |> open()

      {:ok, current} ->
        open_when_ready(assign(socket, simulator: current, restoring_since: nil, moving?: false))

      {:error, _} ->
        fail(socket, dgettext("dashboard_sandboxes", "The simulator was deleted."))
    end
  end

  defp restoring(socket, %{state: state} = simulator) do
    Process.send_after(self(), :poll_boot, @boot_poll_ms)
    seconds = max(DateTime.diff(DateTime.utc_now(), socket.assigns.restoring_since || DateTime.utc_now()), 0)

    socket
    |> assign(state: :booting, simulator: %{simulator | state: if(state == :paused, do: :resuming, else: state)})
    |> push_event("simulator-status", %{message: restore_message(state, seconds, socket.assigns.moving?)})
  end

  # A free account's running iOS simulators are paused once it spends this
  # month's free minutes (`Simulators.reap/0`), where pausing is on, so the
  # page warns from @minutes_warning_percent of them used, checking again each
  # minute while it is open. `minutes_used` is the share used, nil without a
  # warning.
  defp check_minutes(%{assigns: %{selected_account: account, simulator: simulator}} = socket) do
    if connected?(socket), do: Process.send_after(self(), :check_minutes, @minutes_check_ms)
    free = Allowance.free_monthly_minutes(:macos)

    used =
      with true <- simulator.platform == :ios and FeatureFlags.simulator_pausing_enabled?(account),
           true <- Pricing.simulators_billing_started?() and free > 0,
           left when is_integer(left) <- Allowance.minutes_left(account),
           percent when percent >= @minutes_warning_percent <- div((free - left) * 100, free) do
        percent
      else
        _ -> nil
      end

    assign(socket, minutes_used: used)
  end

  # Paused because the account's free minutes ran out, the row says so.
  defp paused_message(%{error_code: "allowance_exhausted", error_message: message}) when is_binary(message), do: message
  defp paused_message(_simulator), do: dgettext("dashboard_sandboxes", "Paused. Its apps and data are saved.")

  # The row says why only when trying again cannot help.
  defp restore_failure(%{error_message: message}) when is_binary(message), do: message

  defp restore_failure(_simulator) do
    dgettext(
      "dashboard_sandboxes",
      "The simulator could not be restored on a Mac right now. It stays paused with its apps and data; reload the page to try again."
    )
  end

  defp limit_message(limit) do
    dgettext(
      "dashboard_sandboxes",
      "Your account already runs %{limit} simulators, as many as its limit allows. It stays paused with its apps and data; delete a simulator or wait until one is paused, then reload the page.",
      limit: limit
    )
  end

  defp restore_message(_state, seconds, true = _moving?),
    do:
      dgettext(
        "dashboard_sandboxes",
        "This simulator's Mac reached the end of its day, so the simulator was saved and is moving to another Mac. Its apps restart from their launch screen with their data. %{seconds} s",
        seconds: seconds
      )

  defp restore_message(:pausing, _seconds, _moving?),
    do: dgettext("dashboard_sandboxes", "Saving the simulator before restoring it…")

  defp restore_message(_state, seconds, _moving?),
    do: dgettext("dashboard_sandboxes", "Restoring the simulator… %{seconds} s", seconds: seconds)

  defp restore(socket, simulator) do
    case start_restore(socket, simulator) do
      {:ok, socket} -> restoring(socket, simulator)
      {:error, limit} -> fail(socket, limit_message(limit))
    end
  end

  # The restore runs in a task of the server's; the page only polls the row.
  # A paused simulator has no Mac, so the log names the simulator.
  defp start_restore(%{assigns: %{selected_account: account, current_user: user}} = socket, simulator) do
    case Simulators.resume(simulator) do
      {:error, {:simulator_limit, limit}} ->
        {:error, limit}

      started ->
        with {:ok, task} <- started do
          Sandboxes.log_account_action(account.id, "simulator #{simulator.id} resumed", user)
          Task.ignore(task)
        end

        {:ok, assign(socket, restoring_since: socket.assigns.restoring_since || DateTime.utc_now())}
    end
  end

  defp confirm_launch(%{assigns: %{selected_account: account, current_user: user}} = socket, id) do
    case Simulators.preview(account, id, user) do
      {:ok, preview} ->
        socket |> assign(confirm_preview: preview) |> push_event("open-modal", %{id: "simulator-confirm-launch"})

      {:error, reason} ->
        socket |> assign(launch_preview: nil) |> put_flash(:error, action_error_message(reason))
    end
  end

  defp preview_name(preview), do: preview.display_name || preview.bundle_identifier

  defp launch(%{assigns: %{selected_account: account, current_user: user, simulator: simulator}} = socket, id, name) do
    params = %{"simulator_id" => simulator.id, "preview_id" => id, "launch" => true}
    page = self()
    on_progress = fn bytes, total -> send(page, {:install_progress, id, bytes, total}) end

    socket
    |> assign(installing: id, installing_name: name, install_progress: nil)
    |> start_async(:install, fn ->
      # Its Mac's day may have ended since the page loaded it: restored first,
      # as every API and MCP action is.
      installed =
        with {:ok, current} <- Simulators.wake(simulator) do
          # Logged like the API's installs: the timeline goes with the simulator.
          with {:ok, host} <- Sandboxes.get_sandbox(account, current.sandbox_id),
               do: Sandboxes.log_guest_action(host, "dashboard simulator install", user)

          Simulators.install(current, {:preview, id}, launch: true, subject: user, on_progress: on_progress)
        end

      Query.record_activity(installed, {:simulator, :install}, account, params, user, :dashboard)
    end)
  end

  defp launch_detail(nil), do: dgettext("dashboard_sandboxes", "Preparing the download…")

  defp launch_detail({bytes, total}) when bytes < total do
    dgettext("dashboard_sandboxes", "Downloading %{downloaded} of %{total}",
      downloaded: ByteFormatter.format_bytes(bytes),
      total: ByteFormatter.format_bytes(total)
    )
  end

  defp launch_detail(_downloaded), do: dgettext("dashboard_sandboxes", "Installing it on the simulator…")

  # The bar shows a share only while the app downloads; otherwise it sweeps.
  defp download_percent({bytes, total}) when bytes < total, do: floor(bytes * 100 / total)
  defp download_percent(_progress), do: nil

  # Authorization and the flag are rechecked on every action, since an open
  # page can outlive both.
  defp allowed?(%{assigns: %{selected_account: account, current_user: user}}),
    do: FeatureFlags.cloud_simulators_enabled?(account) and can_manage?(user, account)

  @doc "Whether the page offers Pause: an emulator cannot be paused yet, nor any simulator without the account's flag."
  def can_pause?(%{simulator: simulator, selected_account: account}),
    do: simulator.platform == :ios and FeatureFlags.simulator_pausing_enabled?(account)

  @doc """
  The header's main action: `:pause` or `:resume`, with Delete in its menu,
  `:busy` while neither can be used, or `:delete` alone when the simulator
  cannot be paused.
  """
  def main_action(%{deleting: true} = assigns), do: if(can_pause?(assigns), do: :busy, else: :delete)
  def main_action(%{simulator: %{state: :paused}}), do: :resume
  def main_action(%{simulator: %{state: :failed}}), do: :delete

  def main_action(%{simulator: %{state: state}, installing: installing} = assigns) do
    cond do
      not can_pause?(assigns) -> :delete
      state == :ready and is_nil(installing) -> :pause
      true -> :busy
    end
  end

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

  # Agents add artifacts through the API, so the tab reads them as it opens.
  defp load_artifacts_on_tab(socket, :artifacts), do: load_artifacts(socket)
  defp load_artifacts_on_tab(socket, _tab), do: socket

  # The tab shows the newest page; Load more reads the next one after the
  # last shown, so captures made meanwhile don't shift it.
  defp load_artifacts(%{assigns: %{selected_account: account, simulator_id: id}} = socket) do
    assign(socket,
      artifact_entries: account |> SimulatorArtifacts.list(id, limit: @artifacts_page) |> Artifacts.entries(account),
      artifact_count: SimulatorArtifacts.count(account, id)
    )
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
          "data-simulator-screenshot" => true,
          "phx-click" => "keep_screenshot"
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

  @doc "What the timeline says an activity did, in one line."
  def activity_title(%{action: action, details: details}), do: activity_title(action, details)

  defp activity_title("created", %{"device_type" => device}),
    do: dgettext("dashboard_sandboxes", "Created %{device}", device: device)

  defp activity_title("created", _details), do: dgettext("dashboard_sandboxes", "Created the simulator")
  defp activity_title("paused", _details), do: dgettext("dashboard_sandboxes", "Paused the simulator")
  defp activity_title("viewed", _details), do: dgettext("dashboard_sandboxes", "Opened the live view")

  defp activity_title("installed", %{"app_id" => app}), do: dgettext("dashboard_sandboxes", "Installed %{app}", app: app)

  defp activity_title("installed", _details), do: dgettext("dashboard_sandboxes", "Installed an app")

  defp activity_title("launched", %{"app_id" => app}), do: dgettext("dashboard_sandboxes", "Launched %{app}", app: app)

  defp activity_title("launched", _details), do: dgettext("dashboard_sandboxes", "Launched an app")

  defp activity_title("opened_url", %{"url" => url}) when is_binary(url),
    do: dgettext("dashboard_sandboxes", "Opened %{url}", url: url)

  defp activity_title("opened_url", _details), do: dgettext("dashboard_sandboxes", "Opened a URL")

  defp activity_title("tap", details) do
    case element(details) do
      nil -> point_title(dgettext("dashboard_sandboxes", "Tapped"), details)
      name -> dgettext("dashboard_sandboxes", "Tapped “%{element}”", element: name)
    end
  end

  defp activity_title("fill", details) do
    case element(details) do
      nil -> dgettext("dashboard_sandboxes", "Filled a text field")
      name -> dgettext("dashboard_sandboxes", "Filled “%{element}”", element: name)
    end
  end

  defp activity_title("swipe", details), do: point_title(dgettext("dashboard_sandboxes", "Swiped"), details)
  defp activity_title("type", _details), do: dgettext("dashboard_sandboxes", "Typed text")
  defp activity_title("paste", _details), do: dgettext("dashboard_sandboxes", "Pasted text")

  defp activity_title("key", %{"key" => key}), do: dgettext("dashboard_sandboxes", "Pressed key %{key}", key: key)

  defp activity_title("key", _details), do: dgettext("dashboard_sandboxes", "Pressed a key")

  defp activity_title("button", %{"button" => button}),
    do: dgettext("dashboard_sandboxes", "Pressed %{button}", button: button)

  defp activity_title("button", _details), do: dgettext("dashboard_sandboxes", "Pressed a button")
  defp activity_title("pinch", _details), do: dgettext("dashboard_sandboxes", "Pinched")
  defp activity_title("rotate", %{"direction" => "left"}), do: dgettext("dashboard_sandboxes", "Rotated left")
  defp activity_title("rotate", %{"direction" => "right"}), do: dgettext("dashboard_sandboxes", "Rotated right")
  defp activity_title("rotate", _details), do: dgettext("dashboard_sandboxes", "Rotated the device")
  defp activity_title("shake", _details), do: dgettext("dashboard_sandboxes", "Shook the device")
  defp activity_title("app_switcher", _details), do: dgettext("dashboard_sandboxes", "Opened the app switcher")
  defp activity_title("screenshot", _details), do: dgettext("dashboard_sandboxes", "Took a screenshot")
  defp activity_title("recording_started", _details), do: dgettext("dashboard_sandboxes", "Started recording")
  defp activity_title("recording_stopped", _details), do: dgettext("dashboard_sandboxes", "Stopped recording")
  defp activity_title("location", _details), do: dgettext("dashboard_sandboxes", "Simulated a location")

  defp activity_title("push", %{"app_id" => app}),
    do: dgettext("dashboard_sandboxes", "Sent a notification to %{app}", app: app)

  defp activity_title("push", _details), do: dgettext("dashboard_sandboxes", "Sent a notification")
  defp activity_title("settings", _details), do: dgettext("dashboard_sandboxes", "Changed settings")
  defp activity_title("status_bar", _details), do: dgettext("dashboard_sandboxes", "Changed the status bar")
  defp activity_title("clipboard", _details), do: dgettext("dashboard_sandboxes", "Set the clipboard")

  defp activity_title("privacy", %{"action" => action, "service" => service}),
    do: dgettext("dashboard_sandboxes", "Privacy: %{action} %{service}", action: action, service: service)

  defp activity_title("privacy", _details), do: dgettext("dashboard_sandboxes", "Changed a privacy permission")
  defp activity_title("network", %{"paused" => true}), do: dgettext("dashboard_sandboxes", "Paused network capture")
  defp activity_title("network", %{"paused" => false}), do: dgettext("dashboard_sandboxes", "Resumed network capture")

  defp activity_title("network", %{"headers_and_bodies" => true}),
    do: dgettext("dashboard_sandboxes", "Turned on headers and bodies")

  defp activity_title("network", %{"headers_and_bodies" => false}),
    do: dgettext("dashboard_sandboxes", "Turned off headers and bodies")

  defp activity_title("network", _details), do: dgettext("dashboard_sandboxes", "Changed network capture")
  defp activity_title("network_cleared", _details), do: dgettext("dashboard_sandboxes", "Cleared the network requests")
  defp activity_title(action, _details), do: action

  defp element(details), do: details["label"] || details["id"]

  defp point_title(verb, %{"x" => x, "y" => y}), do: "#{verb} (#{x}, #{y})"
  defp point_title(verb, _details), do: verb

  @activity_icons %{
    "created" => "plus",
    "paused" => "player_pause",
    "network" => "world",
    "network_cleared" => "trash",
    "viewed" => "eye",
    "installed" => "download",
    "launched" => "player_play",
    "opened_url" => "link_icon",
    "swipe" => "arrow_narrow_right",
    "pinch" => "maximize",
    "fill" => "pencil",
    "type" => "pencil",
    "paste" => "pencil",
    "key" => "pencil",
    "button" => "smart_home",
    "rotate" => "reload",
    "shake" => "arrows_exchange",
    "app_switcher" => "stack_2",
    "screenshot" => "photo",
    "recording_started" => "screen_share",
    "recording_stopped" => "player_pause",
    "location" => "world",
    "push" => "bell",
    "settings" => "settings",
    "status_bar" => "device_mobile",
    "clipboard" => "copy",
    "privacy" => "lock"
  }

  @doc "The icon beside an activity."
  def activity_icon(%{action: action}), do: Map.get(@activity_icons, action, "timeline_event")

  @doc "Where an activity came from."
  def activity_source(:cli), do: "CLI"
  def activity_source(:mcp), do: "MCP"
  def activity_source(:api), do: "API"
  def activity_source(:dashboard), do: dgettext("dashboard_sandboxes", "Dashboard")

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

  # The API's text for a busy host speaks to agents (retry advice, CLI flags).
  defp action_error_message(:no_capacity),
    do:
      dgettext(
        "dashboard_sandboxes",
        "The simulator's Mac is busy right now. Macs are shared with CI jobs and usually free up within minutes; try again shortly."
      )

  defp action_error_message(reason), do: Query.error(reason).message

  defp error_message({:invalid_state, _}),
    do: dgettext("dashboard_sandboxes", "The simulator is still booting. Reload the page in a moment.")

  defp error_message(reason) when reason in @no_access,
    do: dgettext("dashboard_sandboxes", "You don't have access to this simulator's Mac.")

  defp error_message(:view_unavailable),
    do: dgettext("dashboard_sandboxes", "This simulator's host predates live view. Create a new simulator to watch it.")

  defp error_message(:ports_unavailable),
    do: dgettext("dashboard_sandboxes", "Live view is not available on this server.")

  defp error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The live view could not start. Reload the page to retry.")

  # One more than the page shows tells whether another page follows.
  defp load_previews(%{assigns: %{can_manage: true}} = socket) do
    %{simulator: simulator, install_project: project_id, install_search: search, install_limit: limit} =
      socket.assigns

    previews =
      Simulators.installable_previews(simulator, project_id: project_id, search: search, limit: limit + 1)

    assign(socket, previews: Enum.take(previews, limit), install_more?: length(previews) > limit)
  end

  defp load_previews(socket), do: socket
end
