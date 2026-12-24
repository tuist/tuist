defmodule TuistWeb.UserSessionController do
  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Environment
  alias TuistWeb.Authentication
  alias TuistWeb.Turnstile

  require Logger

  def create(conn, %{"_action" => "registered"} = params) do
    create(conn, params, "Account created successfully!")
  end

  def create(conn, %{"_action" => "password_updated"} = params) do
    conn
    |> put_session(:user_return_to, ~p"/users/settings")
    |> create(params, "Password updated successfully!")
  end

  def create(conn, params) do
    conn
    |> Authentication.restore_login_return_to(params)
    |> create(params, nil)
  end

  defp create(conn, params, info) do
    if Environment.email_auth_enabled?() do
      rate_limited_create(conn, params, info)
    else
      conn
      |> put_flash(:error, "Email and password sign-in is disabled.")
      |> redirect(to: Authentication.login_path(~p"/users/log_in", params["return_to"]))
      |> halt()
    end
  end

  defp rate_limited_create(conn, params, info) do
    case TuistWeb.RateLimit.Auth.hit(conn) do
      {:allow, _count} ->
        turnstile_verified_create(conn, params, info)

      {:deny, _limit} ->
        log_authentication_outcome("rate_limited", extract_email(params))

        conn
        |> put_flash(:error, dgettext("dashboard", "You've exceeded the rate limit. Try again later."))
        |> redirect(to: Authentication.login_path(~p"/users/log_in", params["return_to"]))
        |> halt()
    end
  end

  # Rate limiting caps per-IP brute force. Turnstile catches distributed
  # credential stuffing where each attempt comes from a fresh address, so
  # the per-IP counter never trips. Skipped automatically when the flag is
  # off, which keeps self-hosted installs unaffected.
  defp turnstile_verified_create(conn, params, info) do
    case Turnstile.verify(Map.get(params, "cf-turnstile-response"), expected_action: "email_login") do
      :ok ->
        do_create(conn, params, info)

      {:error, _reason} ->
        log_authentication_outcome("turnstile_failed", extract_email(params))

        conn
        |> put_flash(:email, extract_email(params))
        |> put_flash(:error, dgettext("dashboard_auth", "Please complete the security check and try again."))
        |> redirect(to: Authentication.login_path(~p"/users/log_in", params["return_to"]))
        |> halt()
    end
  end

  defp extract_email(params) do
    email =
      case params do
        %{"user" => %{"email" => value}} -> value
        %{"user[email]" => value} -> value
        _ -> nil
      end

    if is_binary(email), do: String.trim(email)
  end

  defp do_create(conn, params, info) do
    user_params =
      %{"email" => email, "password" => password} =
      if Map.has_key?(params, "user") do
        params["user"]
      else
        %{
          "email" => params["user[email]"],
          "password" => params["user[password]"],
          "remember_me" => params["user[remember_me]"]
        }
      end

    email = String.trim(email)

    case Accounts.get_user_by_email_and_password(email, password) do
      {:ok, user} ->
        log_authentication_outcome("success", email)

        conn = if info, do: put_flash(conn, :info, info), else: conn
        Authentication.log_in_user(conn, user, user_params)

      {:error, :invalid_email_or_password} ->
        log_authentication_outcome("invalid_credentials", email)

        # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
        conn
        |> put_flash(:email, email)
        |> put_flash(:error, "Invalid email or password")
        |> redirect(to: Authentication.login_path(~p"/users/log_in", params["return_to"]))
        |> halt()

      {:error, :not_confirmed} ->
        log_authentication_outcome("unconfirmed", email)

        # Valid credentials but an unconfirmed email. The password already proved
        # ownership, so carry the email to the resend page for a one-click resend
        # instead of dead-ending on the login form.
        conn
        |> put_session(:unconfirmed_email, email)
        |> redirect(to: ~p"/users/confirm")
        |> halt()
    end
  end

  # Every outcome of a sign-in attempt redirects, successes and failures alike,
  # so the response status cannot tell them apart. Reviewing authentication
  # needs an explicit outcome to count, which is what this emits. The acting
  # address is already on the record from the observability context.
  #
  # `auth_principal` is a keyed pseudonym of the email tried. Single attempts
  # against several usernames from one address (how ARTEX found a dormant bot
  # account at Bitrise) show up as many principals per `client_address`; Pulse
  # counts them, so no replica has to hold shared state.
  defp log_authentication_outcome(outcome, email) do
    Logger.info("authentication attempt",
      auth_outcome: outcome,
      auth_principal: Tuist.ThreatIndicators.principal(email)
    )
  end

  def new(conn, params) do
    case Authentication.session_return_to(params["return_to"]) do
      nil ->
        redirect(conn, to: ~p"/users/log_in")

      return_to ->
        conn
        |> put_session(:user_return_to, return_to)
        |> redirect(to: ~p"/users/log_in?#{%{return_to: return_to}}")
    end
  end

  def delete(conn, params) do
    Authentication.log_out_user(conn, return_to: params["return_to"])
  end
end
