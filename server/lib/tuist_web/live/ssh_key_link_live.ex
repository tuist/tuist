defmodule TuistWeb.SSHKeyLinkLive do
  @moduledoc """
  Where a member approves the SSH key `ssh tuist.run` did not know, from the
  link its terminal showed (`Tuist.Accounts.SSHKeyRequest`). Approving needs a
  fresh sign-in that meets the member's organizations' SSO and two-factor
  rules, as on the settings page, and shows a confirmation code: the key is
  added only once the member types it into the waiting terminal, so a link
  someone else forwarded adds nothing on its own.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.DeviceCodeHTML, only: [device_code_frame: 1]

  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserSSHKey

  def mount(%{"code" => code}, _session, socket) do
    %{current_user: user, current_user_session: session} = socket.assigns
    request = SSHKeyRequest.get(code)

    {:ok,
     assign(socket,
       code: code,
       display_code: code |> String.upcase() |> SSHKeyRequest.format(),
       request: request,
       confirmation: nil,
       error: nil,
       fresh_session?: UserMFA.fresh_session?(session, user),
       form: to_form(%{"name" => ""}, as: :ssh_key),
       ssh_host: Tuist.Environment.sandbox_ssh_host() || "tuist.run",
       head_title: dgettext("dashboard_auth", "Add SSH key")
     )}
  end

  def handle_event("add", %{"ssh_key" => %{"name" => name}}, socket) do
    %{current_user: user, current_user_session: session, code: code} = socket.assigns

    case SSHKeyRequest.approve(code, user, session, name) do
      {:ok, confirmation} ->
        {:noreply, assign(socket, confirmation: SSHKeyRequest.format_confirmation(confirmation), error: nil)}

      {:error, :reauthentication_required} ->
        {:noreply, assign(socket, fresh_session?: false)}

      {:error, :sign_in_requirement} ->
        {:noreply,
         assign(socket,
           error:
             dgettext(
               "dashboard_auth",
               "Sign in with your organization's single sign-on and two-factor requirements before adding an SSH key."
             )
         )}

      {:error, :invalid_name} ->
        {:noreply,
         assign(socket,
           error:
             dgettext("dashboard_auth", "Names can be up to %{count} characters.", count: UserSSHKey.max_name_length())
         )}

      {:error, :not_found} ->
        {:noreply, assign(socket, request: nil)}
    end
  end

  def render(assigns) do
    ~H"""
    <.device_code_frame
      :if={@confirmation}
      title={dgettext("dashboard_auth", "Type this code in your terminal")}
      subtitle={
        dgettext(
          "dashboard_auth",
          "The key is added once you type it where you ran ssh %{host}. Never share this code: anyone who has it can add their key to your profile.",
          host: @ssh_host
        )
      }
    >
      <dl id="ssh-key-confirmation" data-part="consent-details">
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Code")}</dt>
          <dd data-part="code">{@confirmation}</dd>
        </div>
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Key")}</dt>
          <dd data-part="fingerprint">{@request.fingerprint}</dd>
        </div>
      </dl>
    </.device_code_frame>

    <.device_code_frame
      :if={!@confirmation and !@request}
      title={dgettext("dashboard_auth", "This link has expired")}
      subtitle={
        dgettext("dashboard_auth", "Run ssh %{host} again to get a new one.", host: @ssh_host)
      }
    >
    </.device_code_frame>

    <.device_code_frame
      :if={!@confirmation and @request}
      title={dgettext("dashboard_auth", "Add this SSH key to your profile?")}
      subtitle={
        dgettext(
          "dashboard_auth",
          "Continue only if you just ran ssh %{host} and it showed this code: %{code}",
          host: @ssh_host,
          code: @display_code
        )
      }
    >
      <.alert
        type="secondary"
        status="information"
        size="small"
        title={
          dgettext("dashboard_auth", "Signed in to Tuist as %{email}", email: @current_user.email)
        }
      />
      <dl id="ssh-key-request" data-part="consent-details">
        <div data-part="row">
          <dt>{dgettext("dashboard_auth", "Key")}</dt>
          <dd data-part="fingerprint">{@request.fingerprint}</dd>
        </div>
        <div :if={@request.remote_ip} data-part="row">
          <dt>{dgettext("dashboard_auth", "Connected from")}</dt>
          <dd>{@request.remote_ip}</dd>
        </div>
      </dl>
      <.alert
        :if={@error}
        id="ssh-key-error"
        type="secondary"
        status="error"
        size="small"
        title={@error}
      />
      <TuistWeb.SSOLinkHTML.reauthentication_notice
        :if={!@fresh_session?}
        return_to={~p"/auth/ssh/#{@code}"}
        show_explanation={false}
        label={dgettext("dashboard_auth", "Sign in again to add it")}
      />
      <.form
        :if={@fresh_session?}
        id="ssh-key-link-form"
        for={@form}
        phx-submit="add"
        data-part="form"
      >
        <.text_input
          field={@form[:name]}
          label={dgettext("dashboard_auth", "Name")}
          placeholder={dgettext("dashboard_auth", "Such as MacBook")}
          autocomplete="off"
          data-1p-ignore
          show_prefix={false}
        />
        <div data-part="actions">
          <.button
            id="add-ssh-key"
            variant="primary"
            size="large"
            type="submit"
            label={dgettext("dashboard_auth", "Approve key")}
          />
          <.button
            variant="secondary"
            size="large"
            label={dgettext("dashboard_auth", "Cancel")}
            href={TuistWeb.Authentication.signed_in_path(@current_user)}
          />
        </div>
      </.form>
    </.device_code_frame>
    """
  end
end
