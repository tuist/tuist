defmodule TuistWeb.DeviceAuthorizationLive do
  @moduledoc """
  Where a person enters the code their terminal shows to sign it in, in the
  standard device flow (RFC 8628). The page only collects the code; the
  CSRF-protected POST to `TuistWeb.AuthController.confirm_user_code/2`
  approves it, behind the same single sign-on checks as the other device
  sign-in routes.

  Opened from `verification_uri_complete` (`?code=`), the page shows that
  code instead of the boxes and asks the person to check it against their
  terminal before signing in (RFC 8628, section 5.4), with where and when the
  sign-in started. Anyone can send a link with a code in it, so the code is
  never approved without that confirmation, only a code still waiting for
  approval is shown this way, and only to a browser on the IP address that
  started it (`DeviceCode.requester_ip`): one person's terminal and browser
  usually share it, and a phisher's and their target's do not. Any other
  browser gets the boxes and a warning naming where the sign-in started, so
  approving takes typing the code from the terminal, never one click.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.DeviceCodeHTML, only: [device_code_frame: 1]

  alias Tuist.Accounts

  def mount(params, session, socket) do
    user = socket.assigns.current_user

    # Only a code still waiting for approval is shown to confirm; a stale or
    # made-up one gets the empty boxes, with nothing to approve in one click.
    pending = if is_binary(params["code"]), do: Accounts.pending_device_code_by_user_code(params["code"], user)

    # A code started from another address, or before addresses were recorded,
    # is never prefilled: the person types it from their terminal.
    remote_ip = session["remote_ip"]
    same_network? = match?(%{requester_ip: ip} when is_binary(ip) and ip == remote_ip, pending)
    prefilled_code = if same_network?, do: Accounts.format_user_code(pending.user_code)

    {:ok,
     assign(socket,
       prefilled_code: prefilled_code,
       pending: pending,
       other_network?: not is_nil(pending) and not same_network?,
       user_code: prefilled_code || "",
       email: user.email,
       head_title: dgettext("dashboard_auth", "Sign in to Tuist")
     )}
  end

  def handle_event("user-code-changed", %{"valueAsString" => user_code}, socket) do
    {:noreply, assign(socket, user_code: user_code)}
  end

  def render(assigns) do
    ~H"""
    <.device_code_frame
      title={dgettext("dashboard_auth", "Sign in to the Tuist CLI")}
      subtitle={
        if @prefilled_code,
          do: dgettext("dashboard_auth", "Check that this code matches the one in your terminal."),
          else: dgettext("dashboard_auth", "Enter the code shown in your terminal.")
      }
    >
      <.alert
        type="secondary"
        status="information"
        size="small"
        title={dgettext("dashboard_auth", "Signed in to Tuist as %{email}", email: @email)}
      />
      <.alert
        :if={error = Phoenix.Flash.get(@flash, :error)}
        id="device-code-error"
        type="secondary"
        status="error"
        size="small"
        title={error}
      />
      <.alert
        :if={@other_network?}
        id="device-code-other-network"
        type="secondary"
        status="warning"
        size="small"
        title={other_network_warning(@pending)}
      />
      <.form for={%{}} as={:device} action={~p"/auth/device"} method="post" data-part="form">
        <div :if={@prefilled_code} id="prefilled-user-code" data-part="prefilled-code">
          {@prefilled_code}
        </div>
        <p :if={@prefilled_code} id="device-code-requester" data-part="requester">
          {dgettext("dashboard_auth", "Started from %{ip}, %{age}",
            ip: @pending.requester_ip,
            age: requested_age(@pending)
          )}
        </p>
        <%!-- The Noora hook owns these inputs; re-rendering them would reset what was typed. --%>
        <div :if={!@prefilled_code} id="user-code-container" phx-update="ignore" data-part="user-code">
          <.digit_input
            id="user-code"
            characters={8}
            type="alphabetic"
            placeholder="•"
            on_change="user-code-changed"
          />
        </div>
        <input type="hidden" name="user_code" value={@user_code} />
        <div data-part="actions">
          <.button
            id="confirm-user-code"
            variant="primary"
            size="large"
            type="submit"
            label={
              if @prefilled_code,
                do: dgettext("dashboard_auth", "The codes match, sign in"),
                else: dgettext("dashboard_auth", "Sign in")
            }
          />
          <.button
            :if={@prefilled_code}
            id="enter-different-code"
            variant="secondary"
            size="large"
            label={dgettext("dashboard_auth", "Enter a different code")}
            href={~p"/auth/device"}
          />
        </div>
      </.form>
      <div data-part="security-note">
        <span data-part="icon"><.lock /></span>
        <span :if={@prefilled_code}>
          {dgettext(
            "dashboard_auth",
            "Signing in gives whoever started it access to your Tuist account. Only continue if you started it from a terminal you are using and the codes match. Never use a code or link someone sent you."
          )}
        </span>
        <span :if={!@prefilled_code}>
          {dgettext(
            "dashboard_auth",
            "Only enter a code from a terminal you are using. Never enter a code someone sent you."
          )}
        </span>
      </div>
    </.device_code_frame>
    """
  end

  defp other_network_warning(%{requester_ip: nil}) do
    dgettext(
      "dashboard_auth",
      "If you started this sign-in, type the code your terminal shows. If someone sent you this link, close this page."
    )
  end

  defp other_network_warning(pending) do
    dgettext(
      "dashboard_auth",
      "This sign-in was started from another network (%{ip}), %{age}. If you started it, type the code your terminal shows. If someone sent you this link, close this page.",
      ip: pending.requester_ip,
      age: requested_age(pending)
    )
  end

  defp requested_age(%{created_at: created_at}) do
    case NaiveDateTime.diff(NaiveDateTime.utc_now(), created_at, :minute) do
      minutes when minutes < 1 -> dgettext("dashboard_auth", "less than a minute ago")
      minutes -> dngettext("dashboard_auth", "%{count} minute ago", "%{count} minutes ago", minutes)
    end
  end
end
