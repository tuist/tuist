defmodule TuistWeb.SandboxLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.SandboxesLive,
    only: [
      display_name: 1,
      flash_alerts: 1,
      gigabytes: 1,
      last_active_at: 1,
      relative_time: 1,
      status: 1,
      time: 1
    ]

  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DesktopView
  alias Tuist.Sandboxes.Sandbox
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive

  @refresh_interval 5_000

  @impl true
  def mount(%{"sandbox_id" => id}, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)

    sandbox =
      case Sandboxes.get_sandbox(account, id) do
        {:ok, sandbox} -> sandbox
        {:error, :not_found} -> raise NotFoundError
      end

    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)

    {:ok,
     socket
     |> assign(
       head_title: "#{display_name(sandbox)} · #{dgettext("dashboard_sandboxes", "Sandboxes")} · #{account.name} · Tuist",
       can_manage: Authorization.authorize(:sandboxes_update, user, account) == :ok,
       pending: nil,
       desktop_view: DesktopView.available?(sandbox),
       view_state: :idle,
       selected_tab: "overview"
     )
     |> assign_sandbox(sandbox)}
  end

  # The Screen tab starts the stream as it opens, as a runner job's VNC tab
  # does, so a `?tab=screen` link (the view's `dashboard_url`) shows the
  # screen at once. Leaving the tab drops the stream; simstream stops five
  # minutes later unless someone comes back.
  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] == "screen" and socket.assigns.screen_tab, do: "screen", else: "overview"

    socket =
      cond do
        tab == "screen" and connected?(socket) and socket.assigns.view_state == :idle ->
          open_view(socket)

        tab == "overview" and socket.assigns.view_state != :idle ->
          socket |> cancel_async(:view) |> assign(view_state: :idle)

        true ->
          socket
      end

    {:noreply, assign(socket, selected_tab: tab)}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, refresh_sandbox(socket)}
  end

  @impl true
  def handle_event(action, _params, %{assigns: %{pending: nil}} = socket) when action in ["pause", "resume", "archive"] do
    run(socket, String.to_existing_atom(action))
  end

  def handle_event("request_delete", _params, %{assigns: %{can_manage: true}} = socket) do
    {:noreply, push_event(socket, "open-modal", %{id: "sandbox-confirm-delete"})}
  end

  def handle_event("cancel_delete", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "sandbox-confirm-delete"})}
  end

  def handle_event("delete", _params, %{assigns: %{pending: nil}} = socket) do
    run(push_event(socket, "close-modal", %{id: "sandbox-confirm-delete"}), :delete)
  end

  # The hook asks again when its socket drops, for a fresh grant.
  def handle_event(event, _params, %{assigns: %{desktop_view: true, view_state: state}} = socket)
      when (event == "start_view" and state in [:idle, :failed]) or (event == "reopen" and state == :streaming) do
    {:noreply, open_view(socket)}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:view, {:ok, {:ok, view}}, socket) do
    {:noreply,
     socket
     |> assign(view_state: :streaming)
     |> push_event("desktop-view", %{url: view.websocket_url, token: view.stream_token})}
  end

  def handle_async(:view, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        {:exit, _reason} -> :unknown
      end

    {:noreply,
     socket
     |> assign(view_state: :failed)
     |> push_event("desktop-failed", %{message: view_error_message(reason)})}
  end

  def handle_async(:action, {:ok, {:delete, {:ok, _}}}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, dgettext("dashboard_sandboxes", "Sandbox deleted."))
     |> push_navigate(to: ~p"/#{socket.assigns.selected_account.name}/sandboxes/instances")}
  end

  def handle_async(:action, {:ok, {:pause, {:ok, :skipped}}}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "The sandbox is busy with an agent task and was not paused."))
     |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {:archive, :ok}}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(
       :info,
       dgettext("dashboard_sandboxes", "Archiving started. The sandbox shows as archived once its disks are uploaded.")
     )
     |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {_action, {:ok, _}}}, socket) do
    {:noreply, socket |> assign(:pending, nil) |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {_action, {:error, reason}}}, socket) do
    {:noreply, socket |> assign(:pending, nil) |> put_flash(:error, error_message(reason)) |> refresh_sandbox()}
  end

  def handle_async(:action, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "Something went wrong. Please retry."))
     |> refresh_sandbox()}
  end

  # Node commands block for up to two minutes, so they run outside the
  # LiveView process. Authorization and the flag are rechecked on every
  # action, since an open page can outlive both.
  defp run(%{assigns: %{selected_account: account, current_user: user, sandbox: sandbox}} = socket, action) do
    if FeatureFlags.sandboxes_enabled?(account) and Authorization.authorize(:sandboxes_update, user, account) == :ok do
      {:noreply,
       socket
       |> assign(:pending, action)
       |> start_async(:action, fn -> {action, perform(action, sandbox)} end)}
    else
      {:noreply, socket}
    end
  end

  # Starting simstream in the sandbox takes a few seconds, and resumes a
  # paused sandbox, so it runs outside the LiveView process and only when the
  # viewer asks. Access is checked again in `DesktopView.page_view/2`.
  defp open_view(%{assigns: %{sandbox: sandbox, current_user_session: session}} = socket) do
    socket
    |> assign(view_state: :starting)
    |> start_async(:view, fn -> DesktopView.page_view(sandbox, session) end)
  end

  defp view_error_message(reason) when reason in [:forbidden, :creator_only, :integration_sandbox, :guest_grant_exceeded],
    do: dgettext("dashboard_sandboxes", "You don't have access to this sandbox's screen.")

  defp view_error_message(:desktop_view_unavailable),
    do:
      dgettext(
        "dashboard_sandboxes",
        "This sandbox's image predates live view. Sandboxes created after the next image update show it."
      )

  defp view_error_message(:ports_unavailable),
    do: dgettext("dashboard_sandboxes", "Live view is not available on this server.")

  defp view_error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The live view could not start. Retry in a moment.")

  # An idle pause leaves a sandbox an agent is working in alone.
  defp perform(:pause, sandbox), do: Sandboxes.pause_idle(sandbox.id)
  defp perform(:resume, sandbox), do: Sandboxes.resume(sandbox)
  defp perform(:delete, sandbox), do: Sandboxes.delete(sandbox)
  defp perform(:archive, sandbox), do: Sandboxes.archive(sandbox)

  defp error_message({:invalid_state, _state}),
    do: dgettext("dashboard_sandboxes", "The sandbox changed state in the meantime. Please retry.")

  defp error_message(:sandbox_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's Linux vCPU or memory limit.")

  defp error_message(:sandbox_macos_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's macOS vCPU limit.")

  defp error_message(:sandbox_member_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Its creator is already running as many sandboxes as each member may.")

  defp error_message(reason) when reason in [:not_connected, :node_disconnected, :no_node, :timeout],
    do: dgettext("dashboard_sandboxes", "The machine running this sandbox is unreachable. Please retry.")

  defp error_message(_reason), do: dgettext("dashboard_sandboxes", "Something went wrong. Please retry.")

  defp refresh_sandbox(%{assigns: %{selected_account: account, sandbox: sandbox}} = socket) do
    case Sandboxes.get_sandbox(account, sandbox.id) do
      {:ok, sandbox} ->
        assign_sandbox(socket, sandbox)

      {:error, :not_found} ->
        socket
        |> put_flash(:info, dgettext("dashboard_sandboxes", "This sandbox was deleted."))
        |> push_navigate(to: ~p"/#{account.name}/sandboxes/instances")
    end
  end

  # A sandbox archived or failed while its screen shows falls back to the
  # Overview, which is all it has then.
  defp assign_sandbox(socket, sandbox) do
    [sandbox] = Sandboxes.preload_creators([sandbox])
    screen_tab = socket.assigns.desktop_view and sandbox.state in [:running, :paused, :resuming]
    socket = assign(socket, sandbox: sandbox, screen_tab: screen_tab)

    if screen_tab or socket.assigns.selected_tab == "overview",
      do: socket,
      else: socket |> cancel_async(:view) |> assign(selected_tab: "overview", view_state: :idle)
  end

  def can_pause?(%Sandbox{state: :running, residency_work_id: nil}), do: true
  def can_pause?(%Sandbox{}), do: false

  # Amp resumes and restores its Orbs itself when the next turn starts.
  def can_resume?(%Sandbox{state: state, amp_orb_id: nil}) when state in [:paused, :archived], do: true
  def can_resume?(%Sandbox{}), do: false

  def archiving?(%Sandbox{archive_upload_id: upload_id}), do: not is_nil(upload_id)

  def can_delete?(%Sandbox{state: state}), do: state in [:running, :paused, :archived, :error]
end
