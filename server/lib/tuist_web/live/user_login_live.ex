defmodule TuistWeb.UserLoginLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.AppAuthComponents

  alias Phoenix.Flash
  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Marketing.Attribution
  alias TuistWeb.Authentication
  alias TuistWeb.GoogleOneTap
  alias TuistWeb.Turnstile

  def mount(params, session, socket) do
    email = Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")

    socket =
      socket
      |> assign(:head_title, "#{dgettext("dashboard_auth", "Log in")} · Tuist")
      |> assign(:return_to, Authentication.session_return_to(Map.get(params, "return_to", session["user_return_to"])))
      |> assign(:form, form)
      |> assign(:campaign_params, Attribution.campaign_query(params))
      |> assign(:github_configured?, Environment.github_oauth_configured?() and Environment.github_auth_enabled?())
      |> assign(:google_configured?, Environment.google_oauth_configured?() and Environment.google_auth_enabled?())
      |> assign(:okta_configured?, Environment.okta_oauth_configured?() and Environment.okta_auth_enabled?())
      |> assign(:apple_configured?, Environment.apple_oauth_configured?() and Environment.apple_auth_enabled?())
      |> assign(:sso_configured?, Accounts.sso_configured?())
      |> assign(:tuist_hosted?, Environment.tuist_hosted?())
      |> assign(:email_auth_enabled?, Environment.email_auth_enabled?())
      |> assign(:test_user_login_enabled?, Environment.test_user_login_enabled?())
      |> assign(:turnstile_required?, Turnstile.required?())
      |> assign(:turnstile_site_key, Turnstile.site_key())

    {
      :ok,
      socket,
      temporary_assigns: [form: form]
    }
  end

  def render(assigns) do
    ~H"""
    <div id="login">
      <GoogleOneTap.prompt current_user={assigns[:current_user]} return_to={@return_to} live />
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
              {dgettext("dashboard_auth", "Welcome back! Please log in to continue")}
            </span>
          </div>
          <div :if={oauth_configured?(assigns) or @email_auth_enabled?} data-part="oauth-providers">
            <div
              :if={social_oauth_configured?(assigns)}
              data-part="oauth"
              data-compact={all_social_providers_configured?(assigns)}
            >
              <.button
                :if={@github_configured?}
                href={
                  ~p"/users/auth/github"
                  |> Authentication.login_path(@return_to)
                  |> Attribution.with_campaign(@campaign_params)
                }
                variant="secondary"
                size="medium"
                label="GitHub"
                icon_only={all_social_providers_configured?(assigns)}
              >
                <.brand_github />
                <:icon_left>
                  <.brand_github />
                </:icon_left>
              </.button>
              <.button
                :if={@google_configured?}
                href={
                  ~p"/users/auth/google"
                  |> Authentication.login_path(@return_to)
                  |> Attribution.with_campaign(@campaign_params)
                }
                variant="secondary"
                size="medium"
                label="Google"
                icon_only={all_social_providers_configured?(assigns)}
              >
                <.brand_google />
                <:icon_left>
                  <.brand_google />
                </:icon_left>
              </.button>
              <.button
                :if={@apple_configured?}
                href={
                  ~p"/users/auth/apple"
                  |> Authentication.login_path(@return_to)
                  |> Attribution.with_campaign(@campaign_params)
                }
                variant="secondary"
                size="medium"
                label="Apple"
                icon_only={all_social_providers_configured?(assigns)}
              >
                <.brand_apple />
                <:icon_left>
                  <.brand_apple />
                </:icon_left>
              </.button>
            </div>
            <div data-part="authentication-methods">
              <div :if={sso_login_available?(assigns)} data-part="sso">
                <.button
                  href={
                    ~p"/users/log_in/sso"
                    |> Authentication.login_path(@return_to)
                    |> Attribution.with_campaign(@campaign_params)
                  }
                  variant="secondary"
                  size="medium"
                  label={dgettext("dashboard_auth", "Log in with SSO")}
                >
                  <:icon_left>
                    <.lock />
                  </:icon_left>
                </.button>
              </div>
              <div
                :if={@email_auth_enabled?}
                id="passkey-login"
                data-part="passkey"
                phx-hook="PasskeyLogin"
                phx-update="ignore"
                hidden
                data-options-url={~p"/users/log_in/passkey/options"}
                data-action-url={Authentication.login_path(~p"/users/log_in/passkey", @return_to)}
              >
                <.button
                  type="button"
                  variant="secondary"
                  size="medium"
                  label={dgettext("dashboard_auth", "Log in with a passkey")}
                >
                  <:icon_left>
                    <.lock_password />
                  </:icon_left>
                </.button>
                <span
                  data-part="passkey-status"
                  role="status"
                  data-cancelled={dgettext("dashboard_auth", "Passkey sign-in was cancelled.")}
                  data-failed={
                    dgettext("dashboard_auth", "The passkey could not be used. Try again.")
                  }
                ></span>
              </div>
            </div>
          </div>
          <.content_divider :if={@email_auth_enabled?} text="OR" />
          <.alert
            :if={Flash.get(@flash, :info)}
            id="flash"
            type="secondary"
            status="information"
            size="small"
            title={Flash.get(@flash, :info)}
          />
          <.form
            :if={@email_auth_enabled?}
            data-part="form"
            for={@form}
            id="login_form"
            action={Authentication.login_path(~p"/users/log_in", @return_to)}
            phx-update="ignore"
          >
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
              tabindex={1}
              autocomplete="username webauthn"
            />
            <.text_input
              field={@form[:password]}
              label={dgettext("dashboard_auth", "Password")}
              id="password"
              type="password"
              input_type="password"
              autocomplete="current-password"
              show_prefix={false}
              error={Flash.get(@flash, :error)}
              show_error_message={false}
              required
              tabindex={2}
            />
            <div data-part="remember-me">
              <.checkbox
                id="remember_me"
                field={@form[:remember_me]}
                label={dgettext("dashboard_auth", "Keep me logged in")}
                tabindex={3}
              />
              <.link_button
                navigate={~p"/users/reset_password"}
                variant="primary"
                size="large"
                label={dgettext("dashboard_auth", "Forgot password?")}
              />
            </div>
            <div
              :if={@turnstile_required? and is_binary(@turnstile_site_key)}
              id="email-login-turnstile"
              phx-hook="Turnstile"
              phx-update="ignore"
              data-action="email_login"
              data-sitekey={@turnstile_site_key}
            >
              <input data-turnstile-response name="cf-turnstile-response" type="hidden" />
            </div>
            <.button
              variant="primary"
              size="large"
              label={dgettext("dashboard_auth", "Log in")}
              tabindex={4}
            />
          </.form>
          <.alert
            :if={@email_auth_enabled? and Flash.get(@flash, :passkey_error)}
            id="passkey-login-error"
            type="secondary"
            status="error"
            size="small"
            title={Flash.get(@flash, :passkey_error)}
          />
          <form
            :if={@test_user_login_enabled?}
            action={Authentication.login_path(~p"/users/log_in", @return_to)}
            method="post"
            style="display: contents;"
          >
            <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
            <input type="hidden" name="user[email]" value="tuistrocks@tuist.dev" />
            <input type="hidden" name="user[password]" value="tuistrocks" />
            <button
              type="submit"
              class="noora-button"
              data-variant="secondary"
              data-size="large"
              style="width: 100%;"
            >
              <span>{dgettext("dashboard_auth", "Log in as test user")}</span>
            </button>
          </form>
        </div>
        <div :if={@email_auth_enabled?} data-part="bottom-link">
          <span>{dgettext("dashboard_auth", "Don't have an account?")}</span>
          <.link_button
            navigate={Attribution.with_campaign(~p"/users/register", @campaign_params)}
            variant="primary"
            size="large"
            label={dgettext("dashboard_auth", "Sign up")}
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

  def handle_event("turnstile_state_changed", _payload, socket) do
    {:noreply, socket}
  end

  defp oauth_configured?(assigns) do
    social_oauth_configured?(assigns) or sso_login_available?(assigns)
  end

  defp sso_login_available?(assigns) do
    assigns.okta_configured? or assigns.tuist_hosted? or assigns.sso_configured?
  end

  defp social_oauth_configured?(assigns) do
    assigns.github_configured? or assigns.google_configured? or assigns.apple_configured?
  end

  defp all_social_providers_configured?(assigns) do
    assigns.github_configured? and assigns.google_configured? and assigns.apple_configured?
  end
end
