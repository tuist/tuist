defmodule TuistWeb.SimulatorsLive do
  @moduledoc """
  The account's cloud simulators and emulators, each linking to its live view
  (`TuistWeb.SimulatorLive`). An account holds a handful at a time, and
  `Tuist.Sandboxes.Simulators.reap/0` deletes idle ones, so the page lists
  them all without search or pages.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, relative_time: 1, time: 1]

  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes.Simulators
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive

  @refresh_interval 5_000

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)
    if !FeatureFlags.cloud_simulators_enabled?(account), do: raise(NotFoundError)

    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)

    {:ok,
     socket
     |> assign(head_title: "#{dgettext("dashboard_sandboxes", "Simulators")} · #{account.name} · Tuist")
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, load(socket)}
  end

  defp load(%{assigns: %{selected_account: account}} = socket) do
    simulators = Enum.map(Simulators.list(account), &{&1, Simulators.creator(&1)})
    assign(socket, simulators: simulators)
  end

  def platform(%{platform: :android}), do: dgettext("dashboard_sandboxes", "Android emulator")
  def platform(%{}), do: dgettext("dashboard_sandboxes", "iOS simulator")

  def status(%{state: :ready}), do: %{label: dgettext("dashboard_sandboxes", "Ready"), color: "success"}

  def status(%{state: :creating}), do: %{label: dgettext("dashboard_sandboxes", "Booting"), color: "information"}

  def status(%{state: :failed}), do: %{label: dgettext("dashboard_sandboxes", "Failed"), color: "destructive"}
end
