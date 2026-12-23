defmodule TuistWeb.AuthController do
  @moduledoc """
  Auth controller.
  """

  use TuistWeb, :controller

  alias Tuist.Accounts
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Marketing.Attribution
  alias Tuist.OAuth.Google
  alias Tuist.OAuth2.SSOClient
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError
  alias TuistWeb.GoogleOneTap
  alias TuistWeb.Plugs.OAuthReturnToPlug
  alias TuistWeb.RemoteIp
  alias Ueberauth.Auth
  alias Ueberauth.Auth.Credentials
  alias Ueberauth.Auth.Extra
  alias Ueberauth.Auth.Info
  alias Ueberauth.Failure.Error

  require Logger

  @google_one_tap_max_age 3600
  @google_one_tap_max_challenges 10
  # Read outstanding aggregate challenges from the compatibility release;
  # new starts always own a distinct cookie.
  @google_one_tap_cookie "_tuist_google_one_tap"
  @google_one_tap_cookie_prefix "_tuist_google_one_tap_"
  @google_one_tap_cookie_options [
    path: "/auth/google/one-tap",
    http_only: true,
    same_site: "Lax",
    secure: Application.compile_env(:tuist, :session_cookie_secure, false)
  ]

  defp log(level, message) do
    if not Tuist.Environment.test?() do
      Logger.log(level, "[OAuth2] #{message}")
    end
  end

  def request(_conn, _params) do
    raise NotFoundError,
          dgettext("dashboard", "The authentication URL is not supported")
  end

  def google_one_tap_start(conn, _params) do
    conn = fetch_google_one_tap_cookies(conn)

    # Refuse excess starts instead of evicting an active tab. This admission
    # bound is per incoming snapshot; simultaneous starts can exceed it.
    if GoogleOneTap.enabled?(conn.assigns[:current_user]) and
         length(google_one_tap_challenges(conn)) < @google_one_tap_max_challenges do
      nonce = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      challenge = %{nonce: nonce, issued_at: DateTime.to_unix(DateTime.utc_now())}

      conn
      |> put_resp_cookie(
        @google_one_tap_cookie_prefix <> nonce,
        challenge,
        [sign: true, max_age: @google_one_tap_max_age] ++ @google_one_tap_cookie_options
      )
      |> put_resp_header("cache-control", "private, no-store")
      |> json(%{client_id: Tuist.Environment.google_oauth_client_id(), nonce: nonce, csrf_token: get_csrf_token()})
    else
      send_resp(conn, :no_content, "")
    end
  end

  def google_one_tap(conn, params) do
    conn = fetch_google_one_tap_cookies(conn)
    matching = Enum.filter(google_one_tap_challenges(conn), &(&1.nonce == params["nonce"]))

    conn =
      conn
      |> consume_google_one_tap_challenge(params["nonce"])
      |> put_resp_header("cache-control", "private, no-store")

    with true <- GoogleOneTap.enabled?(conn.assigns[:current_user]),
         [%{nonce: nonce}] <- matching,
         {:ok, claims} <- Google.verify_identity_token(params["credential"], nonce) do
      conn = Authentication.restore_login_return_to(conn, params)

      if Google.authoritative_email?(claims) or match?({:ok, _}, Accounts.get_oauth2_identity(:google, claims["sub"])) do
        # One Tap has no OAuth `state`; its form posts the page's campaign
        # in its URL instead.
        complete_oauth_callback(
          conn,
          %Auth{
            provider: :google,
            uid: claims["sub"],
            info: %Info{email: claims["email"], name: claims["name"], image: claims["picture"]},
            extra: %Extra{raw_info: %{user: claims}}
          },
          attribution: Attribution.signup_from_params(params)
        )
      else
        redirect(conn,
          to:
            ~p"/users/auth/google"
            |> Authentication.login_path(get_session(conn, :user_return_to))
            |> Attribution.with_campaign(params)
        )
      end
    else
      failure ->
        log(:warning, "Google One Tap sign-in failed: #{inspect(failure)}")

        conn
        |> put_flash(
          :error,
          dgettext("dashboard_auth", "Google sign-in could not be completed. Please try logging in again.")
        )
        |> redirect(
          to: ~p"/users/log_in" |> Authentication.login_path(params["return_to"]) |> Attribution.with_campaign(params)
        )
    end
  end

  defp fetch_google_one_tap_cookies(conn) do
    conn = fetch_cookies(conn)
    names = Enum.filter(Map.keys(conn.req_cookies), &String.starts_with?(&1, @google_one_tap_cookie_prefix))
    fetch_cookies(conn, signed: [@google_one_tap_cookie | names])
  end

  defp google_one_tap_challenges(conn) do
    now = DateTime.to_unix(DateTime.utc_now())

    independent =
      Enum.flat_map(conn.cookies, fn
        {name, %{nonce: nonce} = challenge} when is_binary(nonce) ->
          if name == @google_one_tap_cookie_prefix <> nonce, do: [challenge], else: []

        _ ->
          []
      end)

    Enum.filter(independent ++ List.wrap(conn.cookies[@google_one_tap_cookie]), fn
      %{nonce: nonce, issued_at: issued_at} when is_binary(nonce) and is_integer(issued_at) ->
        age = now - issued_at
        age >= 0 and age < @google_one_tap_max_age

      _ ->
        false
    end)
  end

  defp consume_google_one_tap_challenge(conn, nonce) do
    conn =
      if is_binary(nonce) and byte_size(nonce) == 43 and nonce =~ ~r/\A[A-Za-z0-9_-]+\z/ do
        delete_resp_cookie(conn, @google_one_tap_cookie_prefix <> nonce, @google_one_tap_cookie_options)
      else
        conn
      end

    # Do not write the legacy aggregate at all for independent challenges.
    # Legacy requests retain their old consumption semantics during rollout.
    case conn.cookies[@google_one_tap_cookie] do
      challenges when is_list(challenges) ->
        if Enum.any?(challenges, &match?(%{nonce: ^nonce}, &1)) do
          remaining = Enum.filter(google_one_tap_challenges(conn), &(&1.nonce != nonce and &1 in challenges))
          put_google_one_tap_challenges(conn, remaining)
        else
          conn
        end

      _ ->
        conn
    end
  end

  defp put_google_one_tap_challenges(conn, []),
    do: delete_resp_cookie(conn, @google_one_tap_cookie, @google_one_tap_cookie_options)

  defp put_google_one_tap_challenges(conn, challenges) do
    put_resp_cookie(
      conn,
      @google_one_tap_cookie,
      challenges,
      [sign: true, max_age: @google_one_tap_max_age] ++ @google_one_tap_cookie_options
    )
  end

  def okta_request(conn, params), do: sso_request(conn, params, :okta)
  def oauth2_request(conn, params), do: sso_request(conn, params, :oauth2)

  def okta_callback(conn, params), do: sso_callback(conn, params, :okta)
  def oauth2_callback(conn, params), do: sso_callback(conn, params, :oauth2)

  defp sso_request(conn, params, route_provider) do
    case params do
      %{"organization_id" => organization_id} ->
        with {:ok, %Organization{} = organization} <- Accounts.get_organization_by_id(organization_id),
             {:ok, config} <- Accounts.oauth2_config_for_organization(organization) do
          state = OAuthReturnToPlug.version_state(Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false))

          query_params =
            maybe_put_login_hint(
              %{
                response_type: "code",
                client_id: config.client_id,
                redirect_uri: sso_callback_url(route_provider),
                scope: "openid email profile",
                state: state
              },
              params["login_hint"]
            )

          url = config.authorize_url <> "?" <> URI.encode_query(query_params)

          conn
          |> OAuthReturnToPlug.put(state, Map.get(params, "return_to", get_session(conn, :user_return_to)))
          |> put_session(:sso_organization_id, organization_id)
          |> put_session(:sso_state, state)
          |> put_session(:sso_route_provider, route_provider)
          |> redirect(external: url)
        else
          {:error, :not_found} ->
            raise_sso_unauthorized(:organization_not_found)

          {:error, :oauth2_not_configured} ->
            raise_sso_unauthorized(:sso_not_configured)
        end

      _ ->
        raise_sso_unauthorized(:missing_organization_id)
    end
  end

  defp sso_callback(conn, _params, _route_provider) do
    case {get_session(conn, :sso_organization_id), get_session(conn, :sso_state)} do
      {organization_id, state} when not is_nil(organization_id) and not is_nil(state) ->
        if conn.params["state"] != state do
          raise_sso_unauthorized(:state_mismatch)
        end

        validate_sso_callback_params!(conn.params)

        route_provider = get_session(conn, :sso_route_provider) || :oauth2

        with {:ok, %Organization{} = organization} <- Accounts.get_organization_by_id(organization_id),
             {:ok, config} <- Accounts.oauth2_config_for_organization(organization),
             {:ok, auth} <- sso_auth(conn, organization, config, route_provider) do
          conn
          |> delete_session(:sso_organization_id)
          |> delete_session(:sso_state)
          |> delete_session(:sso_route_provider)
          |> OAuthReturnToPlug.restore(conn.params)
          |> complete_oauth_callback(auth, sso_organization: organization)
        else
          {:error, :not_found} ->
            raise_sso_unauthorized(:organization_not_found)

          {:error, :oauth2_not_configured} ->
            raise_sso_unauthorized(:sso_not_configured)

          {:error, reason} ->
            log(:error, "Failed SSO callback: #{inspect(reason)}")
            raise_sso_unauthorized(reason)
        end

      _ ->
        raise_sso_unauthorized(:expired_session)
    end
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "You have been logged out!")
    |> Authentication.log_out_user()
  end

  def callback(%{assigns: %{ueberauth_failure: failure}} = _conn, _params) do
    log(
      :error,
      "Ueberauth failed authenticating: #{inspect(failure)}"
    )

    raise UnauthorizedError, oauth_failure_message(failure)
  end

  def callback(%{assigns: %{ueberauth_auth: auth}} = conn, params) do
    if provider_auth_enabled?(auth.provider) do
      conn |> OAuthReturnToPlug.restore(params) |> complete_oauth_callback(auth)
    else
      raise NotFoundError,
            dgettext("dashboard", "The authentication URL is not supported")
    end
  end

  # A new identity is linked to, or creates, the account with the provider's
  # email, so that email has to be one the provider verified. Google reports
  # verification per account; the other providers only return verified
  # addresses.
  defp provider_email_verified?(%Auth{provider: :google, extra: %{raw_info: %{user: user}}}),
    do: user["email_verified"] == true

  defp provider_email_verified?(%Auth{provider: :google}), do: false
  defp provider_email_verified?(_auth), do: true

  defp ensure_provider_email_verified!(auth) do
    if not provider_email_verified?(auth) do
      raise UnauthorizedError,
            dgettext("dashboard", "Verify your email address with your sign-in provider, then try again.")
    end
  end

  # A returning sign-in through an instance-configured provider that still
  # reports the account's address, verified, proves control of it again.
  defp record_returning_mailbox_proof(user, auth) do
    if Accounts.instance_email_provider?(auth.provider) and provider_email_verified?(auth) and
         is_binary(auth.info.email) and String.downcase(auth.info.email) == user.email do
      {:ok, user} = Accounts.record_returning_mailbox_proof(user)
      user
    else
      user
    end
  end

  defp callback_state(%Plug.Conn{params: %{"state" => state}}), do: state
  defp callback_state(_conn), do: nil

  defp provider_auth_enabled?(:github), do: Tuist.Environment.github_auth_enabled?()
  defp provider_auth_enabled?(:google), do: Tuist.Environment.google_auth_enabled?()
  defp provider_auth_enabled?(:apple), do: Tuist.Environment.apple_auth_enabled?()
  defp provider_auth_enabled?(_provider), do: true

  defp complete_oauth_callback(conn, auth, opts \\ []) do
    conn = adopt_legacy_return_to(conn)
    sso_organization = Keyword.get(opts, :sso_organization)
    provider_organization_id = Accounts.extract_provider_organization_id(auth)

    # Provider sign-ins offer no "Keep me logged in" choice. Like other
    # identity-provider logins they persist, bounded by the server-side idle
    # and absolute session deadlines; a browser-session cookie would sign the
    # user out whenever the browser discards it, as mobile Safari often does.
    auth_params = %{
      "remember_me" => "true",
      auth_method: auth.provider,
      provider_organization_id: provider_organization_id,
      sso_organization_id: get_in(sso_organization, [Access.key(:id)])
    }

    case Accounts.get_oauth2_identity(auth.provider, auth.uid, provider_organization_id) do
      {:ok, oauth2_identity} ->
        if not linked_sso_sign_in_allowed?(oauth2_identity.user, auth.provider, sso_organization) do
          log(
            :warning,
            "Refused sign-in of user #{oauth2_identity.user.id} via custom SSO provider #{auth.provider}: the account is no longer a member, managed by the organization's SCIM, or on its trusted domain."
          )

          raise_sso_unauthorized(:existing_user_not_member)
        end

        user = record_returning_mailbox_proof(oauth2_identity.user, auth)
        Authentication.log_in_user(conn, user, auth_params)

      {:error, :not_found} ->
        ensure_provider_email_verified!(auth)
        return_to = get_session(conn, :user_return_to)

        case Accounts.get_user_by_email(auth.info.email) do
          {:error, :not_found} ->
            invitation =
              pending_invitation_for_email(
                auth.info.email,
                sso_organization
              )

            # A signed-in user is linked rather than signed up, since signup
            # cannot be completed while signed in.
            cond do
              signed_in_user = signed_in_sso_link_user(conn, auth.provider, sso_organization) ->
                confirm_sso_link(
                  conn,
                  signed_in_user,
                  auth,
                  sso_organization,
                  provider_organization_id,
                  return_to
                )

              new_sso_user_allowed?(auth.provider, sso_organization, auth.info.email, invitation) ->
                oauth_data = %{
                  "provider" => to_string(auth.provider),
                  "uid" => to_string(auth.uid),
                  "email" => auth.info.email,
                  "provider_organization_id" => provider_organization_id,
                  "sso_organization_id" => get_in(sso_organization, [Access.key(:id)]),
                  "oauth_return_url" => return_to,
                  "invitation_token" => invitation_token_for_signup(invitation, sso_organization, auth.info.email)
                }

                # The campaign the sign-up page passed on waits on the server
                # for the username step, not in the session.
                Attribution.hold(
                  ["oauth_signup", oauth_data["provider"], oauth_data["uid"]],
                  Keyword.get_lazy(opts, :attribution, fn -> Attribution.held(["oauth_state", callback_state(conn)]) end)
                )

                conn
                |> put_session(:pending_oauth_signup, oauth_data)
                |> redirect(to: ~p"/users/choose-username")
                |> halt()

              true ->
                raise_sso_unauthorized(new_sso_user_rejection_reason(sso_organization, auth.info.email))
            end

          {:ok, existing_user} ->
            link_existing_user_and_log_in(
              conn,
              existing_user,
              auth,
              auth_params,
              sso_organization,
              provider_organization_id,
              return_to
            )
        end
    end
  end

  defp link_existing_user_and_log_in(
         conn,
         existing_user,
         auth,
         auth_params,
         sso_organization,
         provider_organization_id,
         return_to
       ) do
    invitation =
      pending_invitation_for(
        existing_user,
        sso_organization
      )

    cond do
      can_link_existing_user?(existing_user, auth.provider, sso_organization) ->
        link_by_email_and_log_in(
          conn,
          existing_user,
          auth,
          auth_params,
          invitation,
          sso_organization,
          provider_organization_id,
          return_to
        )

      signed_in_user = signed_in_sso_link_user(conn, auth.provider, sso_organization) ->
        confirm_sso_link(conn, signed_in_user, auth, sso_organization, provider_organization_id, return_to)

      invitation ->
        conn
        |> maybe_put_post_invitation_context(
          return_to,
          existing_user.id,
          invitation.token
        )
        |> redirect(to: ~p"/auth/invitations/#{invitation.token}")
        |> halt()

      Accounts.belongs_to_organization?(existing_user, sso_organization) ->
        log_in_to_link_sso(conn, auth.provider, sso_organization)

      true ->
        log(
          :warning,
          "Refused to link existing user #{existing_user.id} via custom SSO provider #{auth.provider}: no organization membership, verified-domain enrollment, or matching invitation link established trust."
        )

        raise_sso_unauthorized(:existing_user_not_member)
    end
  end

  defp link_by_email_and_log_in(
         conn,
         existing_user,
         auth,
         auth_params,
         invitation,
         sso_organization,
         provider_organization_id,
         return_to
       ) do
    case Accounts.link_oauth_identity_by_email(existing_user, %{
           provider: auth.provider,
           id_in_provider: to_string(auth.uid),
           provider_organization_id: provider_organization_id,
           organization_id: get_in(sso_organization, [Access.key(:id)])
         }) do
      {:ok, _oauth_identity} ->
        # The link may have proven the address and ended the account's
        # earlier credentials, so sign in with the account as it is now, unless
        # its owner claimed it since and that ended the identity.
        case Accounts.get_oauth2_identity(auth.provider, auth.uid, provider_organization_id) do
          {:ok, %{user: user}} ->
            log_in_linked_sso_user(conn, user, invitation, auth_params, sso_organization, return_to)

          {:error, :not_found} ->
            raise_account_changed()
        end

      {:error, :email_changed} ->
        raise_account_changed()

      {:error, :email_not_proven} ->
        refuse_unproven_link(conn, existing_user, auth)

      # The organization released its issuer while the user signed in.
      {:error, :sso_issuer_released} ->
        raise_sso_unauthorized(:expired_session)
    end
  end

  defp raise_account_changed do
    raise UnauthorizedError,
          dgettext("dashboard", "Your account changed while you were signing in. Please try again.")
  end

  defp refuse_unproven_link(conn, existing_user, auth) do
    log(
      :warning,
      "Refused to link existing user #{existing_user.id} via #{auth.provider}: email confirmation is skipped and no provider has proven the account's email."
    )

    conn
    |> put_flash(
      :error,
      dgettext(
        "dashboard_auth",
        "An account with this email already exists. Log in with its email and password instead."
      )
    )
    |> redirect(to: ~p"/users/log_in")
    |> halt()
  end

  defp log_in_linked_sso_user(conn, existing_user, invitation, auth_params, sso_organization, return_to) do
    if invitation &&
         not Accounts.sso_automatically_enrolls?(sso_organization, existing_user) do
      conn
      |> put_session(:user_return_to, ~p"/auth/invitations/#{invitation.token}")
      |> Authentication.log_in_user(
        existing_user,
        Map.merge(auth_params, %{
          post_invitation_return_to: return_to,
          post_invitation_token: invitation.token
        })
      )
    else
      Authentication.log_in_user(conn, existing_user, auth_params)
    end
  end

  # Custom providers let an admin configure arbitrary profile endpoints, and a
  # linked identity signs in to the whole account, so a reported email only
  # identifies an account on a verified domain or one the organization's SCIM
  # provisioning created and nobody has claimed since.
  defp can_link_existing_user?(_user, provider, _organization) when provider not in [:okta, :oauth2], do: true
  defp can_link_existing_user?(_user, _provider, nil), do: false

  defp can_link_existing_user?(user, _provider, %Organization{} = organization) do
    Tuist.SCIM.managed_only_by?(user, organization) ||
      Accounts.sso_identity_linking_allowed?(organization, user.email)
  end

  # A linked identity keeps signing in only while the trust that allowed the
  # link holds, or while the account is a member: an organization that linked
  # an account its SCIM created and then deprovisioned it must not keep
  # signing in once the address's owner claimed the account.
  defp linked_sso_sign_in_allowed?(user, provider, %Organization{} = organization) when provider in [:okta, :oauth2] do
    Accounts.belongs_to_organization?(user, organization) or can_link_existing_user?(user, provider, organization)
  end

  defp linked_sso_sign_in_allowed?(user, provider, organization),
    do: can_link_existing_user?(user, provider, organization)

  # Being signed in proves ownership of the account whatever email the provider
  # reports. Linking still waits for confirmation, since a provider that signs
  # anyone in could otherwise attach itself through a link the user opened, and
  # it needs membership: any organization can invite any address, so a pending
  # invitation would leave the confirmation as the only barrier.
  defp signed_in_sso_link_user(conn, provider, %Organization{} = organization) when provider in [:okta, :oauth2] do
    with %User{} = user <- conn.assigns[:current_user],
         true <- Accounts.belongs_to_organization?(user, organization) do
      user
    else
      _ -> nil
    end
  end

  defp signed_in_sso_link_user(_conn, _provider, _organization), do: nil

  defp confirm_sso_link(conn, user, auth, organization, provider_organization_id, return_to) do
    conn
    |> delete_session(:user_return_to)
    |> put_session(:pending_sso_link, %{
      "user_id" => user.id,
      "organization_id" => organization.id,
      "provider" => to_string(auth.provider),
      "uid" => to_string(auth.uid),
      "provider_organization_id" => provider_organization_id,
      "email" => auth.info.email,
      "return_to" => return_to,
      "issued_at" => System.system_time(:second)
    })
    |> redirect(to: ~p"/auth/sso/link")
    |> halt()
  end

  # Older provider sign-ins may still carry the provider-only `:oauth_return_to`.
  # Only provider sign-ins ever honored it,
  # so it is adopted here, and only when nothing newer was recorded. Cookie
  # sessions have no server-side expiry, so removing this later costs such
  # sessions their pending return path and nothing else.
  defp adopt_legacy_return_to(conn) do
    case get_session(conn, :oauth_return_to) do
      nil ->
        conn

      legacy ->
        conn
        |> delete_session(:oauth_return_to)
        |> put_session(:user_return_to, get_session(conn, :user_return_to) || legacy)
    end
  end

  defp log_in_to_link_sso(conn, provider, organization) do
    conn
    |> put_session(:user_return_to, sso_request_path(provider, organization))
    |> put_flash(
      :info,
      dgettext("dashboard_auth", "Log in to your Tuist account to link it to your organization's single sign-on.")
    )
    |> redirect(to: ~p"/users/log_in")
    |> halt()
  end

  defp sso_request_path(:okta, organization), do: ~p"/users/auth/okta?organization_id=#{organization.id}"
  defp sso_request_path(:oauth2, organization), do: ~p"/users/auth/oauth2?organization_id=#{organization.id}"

  defp pending_invitation_for(_user, nil), do: nil

  defp pending_invitation_for(%{email: email}, %Organization{} = organization) do
    pending_invitation_for_email(email, organization)
  end

  defp pending_invitation_for_email(_email, nil), do: nil

  defp pending_invitation_for_email(email, %Organization{} = organization) do
    case Accounts.get_invitation_by_invitee_email_and_organization(email, organization) do
      nil -> nil
      invitation -> if Accounts.invitation_expired?(invitation), do: nil, else: invitation
    end
  end

  defp new_sso_user_allowed?(provider, _organization, _email, _invitation) when provider not in [:okta, :oauth2], do: true

  defp new_sso_user_allowed?(_provider, %Organization{} = organization, email, invitation) do
    Accounts.sso_new_user_enrollment_allowed?(organization, email, not is_nil(invitation))
  end

  defp new_sso_user_allowed?(_provider, nil, _email, _invitation), do: false

  defp new_sso_user_rejection_reason(%Organization{} = organization, email) do
    if Accounts.sso_identity_linking_allowed?(organization, email) do
      :automatic_enrollment_not_allowed
    else
      :login_domain_verification_required
    end
  end

  defp new_sso_user_rejection_reason(nil, _email), do: :automatic_enrollment_not_allowed

  defp invitation_token_for_signup(nil, _organization, _email), do: nil

  defp invitation_token_for_signup(invitation, %Organization{} = organization, email) do
    if Accounts.sso_automatic_enrollment_allowed?(organization, email) do
      nil
    else
      invitation.token
    end
  end

  defp invitation_token_for_signup(_invitation, nil, _email), do: nil

  defp maybe_put_post_invitation_context(conn, return_to, user_id, invitation_token)
       when is_binary(return_to) and is_integer(user_id) and is_binary(invitation_token) do
    conn
    |> put_session(:post_invitation_return_to, return_to)
    |> put_session(:post_invitation_user_id, user_id)
    |> put_session(:post_invitation_token, invitation_token)
  end

  defp maybe_put_post_invitation_context(conn, _return_to, _user_id, _invitation_token), do: conn

  def authenticate_cli_deprecated(conn, params) do
    conn
    |> redirect(to: ~p"/auth/device_codes/#{params["device_code"]}?type=cli")
    |> halt()
  end

  # Opening the link only shows the code; approval needs the CSRF-protected
  # POST below, so a link sent to a signed-in user cannot approve a code that
  # someone else chose.
  def authenticate_device_code(conn, %{"device_code" => code} = params) do
    device_code = Accounts.get_device_code(code) || Accounts.create_device_code(code)

    # Codes from the standard device flow are approved by typing their user
    # code at /auth/device, never through this link.
    if device_code.authenticated or not is_nil(device_code.user_code) or Accounts.device_code_expired?(device_code) do
      render_device_code_unavailable(conn)
    else
      conn
      |> put_view(TuistWeb.DeviceCodeHTML)
      |> render(:confirm,
        device_code: code,
        type: device_code_type(params),
        email: conn.assigns.current_user.email,
        head_title: dgettext("dashboard_auth", "Sign in to Tuist")
      )
    end
  end

  def confirm_device_code(conn, %{"device_code" => code} = params) do
    case Accounts.authenticate_device_code(
           code,
           conn.assigns.current_user,
           conn.assigns[:current_user_session],
           RemoteIp.get(conn)
         ) do
      {:ok, device_code} ->
        log_device_code_approval(conn, device_code)

        conn
        |> redirect(to: ~p"/auth/device_codes/#{code}/success?type=#{device_code_type(params)}")
        |> halt()

      {:error, :not_pending} ->
        render_device_code_unavailable(conn)

      # A password change or reset ended this browser's session after the page loaded.
      {:error, :credentials_revoked} ->
        Authentication.log_out_user(conn, return_to: ~p"/auth/device_codes/#{code}?type=#{device_code_type(params)}")
    end
  end

  def confirm_user_code(conn, params) do
    user = conn.assigns.current_user

    case Accounts.approve_device_code_by_user_code(params["user_code"], user, conn.assigns[:current_user_session]) do
      {:ok, device_code} ->
        log_device_code_approval(conn, device_code)

        conn
        |> redirect(to: ~p"/auth/device/success?type=cli")
        |> halt()

      {:error, :not_pending} ->
        conn
        |> put_flash(
          :error,
          dgettext("dashboard_auth", "That code is incorrect or has expired. Check it and try again.")
        )
        |> redirect(to: ~p"/auth/device")

      {:error, :rate_limited} ->
        conn
        |> put_flash(:error, dgettext("dashboard_auth", "Too many attempts. Wait a few minutes and try again."))
        |> redirect(to: ~p"/auth/device")

      # A password change or reset ended this browser's session after the page loaded.
      {:error, :credentials_revoked} ->
        Authentication.log_out_user(conn, return_to: ~p"/auth/device")
    end
  end

  # An approval hands the code's poll the user's credentials, so it is logged
  # with both ends: who started the code (the standard flow only) and the
  # browser that approved it.
  defp log_device_code_approval(conn, device_code) do
    Logger.info(
      "Device code approved: user_id=#{device_code.user_id} device_code_id=#{device_code.id} " <>
        "requester_ip=#{device_code.requester_ip} requester_user_agent=#{inspect(device_code.requester_user_agent)} " <>
        "approver_ip=#{RemoteIp.get(conn)}"
    )
  end

  defp device_code_type(%{"type" => type}) when type in ["cli", "app"], do: type
  defp device_code_type(_params), do: "cli"

  defp render_device_code_unavailable(conn) do
    conn
    |> put_status(:gone)
    |> put_view(TuistWeb.DeviceCodeHTML)
    |> render(:unavailable, head_title: dgettext("dashboard_auth", "Sign-in link expired"))
  end

  def complete_signup(conn, %{"token" => token}) do
    case Phoenix.Token.verify(TuistWeb.Endpoint, "signup_completion", token, max_age: 300) do
      {:ok, %{user_id: user_id, oauth_return_url: oauth_return_url}} ->
        complete_signup_for_user(conn, user_id, oauth_return_url)

      {:error, _reason} ->
        redirect(conn, to: ~p"/users/log_in")
    end
  end

  def complete_signup(conn, _params) do
    redirect(conn, to: ~p"/users/log_in")
  end

  defp complete_signup_for_user(conn, user_id, oauth_return_url) do
    case Accounts.get_user_by_id(user_id) do
      nil -> redirect(conn, to: ~p"/users/log_in")
      user -> log_in_completed_signup(conn, user, oauth_return_url)
    end
  end

  defp log_in_completed_signup(conn, user, oauth_return_url) do
    pending = get_session(conn, :pending_oauth_signup)
    auth_method = if pending, do: String.to_existing_atom(pending["provider"]), else: :password

    invitation_return_to = pending_invitation_return_to(pending)
    prior_return_to = oauth_return_url || get_session(conn, :user_return_to)

    return_to =
      invitation_return_to ||
        prior_return_to ||
        if user |> Accounts.get_user_organization_accounts() |> Enum.empty?(), do: ~p"/organizations/new"

    conn
    |> delete_session(:pending_oauth_signup)
    |> put_session(:user_return_to, return_to)
    |> Authentication.log_in_user(user, %{
      "remember_me" => if(pending, do: "true", else: "false"),
      auth_method: auth_method,
      provider_organization_id: get_in(pending, ["provider_organization_id"]),
      sso_organization_id: get_in(pending, ["sso_organization_id"]),
      post_invitation_return_to: if(invitation_return_to, do: prior_return_to),
      post_invitation_token: if(invitation_return_to, do: pending["invitation_token"])
    })
  end

  defp pending_invitation_return_to(%{"invitation_token" => token}) when is_binary(token) do
    ~p"/auth/invitations/#{token}"
  end

  defp pending_invitation_return_to(_pending), do: nil

  def cancel_pending_signup(conn, _params) do
    conn
    |> delete_session(:pending_oauth_signup)
    |> put_flash(
      :error,
      dgettext(
        "dashboard_auth",
        "An account with this email already exists. Please log in instead."
      )
    )
    |> redirect(to: ~p"/users/log_in")
  end

  defp oauth_failure_message(%Ueberauth.Failure{errors: errors}) do
    case errors do
      [%Error{message_key: "access_denied"} | _] ->
        dgettext(
          "dashboard",
          "Your identity provider denied access. Please ask your organization admin to assign you to the Tuist application."
        )

      [%Error{message: message} | _] when is_binary(message) and message != "" ->
        message

      _ ->
        dgettext(
          "dashboard",
          "Authentication with the identity provider failed. Please try again."
        )
    end
  end

  defp sso_auth(conn, organization, config, route_provider) do
    with :ok <- validate_sso_urls(config),
         {:ok, token_body} <- exchange_sso_token(organization, config, conn.params["code"], route_provider),
         {:ok, userinfo} <- SSOClient.fetch_userinfo(config.user_info_url, token_body["access_token"]),
         {:ok, uid, email} <- validate_sso_userinfo(userinfo) do
      {:ok, build_sso_auth(token_body, userinfo, uid, email, organization.sso_provider, config.provider_organization_id)}
    else
      {:error, reason} -> {:error, reason}
      error -> {:error, error}
    end
  end

  # An organization that switched to `private_key_jwt` keeps its old secret
  # until its provider first accepts Tuist's key. Until then a rejected key falls
  # back to the secret, so saving before registering the key locks nobody out.
  # A failed client authentication does not redeem the code (RFC 6749 §5.2), so
  # the retry can still use it.
  defp exchange_sso_token(organization, config, code, route_provider) do
    exchange = &SSOClient.exchange_token(config.token_url, code, sso_callback_url(route_provider), config.client_id, &1)

    case {exchange.(config.client_authentication), config.fallback_client_secret} do
      {{:ok, token_body}, fallback_client_secret} ->
        if fallback_client_secret, do: Accounts.delete_oauth2_client_secret_after_key_sign_in(organization)
        {:ok, token_body}

      {{:error, reason}, fallback_client_secret} when is_binary(fallback_client_secret) ->
        log(
          :warning,
          "SSO token exchange with Tuist's key failed for organization #{organization.id} " <>
            "(#{sso_token_error_summary(reason)}); falling back to its stored client secret"
        )

        exchange.({:client_secret_basic, fallback_client_secret})

      {error, _} ->
        error
    end
  end

  defp sso_token_error_summary({:token_exchange_failed, status, _body}), do: "HTTP #{status}"
  defp sso_token_error_summary(reason), do: inspect(reason)

  # The IdP can redirect back to our callback without a `code` (RFC 6749 §4.1.2.1):
  # the user can deny consent, the IdP can refuse the request, the request can
  # expire, etc. In all those cases the IdP sends `?error=...&error_description=...`
  # and we must surface a clean 401 instead of trying to exchange a missing code.
  defp validate_sso_callback_params!(%{"error" => error} = params) when is_binary(error) and error != "" do
    description = params["error_description"]

    log(
      :warning,
      "SSO provider returned error during callback: #{error}" <>
        if(is_binary(description) and description != "", do: " — #{description}", else: "")
    )

    raise_sso_unauthorized({:provider_returned_error, error})
  end

  defp validate_sso_callback_params!(%{"code" => code}) when is_binary(code) and code != "" do
    :ok
  end

  defp validate_sso_callback_params!(_params) do
    log(:warning, "SSO callback request is missing both `code` and `error` parameters")
    raise_sso_unauthorized(:missing_authorization_code)
  end

  defp validate_sso_urls(config) do
    urls =
      Enum.filter(
        [config.site, config.authorize_url, config.token_url, config.user_info_url],
        &String.starts_with?(&1, "http")
      )

    if Enum.all?(urls, &Tuist.URL.sso_url?/1) do
      :ok
    else
      {:error, :unsafe_sso_url}
    end
  end

  defp validate_sso_userinfo(userinfo) do
    uid = userinfo["sub"] || userinfo["id"] || userinfo["email"]
    email = userinfo["email"]

    cond do
      is_nil(uid) or uid == "" ->
        {:error, :missing_user_identifier}

      is_nil(email) or email == "" ->
        {:error, :missing_email}

      true ->
        {:ok, uid, email}
    end
  end

  defp build_sso_auth(token, userinfo, uid, email, sso_provider, provider_organization_id) do
    name = userinfo["name"] || userinfo["preferred_username"] || userinfo["email"] || userinfo["sub"]

    %Auth{
      provider: sso_provider,
      strategy: Ueberauth.Strategy.OAuth2,
      uid: uid,
      info: %Info{
        name: name,
        first_name: userinfo["given_name"],
        last_name: userinfo["family_name"],
        nickname: userinfo["preferred_username"],
        email: email
      },
      credentials: %Credentials{
        token: token["access_token"],
        refresh_token: token["refresh_token"],
        expires_at: compute_expires_at(token["expires_in"]),
        token_type: token["token_type"],
        expires: not is_nil(token["expires_in"]),
        scopes: String.split(token["scope"] || "", " ", trim: true)
      },
      extra: %Extra{
        raw_info: %{
          token: token,
          user: userinfo,
          provider_organization_id: provider_organization_id
        }
      }
    }
  end

  defp compute_expires_at(nil), do: nil
  defp compute_expires_at(expires_in) when is_integer(expires_in), do: System.system_time(:second) + expires_in

  defp compute_expires_at(expires_in) when is_binary(expires_in) do
    case Integer.parse(expires_in) do
      {seconds, _} -> System.system_time(:second) + seconds
      :error -> nil
    end
  end

  defp raise_sso_unauthorized(reason) do
    raise UnauthorizedError, sso_unauthorized_message(reason)
  end

  defp sso_unauthorized_message(:missing_organization_id) do
    dgettext(
      "dashboard",
      "The SSO request is missing an organization identifier. Please start the sign-in flow again from the login page."
    )
  end

  defp sso_unauthorized_message(:organization_not_found) do
    dgettext(
      "dashboard",
      "We couldn't find the organization for this SSO request. Please verify that you are using the correct SSO link."
    )
  end

  defp sso_unauthorized_message(:sso_not_configured) do
    dgettext(
      "dashboard",
      "SSO is not fully configured for this organization. Ask an organization admin to review the SSO settings."
    )
  end

  defp sso_unauthorized_message(:expired_session) do
    dgettext(
      "dashboard",
      "Your SSO session has expired. Please restart the sign-in flow from the login page."
    )
  end

  defp sso_unauthorized_message(:state_mismatch) do
    dgettext(
      "dashboard",
      "The SSO response could not be validated because the request state did not match. Please try again."
    )
  end

  defp sso_unauthorized_message({:provider_returned_error, "access_denied"}) do
    dgettext(
      "dashboard",
      "Your identity provider denied access. Please ask your organization admin to assign you to the Tuist application."
    )
  end

  defp sso_unauthorized_message({:provider_returned_error, _error}) do
    dgettext(
      "dashboard",
      "Your identity provider returned an authentication error. Please try again or contact your organization admin."
    )
  end

  defp sso_unauthorized_message(:missing_authorization_code) do
    dgettext(
      "dashboard",
      "The SSO provider callback is missing an authorization code. Please restart the sign-in flow."
    )
  end

  defp sso_unauthorized_message(:unsafe_sso_url) do
    dgettext(
      "dashboard",
      "The configured SSO endpoints are invalid. Ask your organization admin to review the SSO settings."
    )
  end

  defp sso_unauthorized_message({:token_exchange_failed, _status, _body}) do
    dgettext(
      "dashboard",
      "Tuist couldn't exchange the authorization code with your identity provider. Ask your organization admin to verify the SSO credentials and callback URL."
    )
  end

  defp sso_unauthorized_message({:userinfo_request_failed, _status, _body}) do
    dgettext(
      "dashboard",
      "Tuist couldn't fetch your profile from your identity provider. Ask your organization admin to verify the user info endpoint and configured scopes."
    )
  end

  defp sso_unauthorized_message(:invalid_grant) do
    dgettext(
      "dashboard",
      "The SSO authorization code is invalid or expired. Please restart the sign-in flow."
    )
  end

  defp sso_unauthorized_message(:missing_user_identifier) do
    dgettext(
      "dashboard",
      "Your identity provider response is missing a stable user identifier. Ask your organization admin to review the user info claims."
    )
  end

  defp sso_unauthorized_message(:missing_email) do
    dgettext(
      "dashboard",
      "Your identity provider response is missing an email address. Ask your organization admin to include the email claim."
    )
  end

  defp sso_unauthorized_message(:existing_user_not_member) do
    dgettext(
      "dashboard",
      "Your Tuist account already exists, but it isn't a member of this organization. Ask an organization admin to add you, then sign in with SSO again."
    )
  end

  defp sso_unauthorized_message(:automatic_enrollment_not_allowed) do
    dgettext(
      "dashboard",
      "Your organization does not allow automatic enrollment for this email domain. Ask an organization admin to invite you."
    )
  end

  defp sso_unauthorized_message(:login_domain_verification_required) do
    dgettext(
      "dashboard",
      "Your organization hasn't verified a login email domain that matches your email, so single sign-on can't create a Tuist account for you. If you were invited, sign up with the invited email address, accept the invitation, and then sign in with single sign-on to link your account."
    )
  end

  defp sso_unauthorized_message(:sso_request_failed) do
    dgettext(
      "dashboard",
      "We couldn't start the SSO flow for this organization. Please verify the SSO configuration and try again."
    )
  end

  defp sso_unauthorized_message(:sso_callback_failed) do
    dgettext(
      "dashboard",
      "We couldn't complete the SSO callback for this request. Please try again."
    )
  end

  defp sso_unauthorized_message(_reason) do
    dgettext(
      "dashboard",
      "Failed to authenticate with the SSO provider. Please try again."
    )
  end

  defp sso_callback_url(:okta), do: TuistWeb.Endpoint.url() <> ~p"/users/auth/okta/callback"
  defp sso_callback_url(:oauth2), do: TuistWeb.Endpoint.url() <> ~p"/users/auth/oauth2/callback"

  defp maybe_put_login_hint(params, login_hint) when is_binary(login_hint) and login_hint != "" do
    Map.put(params, :login_hint, login_hint)
  end

  defp maybe_put_login_hint(params, _login_hint), do: params
end
