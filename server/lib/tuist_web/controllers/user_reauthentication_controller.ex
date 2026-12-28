defmodule TuistWeb.UserReauthenticationController do
  @moduledoc """
  Lets a signed-in user confirm who they are without signing out, before a
  security change that needs a recent sign-in or when an organization requires
  a second factor the session hasn't passed. A passkey confirms both; a
  password (with an authenticator code when one is enrolled) confirms the
  sign-in. See `Tuist.Accounts.UserMFA.reauthenticate/3`.
  """
  use TuistWeb, :controller

  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Environment
  alias TuistWeb.Authentication
  alias TuistWeb.RateLimit
  alias TuistWeb.UserMFAController
  alias TuistWeb.UserPasskeyController

  plug :private_response

  def show(conn, params) do
    render_page(conn, params, nil)
  end

  def passkey_options(conn, _params) do
    %{current_user: user, current_user_session: session} = conn.assigns

    if UserPasskeyController.enabled?() do
      {challenge, options} = UserPasskey.authentication_options(user)
      json(conn, %{publicKey: options, token: UserPasskeyController.encrypt_ceremony(conn, purpose(session), challenge)})
    else
      conn |> put_status(:not_found) |> json(%{})
    end
  end

  def create(conn, params) do
    %{current_user: user, current_user_session: session} = conn.assigns
    proof = proof(conn, params)

    result =
      with {:allow, _count} <- RateLimit.Auth.hit(conn),
           {:allow, _count} <- RateLimit.Auth.hit_user(user.id) do
        UserMFA.reauthenticate(user, session, proof)
      else
        {:deny, _limit} -> {:error, :rate_limited}
      end

    UserMFAController.log_authentication_outcome("reauthentication", factor(proof, user), result, user)
    UserMFAController.notify_wrong_code(conn, "reauthentication", result, user)

    case result do
      {:ok, result} ->
        conn
        |> UserMFAController.rotate_session(result)
        |> redirect(to: return_to(params, user))

      # The session was replaced meanwhile, such as by the first of two
      # submissions. Signing out here could clear the cookie that submission
      # just set, so go on: a browser left without a session signs in again.
      {:error, :session_expired} ->
        redirect(conn, to: return_to(params, user))

      {:error, reason} ->
        conn |> put_status(:unauthorized) |> render_page(params, error_message(reason, params))
    end
  end

  # The ceremony token is bound to this browser session, so an assertion made
  # for another session or another ceremony can't confirm this one.
  defp proof(conn, %{"credential_id" => _} = params) do
    challenge =
      UserPasskeyController.enabled?() &&
        UserPasskeyController.decrypt_ceremony(
          conn,
          purpose(conn.assigns.current_user_session),
          params["challenge_token"]
        )

    case challenge do
      %Wax.Challenge{} = challenge -> {:passkey, UserPasskey.challenge_verifier(challenge, params)}
      _ -> {:passkey, fn _user -> {:error, :invalid_passkey} end}
    end
  end

  # A second factor for an organization can't be a password, and a password
  # proves nothing on an instance that turned password sign-in off.
  defp proof(_conn, params) do
    if params["mfa"] != "true" and Environment.email_auth_enabled?() do
      {:password, params["password"], params["mfa_code"]}
    else
      {:passkey, fn _user -> {:error, :invalid_passkey} end}
    end
  end

  defp factor({:passkey, _verifier}, _user), do: "passkey"

  defp factor({:password, _password, _code}, user),
    do: if(UserMFA.enabled?(user), do: "password_and_code", else: "password")

  defp purpose(session), do: {:reauthentication, :crypto.hash(:sha256, session.token)}

  defp render_page(conn, params, error) do
    user = conn.assigns.current_user
    mfa_only? = params["mfa"] == "true"
    passkeys? = UserPasskeyController.enabled?() and UserPasskey.list(user) != []
    # A passkey user's password confirms nothing until the session passed a
    # second factor (see `UserMFA.fresh_session?/2`).
    password_counts? = not passkeys? or not is_nil(conn.assigns.current_user_session.mfa_verified_at)

    conn
    |> put_view(TuistWeb.UserMFAHTML)
    |> render(:reauthenticate,
      error: error,
      email: user.email,
      passkeys?: passkeys?,
      password?: not mfa_only? and password_counts? and Environment.email_auth_enabled?() and User.password_set?(user),
      mfa_code?: UserMFA.enabled?(user),
      mfa_only?: mfa_only?,
      return_to: Authentication.session_return_to(params["return_to"]),
      head_title: dgettext("dashboard_auth", "Confirm it's you · Tuist")
    )
  end

  defp return_to(params, user),
    do: Authentication.session_return_to(params["return_to"]) || Authentication.signed_in_path(user)

  defp error_message(:invalid_password, _params), do: dgettext("dashboard_auth", "The password is incorrect.")

  defp error_message(:rate_limited, _params),
    do: dgettext("dashboard", "You've exceeded the rate limit. Try again later.")

  defp error_message(:passkey_required, _params), do: dgettext("dashboard_auth", "Use your passkey to continue.")

  defp error_message(:invalid_passkey, _params),
    do: dgettext("dashboard_auth", "The passkey could not be verified. Try again.")

  defp error_message(_reason, _params),
    do:
      dgettext(
        "dashboard_auth",
        "The code is invalid, already used, or too many attempts were made. Try a new code later."
      )

  defp private_response(conn, _opts) do
    conn |> put_resp_header("cache-control", "private, no-store") |> put_resp_header("referrer-policy", "no-referrer")
  end
end
