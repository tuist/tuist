defmodule TuistWeb.SimulatorsLive do
  @moduledoc """
  The account's cloud simulators and emulators, each linking to its live view
  (`TuistWeb.SimulatorLive`). An account holds a handful at a time, and
  `Tuist.Sandboxes.Simulators.reap/0` pauses idle ones, so the page lists
  them all without search or pages. Members who may create sandboxes create
  one here as the API does, and land on its page while it boots.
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

  @refresh_interval 5_000

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)
    if !FeatureFlags.cloud_simulators_enabled?(account), do: raise(NotFoundError)

    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)

    # The app layout renders no flashes, so one left over from another page,
    # such as the sign-up's "Account created successfully!", would otherwise
    # surface here, as `TuistWeb.ImagesLive` notes. This page only shows its
    # own errors.
    {:ok,
     socket
     |> clear_flash()
     |> assign(
       head_title: "#{dgettext("dashboard_sandboxes", "Simulators")} · #{account.name} · Tuist",
       can_create: can_create?(user, account),
       create_platform: "ios",
       create_device: Simulators.default_device(:ios),
       create_runtime: hd(runtime_choices()),
       creating: false
     )
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_event("select_platform", %{"value" => [platform]}, socket) when platform in ["ios", "android"] do
    {:noreply, assign(socket, create_platform: platform, create_device: default_device(platform))}
  end

  def handle_event("select_runtime", %{"value" => [runtime]}, socket) do
    if runtime in runtime_choices(),
      do: {:noreply, assign(socket, create_runtime: runtime)},
      else: {:noreply, socket}
  end

  def handle_event("select_device", %{"value" => [device]}, socket) do
    if device in device_choices(socket.assigns.create_platform),
      do: {:noreply, assign(socket, create_device: device)},
      else: {:noreply, socket}
  end

  # Authorization and the flag are rechecked, since an open page can
  # outlive both. The create answers once the row exists (`wait_seconds`
  # 0), and the simulator's page follows it while it boots.
  def handle_event(
        "create",
        _params,
        %{assigns: %{selected_account: account, current_user: user, creating: false}} = socket
      ) do
    if FeatureFlags.cloud_simulators_enabled?(account) and can_create?(user, account) do
      body = %{
        "platform" => socket.assigns.create_platform,
        "device" => socket.assigns.create_device,
        "runtime" => create_runtime(socket.assigns),
        "wait_seconds" => 0
      }

      {:noreply,
       socket
       |> assign(creating: true)
       |> start_async(:create, fn ->
         :create_simulator
         |> Query.run(account, body, user)
         |> Query.audit(:create_simulator, account, user, nil)
         |> Query.record_activity(:create_simulator, account, body, user, :dashboard)
       end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("dismiss_create", _params, socket),
    do: {:noreply, push_event(socket, "close-modal", %{id: "create-simulator-modal"})}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:create, {:ok, {:ok, simulator}}, %{assigns: %{selected_account: account}} = socket) do
    {:noreply,
     socket
     |> push_event("close-modal", %{id: "create-simulator-modal"})
     |> push_navigate(to: ~p"/#{account.name}/simulators/#{simulator.id}")}
  end

  def handle_async(:create, {:ok, {:error, reason}}, socket), do: {:noreply, create_failed(socket, reason)}
  def handle_async(:create, {:exit, _reason}, socket), do: {:noreply, create_failed(socket, :unknown)}

  defp create_failed(socket, reason) do
    socket
    |> assign(creating: false)
    |> push_event("close-modal", %{id: "create-simulator-modal"})
    |> put_flash(:error, create_error_message(reason))
    |> load()
  end

  defp can_create?(user, account), do: Authorization.authorize(:sandboxes_write, user, account) == :ok

  defp load(%{assigns: %{selected_account: account}} = socket) do
    simulators = Enum.map(Simulators.list(account), &{&1, Simulators.creator(&1)})
    assign(socket, simulators: simulators)
  end

  def default_device(platform), do: Simulators.default_device(platform_atom(platform))
  def device_choices(platform), do: Simulators.device_choices(platform_atom(platform))

  def runtime_choices, do: Simulators.runtime_choices()

  # An emulator has no runtime to pick, and Latest leaves it to the Mac.
  # The newest runtime is sent as none, so the Mac runs its own newest and any
  # warm simulator fits.
  defp create_runtime(%{create_platform: "ios", create_runtime: runtime}) do
    if runtime == hd(runtime_choices()), do: nil, else: runtime
  end

  defp create_runtime(_assigns), do: nil

  defp platform_atom("android"), do: :android
  defp platform_atom(_platform), do: :ios

  def platform(%{platform: :android}), do: dgettext("dashboard_sandboxes", "Android emulator")
  def platform(%{}), do: dgettext("dashboard_sandboxes", "iOS simulator")

  def status(%{state: :ready}), do: %{label: dgettext("dashboard_sandboxes", "Ready"), color: "success"}

  def status(%{state: :creating}), do: %{label: dgettext("dashboard_sandboxes", "Booting"), color: "information"}

  def status(%{state: :failed}), do: %{label: dgettext("dashboard_sandboxes", "Failed"), color: "destructive"}

  # Paused while unused: its device is saved and opening it restores it.
  def status(%{state: state}) when state in [:pausing, :paused],
    do: %{label: dgettext("dashboard_sandboxes", "Paused"), color: "neutral"}

  def status(%{state: :resuming}), do: %{label: dgettext("dashboard_sandboxes", "Restoring"), color: "information"}

  @doc """
  The creator in the shape `SandboxesLive.creator_badge_cell/1` takes, so
  simulators show who created them as sandboxes do: a person with the user
  icon, an account token or an unknown creator without one.
  """
  def creator_actor(%{name: name, kind: :user}), do: %{name: name, source: :matched}
  def creator_actor(%{name: name}), do: %{name: name, source: nil}

  # The API's own message (`Query.error/1`), which says what to change.
  defp create_error_message(:unknown),
    do: dgettext("dashboard_sandboxes", "The simulator could not be created. Please retry.")

  defp create_error_message(reason), do: Query.error(reason).message
end
