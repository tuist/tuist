defmodule TuistWeb.UserRegistrationLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.AppAuthComponents

  alias Phoenix.Flash
  alias Tuist.Accounts
  alias Tuist.Ecto.Utils
  alias Tuist.Environment
  alias Tuist.Marketing.Attribution
  alias TuistWeb.GoogleOneTap
  alias TuistWeb.SignupProtection
  alias TuistWeb.Turnstile

  require Logger

  def render(assigns) do
    ~H"""
    <.noora_registration {assigns} />
    """
  end

  def noora_registration(assigns) do
    ~H"""
    <div :if={!@success} id="signup">
      <GoogleOneTap.prompt current_user={assigns[:current_user]} live />
      <div data-part="wrapper">
        <div data-part="frame">
          <div data-part="features">
            <div data-part="feature">
              <div>
                <div data-part="icon"><.database /></div>
                <span data-part="title">{dgettext("dashboard_auth", "Cache")}</span>
              </div>
              <span data-part="description">
                {dgettext("dashboard_auth", "Cut build times by caching and reusing binaries.")}
              </span>
            </div>
            <div data-part="feature">
              <div>
                <div data-part="icon"><.exchange /></div>
                <span data-part="title">{dgettext("dashboard_auth", "Selective testing")}</span>
              </div>
              <span data-part="description">
                {dgettext("dashboard_auth", "Speed up CI by testing only what changed.")}
              </span>
            </div>
            <div data-part="feature">
              <div>
                <div data-part="icon"><.versions /></div>
                <span data-part="title">{dgettext("dashboard_auth", "Build and test insights")}</span>
              </div>
              <span data-part="description">
                {dgettext(
                  "dashboard_auth",
                  "Analyze builds and test runs to keep CI fast and reliable."
                )}
              </span>
            </div>
            <div data-part="feature">
              <div>
                <div data-part="icon"><.progress_x /></div>
                <span data-part="title">{dgettext("dashboard_auth", "Flaky tests")}</span>
              </div>
              <span data-part="description">
                {dgettext(
                  "dashboard_auth",
                  "Detect, track, and quarantine flaky tests automatically."
                )}
              </span>
            </div>
            <div data-part="feature">
              <div>
                <div data-part="icon"><.devices /></div>
                <span data-part="title">{dgettext("dashboard_auth", "Previews")}</span>
              </div>
              <span data-part="description">
                {dgettext("dashboard_auth", "Instantly share your app using a URL.")}
              </span>
            </div>
          </div>
          <div data-part="image" data-oauth-enabled={oauth_configured?()}>
            <img
              data-theme="light"
              src={~p"/app/images/signup-light.webp"}
              width="658"
              height="434"
              decoding="async"
            />
            <img
              data-theme="dark"
              src={~p"/app/images/signup-dark.webp"}
              width="658"
              height="434"
              decoding="async"
            />
          </div>
        </div>
        <div data-part="frame">
          <div data-part="content">
            <.tuist_mark data-part="logo" aria-label={dgettext("dashboard_auth", "Tuist Logo")} />
            <div data-part="dots">
              <.dots_light />
              <.dots_dark />
            </div>
            <div data-part="header">
              <h1 data-part="title">{dgettext("dashboard_auth", "Sign up for Tuist")}</h1>
              <span data-part="subtitle">
                {dgettext("dashboard_auth", "Welcome! Create an account to continue")}
              </span>
            </div>
            <div
              :if={oauth_configured?()}
              data-part="oauth"
              data-compact={
                @github_configured? and @apple_configured? and
                  @google_configured? and
                  @okta_configured?
              }
            >
              <.button
                :if={@github_configured?}
                href={Attribution.with_campaign(~p"/users/auth/github", @campaign_params)}
                variant="secondary"
                size="medium"
                label="GitHub"
              >
                <:icon_left>
                  <.brand_github />
                </:icon_left>
              </.button>
              <.button
                :if={@google_configured?}
                href={Attribution.with_campaign(~p"/users/auth/google", @campaign_params)}
                variant="secondary"
                size="medium"
                label="Google"
              >
                <:icon_left>
                  <.brand_google />
                </:icon_left>
              </.button>
              <.button
                :if={@okta_configured?}
                href={Attribution.with_campaign(~p"/users/auth/okta", @campaign_params)}
                variant="secondary"
                size="medium"
                label="Okta"
              >
                <:icon_left>
                  <.brand_okta />
                </:icon_left>
              </.button>
              <.button
                :if={@apple_configured?}
                href={Attribution.with_campaign(~p"/users/auth/apple", @campaign_params)}
                variant="secondary"
                size="medium"
                label="Apple"
              >
                <:icon_left>
                  <.brand_apple />
                </:icon_left>
              </.button>
            </div>
            <.content_divider :if={oauth_configured?()} text="OR" />
            <.form data-part="form" for={@form} id="login_form" phx-submit="save">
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
                name="user[email]"
                id="email"
                label={dgettext("dashboard_auth", "Email address")}
                type="email"
                placeholder="hello@tuist.dev"
                show_prefix={false}
                required
                tabindex={1}
              />
              <.text_input
                field={@form[:password]}
                name="user[password]"
                label={dgettext("dashboard_auth", "Password")}
                id="password"
                type="password"
                input_type="password"
                error={format_password_error(@errors)}
                show_prefix={false}
                required
                tabindex={2}
              />
              <.text_input
                field={@form[:username]}
                name="user[username]"
                label={dgettext("dashboard_auth", "Username")}
                id="Username"
                type="basic"
                hint={dgettext("dashboard_auth", "Username may only contain alphanumeric characters")}
                error={Map.get(@errors, :name)}
                show_prefix={false}
                required
                tabindex={3}
              />
              <div
                :if={@turnstile_required? and is_binary(@turnstile_site_key)}
                id="email-signup-turnstile"
                phx-hook="Turnstile"
                phx-update="ignore"
                data-action="email_signup"
                data-sitekey={@turnstile_site_key}
              >
                <input data-turnstile-response name="cf-turnstile-response" type="hidden" />
              </div>
              <SignupProtection.field id="email-signup-protection" provider={@signup_provider} />
              <span :if={@turnstile_error} data-part="turnstile-error">{@turnstile_error}</span>
              <span
                :if={@submit_pending?}
                data-part="turnstile-pending"
                aria-live="polite"
              >
                {dgettext("dashboard_auth", "Verifying, one moment...")}
              </span>
              <.button
                variant="primary"
                size="large"
                label={dgettext("dashboard_auth", "Sign up")}
                tabindex={4}
              />
            </.form>
          </div>
          <div data-part="bottom-link">
            <span>{dgettext("dashboard_auth", "Already have an account?")}</span>
            <.link_button
              navigate={Attribution.with_campaign(~p"/users/log_in", @campaign_params)}
              variant="primary"
              size="large"
              label={dgettext("dashboard_auth", "Log in")}
            />
          </div>
        </div>
      </div>
      <div data-part="background">
        <div data-part="top-right-gradient"></div>
        <div data-part="bottom-left-gradient"></div>
        <div data-part="shell"><.shell /></div>
      </div>
      <.terms_and_privacy />
    </div>
    <div :if={@success} id="signup-success">
      <div data-part="wrapper">
        <div data-part="frame">
          <div data-part="content">
            <.tuist_mark data-part="logo" aria-label={dgettext("dashboard_auth", "Tuist Logo")} />
            <div data-part="dots">
              <.dots_light />
              <.dots_dark />
            </div>
            <div data-part="header">
              <h1 data-part="title">{dgettext("dashboard_auth", "Confirm your account")}</h1>
              <span data-part="subtitle">
                {dgettext(
                  "dashboard_auth",
                  "Check your inbox for a confirmation email and click the link to continue."
                )}
              </span>
            </div>
          </div>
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

  defp oauth_configured? do
    (Environment.github_oauth_configured?() and Environment.github_auth_enabled?()) ||
      (Environment.google_oauth_configured?() and Environment.google_auth_enabled?()) ||
      (Environment.okta_oauth_configured?() and Environment.okta_auth_enabled?()) ||
      (Environment.apple_oauth_configured?() and Environment.apple_auth_enabled?())
  end

  defp format_password_error(errors) do
    case Map.get(errors, :password) do
      nil ->
        nil

      errors when is_binary(errors) ->
        String.trim_trailing(errors, ".")

      errors when is_list(errors) ->
        Enum.map_join(errors, ". ", &String.trim_trailing(&1, ".")) <> "."
    end
  end

  def mount(params, session, socket) do
    if Environment.email_auth_enabled?() do
      form =
        to_form(%{}, as: "user")

      socket =
        socket
        |> assign(:head_title, "#{dgettext("dashboard_auth", "Sign up")} · Tuist")
        |> assign(:form, form)
        |> assign(:success, false)
        |> assign(:errors, %{})
        |> assign(:registration_session_token, Map.get(session, "_csrf_token"))
        # The campaign rides in the page's URL, so it needs no cookie or session.
        |> assign(:signup_attribution, Attribution.signup_from_params(params))
        |> assign(:campaign_params, Attribution.campaign_query(params))
        |> assign(:signup_provider, SignupProtection.provider(nil))
        |> assign(:signup_client, SignupProtection.client(session, socket))
        |> assign(:turnstile_required?, Turnstile.required?())
        |> assign(:turnstile_site_key, Turnstile.site_key())
        |> assign(:turnstile_error, nil)
        |> assign(:turnstile_ready?, false)
        |> assign(:submit_pending?, false)
        |> assign(:github_configured?, Environment.github_oauth_configured?() and Environment.github_auth_enabled?())
        |> assign(:google_configured?, Environment.google_oauth_configured?() and Environment.google_auth_enabled?())
        |> assign(:okta_configured?, Environment.okta_oauth_configured?() and Environment.okta_auth_enabled?())
        |> assign(:apple_configured?, Environment.apple_oauth_configured?() and Environment.apple_auth_enabled?())

      {
        :ok,
        socket,
        temporary_assigns: [form: nil]
      }
    else
      {:ok, redirect(socket, to: ~p"/users/log_in")}
    end
  end

  def handle_event("save", params, socket) do
    cond do
      not Environment.email_auth_enabled?() ->
        {:noreply, redirect(socket, to: ~p"/users/log_in")}

      socket.assigns.turnstile_required? and not socket.assigns.turnstile_ready? ->
        # Optimistic-submit gate: the user clicked Sign up before the widget
        # produced a token. Show a "Verifying, one moment" message and tell
        # the hook to re-fire the form's submit as soon as the token lands,
        # so the click is never dropped and the user does not have to click
        # again. The server-side token check still runs on the re-fire.
        {:noreply,
         socket
         |> assign(:submit_pending?, true)
         |> assign(:turnstile_error, nil)
         |> push_event("turnstile:submit-when-ready", %{id: "email-signup-turnstile"})}

      true ->
        handle_save(params, socket)
    end
  end

  def handle_event("turnstile_state_changed", %{"state" => state}, socket) do
    {:noreply, apply_turnstile_state(socket, state)}
  end

  defp handle_save(params, socket) do
    socket = assign(socket, :submit_pending?, false)

    case SignupProtection.verify_signup(socket.assigns, params, "email_signup") do
      {:ok, on_success} ->
        save_user(Map.get(params, "user", %{}), on_success, assign(socket, :turnstile_error, nil))

      {:error, :unsupported_email} ->
        {:noreply,
         socket
         |> assign(form: to_form(Map.take(params["user"], ~w(email username)), as: :user), errors: %{})
         |> put_flash(
           :error,
           dgettext(
             "dashboard_auth",
             "We can't accept this email address. Please use a different work or personal email."
           )
         )
         |> reset_turnstile()}

      {:error, :castle_failed} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           dgettext("dashboard_auth", "We couldn't verify your sign-up. Please reload the page and try again.")
         )
         |> reset_turnstile()}

      {:error, :rate_limited} ->
        {:noreply,
         socket
         |> assign(:turnstile_error, dgettext("dashboard_auth", "Too many sign-up attempts. Please try again later."))
         |> reset_turnstile()}

      {:error, :missing_session} ->
        {:noreply,
         socket
         |> assign(
           :turnstile_error,
           dgettext("dashboard_auth", "Your session has expired. Please reload the page and try again.")
         )
         |> reset_turnstile()}

      {:error, :turnstile_failed} ->
        {:noreply,
         socket
         |> assign(:turnstile_error, dgettext("dashboard_auth", "Please complete the security check and try again."))
         |> reset_turnstile()}
    end
  end

  defp apply_turnstile_state(socket, "ready"),
    do: socket |> assign(:turnstile_ready?, true) |> assign(:turnstile_error, nil)

  defp apply_turnstile_state(socket, "unavailable") do
    log_turnstile_failure(:unavailable, "email_signup")

    socket
    |> assign(:turnstile_ready?, false)
    |> assign(
      :turnstile_error,
      dgettext(
        "dashboard_auth",
        "The security check could not load. Check for a blocker on challenges.cloudflare.com and reload the page."
      )
    )
  end

  defp apply_turnstile_state(socket, "error") do
    log_turnstile_failure(:error, "email_signup")

    socket
    |> assign(:turnstile_ready?, false)
    |> assign(
      :turnstile_error,
      dgettext("dashboard_auth", "The security check failed. Please reload the page and try again.")
    )
  end

  defp apply_turnstile_state(socket, _state), do: assign(socket, :turnstile_ready?, false)

  # Server-side evidence for the failure classes the widget produces before
  # the user ever clicks Sign up. Turnstile.verify/2's existing warnings only
  # fire once the token reaches siteverify, which never happens when the
  # widget itself is broken. Logging + telemetry here mean a silent widget
  # failure (script blocked, live_navigate stripping the load, challenge
  # errored out) leaves a countable trail regardless of whether the user
  # tries to submit or bounces.
  defp log_turnstile_failure(state, action) do
    Logger.warning("Turnstile widget reported #{state} on #{action}",
      turnstile_state: state,
      turnstile_action: action
    )

    :telemetry.execute(
      [:tuist, :turnstile, :failure],
      %{count: 1},
      %{state: state, action: action}
    )
  end

  defp save_user(user_params, on_success, socket) do
    case user_params
         |> Map.get("email", "")
         |> String.trim()
         |> Accounts.create_user(
           password: Map.get(user_params, "password"),
           handle: user_params |> Map.get("username", "") |> String.trim(),
           attribution: socket.assigns.signup_attribution
         ) do
      {:ok, user} ->
        on_success.(user)

        if Environment.skip_email_confirmation?() do
          # When email confirmation is skipped, redirect to login page with success message
          # User is already confirmed and can log in immediately
          {:noreply,
           socket
           |> put_flash(:info, dgettext("dashboard_auth", "Account created successfully! Please log in."))
           |> redirect(to: ~p"/users/log_in")}
        else
          Accounts.deliver_user_confirmation_instructions(%{
            user: user,
            confirmation_url: &url(~p"/users/confirm/#{&1}")
          })

          {:noreply, assign(socket, :success, true)}
        end

      {:error, :account_handle_taken} ->
        {:noreply,
         socket
         |> put_flash(:error, dgettext("dashboard_auth", "Account name is already taken"))
         |> reset_turnstile()}

      {:error, :email_taken} ->
        {:noreply,
         socket
         |> put_flash(:error, dgettext("dashboard_auth", "Email is already taken"))
         |> reset_turnstile()}

      {:error, %Ecto.Changeset{} = changeset} ->
        socket =
          assign(socket,
            form: to_form(user_params, as: :user),
            errors: Utils.errors_on(changeset)
          )

        {:noreply, reset_turnstile(socket)}

      {:error, errors} ->
        socket = assign(socket, form: to_form(user_params, as: :user), errors: errors)
        {:noreply, reset_turnstile(socket)}
    end
  end

  defp reset_turnstile(socket) do
    socket = assign(socket, :submit_pending?, false)

    if socket.assigns.turnstile_required? do
      socket
      |> assign(:turnstile_ready?, false)
      |> push_event("turnstile:reset", %{id: "email-signup-turnstile"})
    else
      socket
    end
  end
end
