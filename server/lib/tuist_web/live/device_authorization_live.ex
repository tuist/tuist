defmodule TuistWeb.DeviceAuthorizationLive do
  @moduledoc """
  Where a person enters the code their terminal shows to sign it in, in the
  standard device flow (RFC 8628). The page only collects the code; the
  CSRF-protected POST to `TuistWeb.AuthController.confirm_user_code/2`
  approves it, behind the same single sign-on checks as the other device
  sign-in routes.

  Opened from `verification_uri_complete` (`?code=`), the page shows that
  code instead of the boxes and asks the person to check it against their
  terminal before signing in (RFC 8628, section 5.4): anyone can send a link
  with a code in it, so the code is never approved without that confirmation,
  and only a code still waiting for approval is shown this way.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.DeviceCodeHTML, only: [device_code_frame: 1]

  alias Tuist.Accounts

  def mount(params, _session, socket) do
    user = socket.assigns.current_user

    # Only a code still waiting for approval is shown to confirm; a stale or
    # made-up one gets the empty boxes, with nothing to approve in one click.
    prefilled_code =
      with code when is_binary(code) <- params["code"],
           true <- Accounts.pending_user_code?(code, user) do
        code |> Accounts.normalize_user_code() |> Accounts.format_user_code()
      else
        _ -> nil
      end

    {:ok,
     assign(socket,
       prefilled_code: prefilled_code,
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
      <.form for={%{}} as={:device} action={~p"/auth/device"} method="post" data-part="form">
        <div :if={@prefilled_code} id="prefilled-user-code" data-part="prefilled-code">
          {@prefilled_code}
        </div>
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
end
