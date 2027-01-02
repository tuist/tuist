defmodule TuistWeb.SSHConnectionLive do
  @moduledoc "Browser confirmation for one SSH connection to a protected organization."
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.DeviceCodeHTML, only: [device_code_frame: 1]

  alias Tuist.Accounts.SSHConnection

  def mount(%{"account_handle" => handle, "id" => id}, session, socket) do
    request = SSHConnection.pending(id, handle, socket.assigns.current_user)
    socket = assign(socket, :remote_ip, session["remote_ip"])

    {:ok,
     assign(socket, request: request, confirmation: nil, head_title: dgettext("dashboard_auth", "Confirm SSH connection"))}
  end

  def handle_event("approve", _, %{assigns: %{request: %{id: id, account: account}}} = socket) do
    case SSHConnection.approve(id, account.name, socket.assigns.current_user_session, socket.assigns.remote_ip) do
      {:ok, code} -> {:noreply, assign(socket, confirmation: code)}
      :error -> {:noreply, assign(socket, request: nil, confirmation: nil)}
    end
  end

  def render(assigns) do
    ~H"""
    <.device_code_frame
      :if={!@request}
      title={dgettext("dashboard_auth", "This connection is unavailable")}
      subtitle={
        dgettext("dashboard_auth", "Check that you signed in as the key owner, then run SSH again.")
      }
    >
    </.device_code_frame>
    <.device_code_frame
      :if={@request && !@confirmation}
      title={
        dgettext("dashboard_auth", "Connect to %{account} over SSH?", account: @request.account.name)
      }
      subtitle={
        dgettext(
          "dashboard_auth",
          "Only continue if you started this connection. It can access this organization’s sandboxes for up to eight hours."
        )
      }
    >
      <dl data-part="consent-details">
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Signed in as")}</dt><dd>{@current_user.email}</dd>
        </div>
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Key")}</dt><dd data-part="fingerprint">
            {@request.fingerprint}
          </dd>
        </div>
      </dl>
      <div data-part="form">
        <div data-part="actions">
          <.button
            id="confirm-ssh"
            variant="primary"
            size="large"
            phx-click="approve"
            label={dgettext("dashboard_auth", "Get confirmation code")}
          />
          <.button
            variant="secondary"
            size="large"
            label={dgettext("dashboard_auth", "Cancel")}
            href={TuistWeb.Authentication.signed_in_path(@current_user)}
          />
        </div>
      </div>
    </.device_code_frame>
    <.device_code_frame
      :if={@confirmation}
      title={dgettext("dashboard_auth", "Enter this code in your terminal")}
      subtitle={
        dgettext(
          "dashboard_auth",
          "Use only the terminal where you started SSH for %{account}. Never share this code.",
          account: @request.account.name
        )
      }
    >
      <dl data-part="consent-details">
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Code")}</dt><dd id="ssh-code" data-part="code">
            {@confirmation}
          </dd>
        </div>
      </dl>
    </.device_code_frame>
    """
  end

  def session(conn), do: Map.merge(TuistWeb.RemoteIp.live_session(conn), TuistWeb.RemoteIp.ip_live_session(conn))
end
