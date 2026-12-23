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
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.EgressPolicy
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SandboxNetworkLive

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
       selected_tab: "overview",
       egress_access?: false,
       egress_editing?: false,
       egress_error: nil,
       egress_policies: if(sandbox.platform == :linux, do: EgressPolicies.list(account.id), else: []),
       egress_policy_choice: "custom"
     )
     |> assign_sandbox(sandbox)
     |> assign_egress_access()
     |> assign_egress_log()}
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
    {:noreply, socket |> refresh_sandbox() |> assign_egress_access() |> assign_egress_log()}
  end

  @impl true
  def handle_event(action, _params, %{assigns: %{pending: nil}} = socket) when action in ["pause", "resume", "archive"] do
    run(socket, String.to_existing_atom(action))
  end

  # The form starts on the policy the sandbox follows, if it still exists.
  def handle_event("edit_egress", _params, %{assigns: %{egress_access?: true, selected_account: account}} = socket) do
    policies = EgressPolicies.list(account.id)
    choice = Enum.find_value(policies, "custom", &(&1.id == socket.assigns.sandbox.egress_policy_id && &1.id))

    {:noreply,
     assign(socket, egress_editing?: true, egress_error: nil, egress_policies: policies, egress_policy_choice: choice)}
  end

  def handle_event("pick_egress_policy", %{"value" => [choice | _]}, socket),
    do: {:noreply, assign(socket, egress_policy_choice: choice)}

  def handle_event("cancel_egress", _params, socket),
    do: {:noreply, assign(socket, egress_editing?: false, egress_error: nil)}

  # A named policy's rules, as they are now; the sandbox follows it until
  # its own rules change.
  def handle_event(
        "save_egress",
        %{"egress" => %{"policy" => ref}},
        %{assigns: %{pending: nil, egress_access?: true, selected_account: account}} = socket
      )
      when ref not in [nil, "", "custom"] do
    case EgressPolicies.get(account.id, ref) do
      {:ok, policy} ->
        run(socket, {:egress, policy})

      {:error, :egress_policy_not_found} ->
        {:noreply,
         assign(socket, egress_error: dgettext("dashboard_sandboxes", "That policy was deleted. Pick another."))}
    end
  end

  def handle_event("save_egress", %{"egress" => params}, %{assigns: %{pending: nil, egress_access?: true}} = socket) do
    mode = if params["mode"] == "observe", do: "observe", else: "enforce"

    case Egress.from_entries(params["entries"] || "", mode) do
      {:ok, egress} -> run(socket, {:egress, egress})
      {:error, message} -> {:noreply, assign(socket, egress_error: message)}
    end
  end

  def handle_event("open_egress", _params, %{assigns: %{pending: nil, egress_access?: true}} = socket),
    do: run(socket, {:egress, nil})

  # Enforces the policy plus what observe mode let through (`EgressLog.traffic/2`).
  def handle_event("enforce_suggested", _params, %{assigns: %{pending: nil, egress_access?: true}} = socket) do
    case socket.assigns.egress_log do
      %{suggested_egress: %{} = suggested} -> run(socket, {:egress, suggested})
      _ -> {:noreply, socket}
    end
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
    {:noreply, push_navigate(socket, to: ~p"/#{socket.assigns.selected_account.name}/sandboxes/instances")}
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

  def handle_async(:action, {:ok, {{:egress, _egress}, {:ok, _}}}, socket) do
    {:noreply,
     socket
     |> assign(pending: nil, egress_editing?: false, egress_error: nil)
     |> put_flash(:info, dgettext("dashboard_sandboxes", "Network access updated."))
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
    if FeatureFlags.sandboxes_enabled?(account) and Authorization.authorize(:sandboxes_update, user, account) == :ok and
         (not match?({:egress, _}, action) or egress_access?(user, sandbox)) do
      {:noreply,
       socket
       |> assign(:pending, action)
       |> start_async(:action, fn -> {action, perform(action, sandbox, user)} end)}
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
  defp perform(:pause, sandbox, _user), do: Sandboxes.pause_idle(sandbox.id)
  defp perform(:resume, sandbox, _user), do: Sandboxes.resume(sandbox)
  defp perform(:delete, sandbox, _user), do: Sandboxes.delete(sandbox)
  defp perform(:archive, sandbox, _user), do: Sandboxes.archive(sandbox)

  defp perform({:egress, %EgressPolicy{} = policy}, sandbox, user),
    do: Sandboxes.update_egress(sandbox, policy.egress, user, policy.id)

  defp perform({:egress, egress}, sandbox, user), do: Sandboxes.update_egress(sandbox, egress, user)

  defp error_message({:invalid_state, _state}),
    do: dgettext("dashboard_sandboxes", "The sandbox changed state in the meantime. Please retry.")

  defp error_message(:sandbox_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's Linux vCPU or memory limit.")

  defp error_message(:sandbox_macos_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's macOS vCPU limit.")

  defp error_message(:sandbox_member_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Its creator is already running as many sandboxes as each member may.")

  defp error_message(:allowance_exhausted),
    do:
      dgettext(
        "dashboard_sandboxes",
        "The account has used this month's free runner minutes, which sandboxes share. Upgrade the plan to resume this sandbox, or wait until next month."
      )

  defp error_message(reason) when reason in [:not_connected, :node_disconnected, :no_node, :timeout],
    do: dgettext("dashboard_sandboxes", "The machine running this sandbox is unreachable. Please retry.")

  defp error_message(reason) when reason in [:egress_change_unsupported, :node_unavailable],
    do:
      dgettext(
        "dashboard_sandboxes",
        "The machine running this sandbox can't change its network access right now. Pause and archive it, then retry."
      )

  defp error_message({:egress_change_failed, _reason}),
    do:
      dgettext(
        "dashboard_sandboxes",
        "The machine running this sandbox couldn't apply the change. It keeps its previous access."
      )

  defp error_message({:egress_change_limit, seconds}), do: SandboxNetworkLive.change_limit_message(seconds)

  defp error_message({:invalid_input, message}), do: message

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

  # Changing what a sandbox reaches and reading what it reached take the
  # access running commands in it does, as in the API and MCP.
  defp egress_access?(user, sandbox), do: not sandbox.simulator_host and Ports.authorize(user, sandbox) == :ok

  # Logs each time the page starts showing the traffic, its first render
  # included, not every refresh. Losing access closes the form.
  defp assign_egress_access(%{assigns: %{current_user: user, sandbox: sandbox} = assigns} = socket) do
    access? = egress_access?(user, sandbox)

    if access? and not assigns.egress_access? and sandbox.platform == :linux,
      do: Sandboxes.log_guest_action(sandbox, "egress log", user)

    assign(socket, egress_access?: access?, egress_editing?: access? and assigns.egress_editing?)
  end

  # Only Linux sandboxes take a policy; one without any has no log to read.
  defp assign_egress_log(%{assigns: %{egress_access?: true, sandbox: %Sandbox{platform: :linux} = sandbox}} = socket),
    do: assign(socket, egress_log: EgressLog.traffic(sandbox))

  defp assign_egress_log(socket), do: assign(socket, egress_log: nil)

  @doc "The name of the policy the sandbox follows, or nil when its rules are its own or the policy is gone."
  def egress_policy_name(%Sandbox{egress_policy_id: nil}, _policies), do: nil

  def egress_policy_name(%Sandbox{egress_policy_id: id}, policies),
    do: Enum.find_value(policies, &(&1.id == id && &1.name))

  def observing?(sandbox), do: not is_nil(sandbox.egress) and Egress.observe?(sandbox.egress)

  def can_change_egress?(%Sandbox{platform: :linux, state: state}), do: state in [:running, :paused, :archived]
  def can_change_egress?(%Sandbox{}), do: false

  def egress_summary(nil), do: dgettext("dashboard_sandboxes", "Open to the internet")

  def egress_summary(%{"cidrs" => [], "domains" => []} = egress),
    do:
      if(Egress.observe?(egress),
        do: dgettext("dashboard_sandboxes", "Logging all traffic (no internet once enforced)"),
        else: dgettext("dashboard_sandboxes", "No internet")
      )

  def egress_summary(egress) do
    count = length(Map.get(egress, "cidrs", [])) + length(Map.get(egress, "domains", []))

    if Egress.observe?(egress),
      do:
        dngettext(
          "dashboard_sandboxes",
          "Observing %{count} allowed destination",
          "Observing %{count} allowed destinations",
          count
        ),
      else: dngettext("dashboard_sandboxes", "%{count} allowed destination", "%{count} allowed destinations", count)
  end

  def verdict_badge("allowed"), do: %{label: dgettext("dashboard_sandboxes", "Allowed"), color: "success"}
  def verdict_badge("denied"), do: %{label: dgettext("dashboard_sandboxes", "Blocked"), color: "destructive"}
  def verdict_badge("observed"), do: %{label: dgettext("dashboard_sandboxes", "Would block"), color: "warning"}

  def destination(%{kind: "dns", host: host}), do: host

  def destination(%{kind: "connection"} = record) do
    target = Enum.join(Enum.reject([record.addr, record.port], &is_nil/1), ":")
    if record.host, do: "#{record.host} (#{target})", else: target
  end

  def traffic_kind(%{kind: "dns"}), do: dgettext("dashboard_sandboxes", "Lookup")
  def traffic_kind(%{protocol: protocol}), do: String.upcase(protocol || "")

  def can_pause?(%Sandbox{state: :running, residency_work_id: nil}), do: true
  def can_pause?(%Sandbox{}), do: false

  # Amp resumes and restores its Orbs itself when the next turn starts.
  def can_resume?(%Sandbox{state: state, amp_orb_id: nil}) when state in [:paused, :archived], do: true
  def can_resume?(%Sandbox{}), do: false

  def archiving?(%Sandbox{archive_upload_id: upload_id}), do: not is_nil(upload_id)

  def can_delete?(%Sandbox{state: state}), do: state in [:running, :paused, :archived, :error]
end
