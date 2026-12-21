defmodule TuistWeb.SSOLoginLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.AppAuthComponents

  alias Phoenix.Flash
  alias Tuist.Accounts
  alias Tuist.Marketing.Attribution
  alias TuistWeb.Authentication

  def mount(params, session, socket) do
    email = Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")

    socket =
      socket
      |> assign(:form, form)
      |> assign(:return_to, Authentication.session_return_to(Map.get(params, "return_to", session["user_return_to"])))
      |> assign(:campaign_params, Attribution.campaign_query(params))

    {
      :ok,
      socket,
      temporary_assigns: [form: form]
    }
  end

  def handle_event("submit", %{"user" => %{"email" => email}}, socket) do
    email = String.trim(email)

    case Accounts.sso_organization_for_user_email(email) do
      {:ok, organization} ->
        encoded_email = URI.encode_www_form(email)

        provider_path =
          case organization.sso_provider do
            :okta -> "okta"
            :oauth2 -> "oauth2"
          end

        redirect_url = "/users/auth/#{provider_path}?organization_id=#{organization.id}&login_hint=#{encoded_email}"

        {:noreply,
         redirect(socket,
           to:
             redirect_url
             |> Authentication.login_path(socket.assigns.return_to)
             |> Attribution.with_campaign(socket.assigns.campaign_params)
         )}

      {:error, :login_domain_ambiguous} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext(
             "dashboard_auth",
             "Multiple organizations use this login domain. Use your organization's SSO sign-in link or ask an administrator to verify the domain with DNS."
           )
         )}

      {:error, :not_found} ->
        socket =
          put_flash(
            socket,
            :error,
            dgettext(
              "dashboard_auth",
              "No SSO organization is configured for this email. Check the address and ask your organization admin to verify the SSO domain setup."
            )
          )

        {:noreply, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <div id="sso-login">
      <div data-part="frame">
        <div data-part="content">
          <.tuist_mark data-part="logo" aria-label={dgettext("dashboard_auth", "Tuist Logo")} />
          <div data-part="dots">
            <.dots_light />
            <.dots_dark />
          </div>
          <div data-part="header">
            <h1 data-part="title">{dgettext("dashboard_auth", "Log in to Tuist")}</h1>
            <span data-part="subtitle">
              {dgettext("dashboard_auth", "Log in to your enterprise account via SSO")}
            </span>
          </div>
          <.form data-part="form" for={@form} id="sso_login_form" phx-submit="submit">
            <.alert
              :if={Flash.get(@flash, :error)}
              id="alert"
              type="secondary"
              status="error"
              size="small"
              title={Flash.get(@flash, :error)}
            />
            <.text_input
              field={@form[:email]}
              id="email"
              label={dgettext("dashboard_auth", "Email address")}
              type="email"
              placeholder="hello@tuist.dev"
              show_prefix={false}
              error={Flash.get(@flash, :error)}
              show_error_message={false}
              required
            />
            <.button variant="primary" size="large" label={dgettext("dashboard_auth", "Log in")} />
          </.form>
        </div>
        <div data-part="bottom-link">
          <span>{dgettext("dashboard_auth", "Interested in SSO?")}</span>
          <.link_button
            href="mailto:contact@tuist.dev"
            variant="primary"
            size="large"
            label={dgettext("dashboard_auth", "Contact us")}
          />
        </div>
      </div>
      <div data-part="background">
        <div data-part="top-right-gradient"></div>
        <div data-part="bottom-left-gradient"></div>
        <div data-part="shell"><.shell /></div>
      </div>
      <.terms_and_privacy />
    </div>
    """
  end
end
