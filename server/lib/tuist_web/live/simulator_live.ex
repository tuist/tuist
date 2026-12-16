defmodule TuistWeb.SimulatorLive do
  @moduledoc """
  A cloud simulator's live view on the dashboard: the `SimulatorScreen` hook
  plays simstream's H.264 stream and sends touches and keys back. The page
  connects to the sandbox-ports gateway from the Tuist origin with a grant for
  the viewer's sign-in session (`Simulators.page_view/2`), so a teammate an
  agent sends the link to can use the simulator without any setup. Beside the
  device, the page shows the simulator's details and an app's recent log.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, relative_time: 1, time: 1]

  alias Tuist.Repo
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulators
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive

  @log_seconds 300

  @impl true
  def mount(%{"simulator_id" => id}, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)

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
        state: :starting,
        log_app_id: "",
        logs: nil,
        logs_loading: false,
        logs_error: nil
      )

    {:ok, if(connected?(socket), do: open(socket), else: socket)}
  end

  @impl true
  # The hook asks again when its socket drops, for a fresh grant.
  def handle_event("reopen", _params, %{assigns: %{state: state}} = socket) when state != :starting do
    {:noreply, open(socket)}
  end

  def handle_event("fetch_logs", %{"app_id" => app_id}, %{assigns: %{logs_loading: false}} = socket) do
    app_id = String.trim(app_id)
    socket = assign(socket, log_app_id: app_id)

    cond do
      app_id == "" ->
        {:noreply, assign(socket, logs_error: dgettext("dashboard_sandboxes", "Enter the app's bundle ID."))}

      allowed?(socket) ->
        simulator = socket.assigns.simulator

        {:noreply,
         socket
         |> assign(logs_loading: true, logs_error: nil)
         |> start_async(:logs, fn ->
           Simulators.logs(simulator, %{"app_id" => app_id, "since_seconds" => @log_seconds})
         end)}

      true ->
        {:noreply, assign(socket, logs_error: error_message(:forbidden))}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:view, {:ok, {:ok, view}}, socket) do
    {:noreply,
     socket
     |> assign(state: :streaming)
     |> push_event("simulator-view", %{url: view.websocket_url, token: view.stream_token})}
  end

  def handle_async(:view, {:ok, {:error, reason}}, socket), do: {:noreply, fail(socket, error_message(reason))}
  def handle_async(:view, {:exit, _reason}, socket), do: {:noreply, fail(socket, error_message(:unknown))}

  def handle_async(:logs, {:ok, {:ok, logs}}, socket) do
    {:noreply, assign(socket, logs: logs, logs_loading: false)}
  end

  def handle_async(:logs, {:ok, {:error, {:invalid_input, message}}}, socket) do
    {:noreply, assign(socket, logs_loading: false, logs_error: message)}
  end

  def handle_async(:logs, _result, socket) do
    {:noreply,
     assign(socket,
       logs_loading: false,
       logs_error: dgettext("dashboard_sandboxes", "The log could not be read. Please retry.")
     )}
  end

  defp fail(socket, message) do
    socket |> assign(state: :failed) |> push_event("simulator-failed", %{message: message})
  end

  # Starting simstream on the Mac takes a few seconds, so it runs outside
  # the LiveView process. Access is checked again in `page_view/2`.
  defp open(%{assigns: %{simulator: simulator, current_user_session: session}} = socket) do
    socket
    |> assign(state: :starting)
    |> start_async(:view, fn -> Simulators.page_view(simulator, session) end)
  end

  # Reading the log runs a command on the simulator's Mac, so it needs the
  # access the live view needs, checked again on every read.
  defp allowed?(%{assigns: %{simulator: simulator, current_user_session: session}}) do
    host = Repo.preload(Repo.get!(Sandbox, simulator.sandbox_id), :account)
    Ports.authorize(session.user, host) == :ok and Ports.session_policy(session, host.account) == :ok
  end

  def short_id(id), do: String.slice(id, 0, 8)

  defp error_message({:invalid_state, _}),
    do: dgettext("dashboard_sandboxes", "The simulator is still booting. Reload the page in a moment.")

  defp error_message(reason) when reason in [:forbidden, :creator_only, :integration_sandbox, :guest_grant_exceeded],
    do: dgettext("dashboard_sandboxes", "You don't have access to this simulator's Mac.")

  defp error_message(:devices_unsupported),
    do: dgettext("dashboard_sandboxes", "Live view is available for iOS simulators only.")

  defp error_message(:ports_unavailable),
    do: dgettext("dashboard_sandboxes", "Live view is not available on this server.")

  defp error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The live view could not start. Reload the page to retry.")
end
