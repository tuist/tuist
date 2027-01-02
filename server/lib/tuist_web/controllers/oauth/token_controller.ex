defmodule TuistWeb.Oauth.TokenController do
  @behaviour Boruta.Oauth.RevokeApplication
  @behaviour Boruta.Oauth.TokenApplication

  use TuistWeb, :controller

  alias Boruta.AccessTokensAdapter
  alias Boruta.Oauth.Authorization
  alias Boruta.Oauth.Error
  alias Boruta.Oauth.RefreshTokenRequest
  alias Boruta.Oauth.Request
  alias Boruta.Oauth.RevokeApplication
  alias Boruta.Oauth.RevokeRequest
  alias Boruta.Oauth.Token
  alias Boruta.Oauth.TokenApplication
  alias Boruta.Oauth.TokenResponse
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Authentication.PersonalGrant
  alias Tuist.Authentication.RefreshReplays
  alias Tuist.Environment
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.TokenGenerator
  alias TuistWeb.Headers

  require Logger

  defmodule CapturedTokenResponse do
    @moduledoc false
    @behaviour TokenApplication

    @impl TokenApplication
    def token_success(_conn, %TokenResponse{} = response), do: {:ok, token_data(response)}

    @impl TokenApplication
    def token_error(_conn, error), do: {:error, error}

    def token_data(%TokenResponse{} = response) do
      %{
        token_type: response.token_type,
        access_token: response.access_token,
        expires_in: response.expires_in,
        refresh_token: response.refresh_token,
        id_token: response.id_token
      }
      |> Enum.filter(fn {_key, value} -> value != nil end)
      |> Map.new()
    end
  end

  plug TuistWeb.Plugs.OAuthRequestObjectPlug when action == :token

  @jwt_bearer_grant "urn:ietf:params:oauth:grant-type:jwt-bearer"
  @claim_grant "urn:workos:agent-auth:grant-type:claim"

  def oauth_module, do: Application.get_env(:tuist, :oauth_module, Boruta.Oauth)

  # A Workload Authorization Grant, marked by its `typ` header, comes from an
  # agent platform an account trusts. Errors say who has to act (WAG section 7).
  def token(%Plug.Conn{} = conn, %{"grant_type" => @jwt_bearer_grant, "assertion" => assertion} = params)
      when is_binary(assertion) do
    if Accounts.workload_authorization_grant?(assertion) do
      workload_authorization_grant(conn, assertion, params)
    else
      protocol_agent_assertion(conn, assertion, params)
    end
  end

  def token(%Plug.Conn{} = conn, %{"grant_type" => @jwt_bearer_grant}) do
    oauth_error(conn, "invalid_request", "assertion is required.")
  end

  def token(%Plug.Conn{} = conn, %{"grant_type" => @claim_grant, "claim_token" => claim_token}) do
    case Accounts.poll_protocol_agent_claim(claim_token, Environment.app_url(route_type: :app)) do
      {:ok, response} ->
        oauth_json(conn, response)

      {:error, :authorization_pending} ->
        oauth_error(conn, "authorization_pending", "The user has not completed the claim ceremony.")

      {:error, :slow_down} ->
        oauth_error(conn, "slow_down", "The claim endpoint is being polled too quickly.")

      {:error, :signer_unavailable} ->
        issuance_paused(conn)

      {:error, _reason} ->
        oauth_error(conn, "expired_token", "The claim token or user-code window has expired.")
    end
  end

  def token(%Plug.Conn{} = conn, %{"grant_type" => @claim_grant}) do
    oauth_error(conn, "invalid_request", "claim_token is required.")
  end

  # A client whose refresh response was lost retries with the refresh token it
  # already spent. Within the replay window it gets the first response back
  # instead of `invalid_grant`, but only when it presents the same client
  # credentials and scope as the exchange that spent the token.
  def token(%Plug.Conn{} = conn, %{"grant_type" => "refresh_token"}) do
    case Request.token_request(conn) do
      {:ok, %RefreshTokenRequest{refresh_token: refresh_token} = request}
      when is_binary(refresh_token) and refresh_token != "" ->
        case refresh(conn, request) do
          {:ok, token_data} ->
            oauth_json(conn, token_data)

          {:error, %Error{} = error} ->
            token_error(conn, error)

          {:error, :invalid_refresh_token} ->
            oauth_error(conn, "invalid_grant", "The refresh token is no longer valid.")

          :sso_required ->
            # `invalid_grant` makes clients sign in again through the browser,
            # where the organization's SSO applies.
            oauth_error(
              conn,
              "invalid_grant",
              "Your organization requires single sign-on. Sign in again through your identity provider."
            )
        end

      _ ->
        exchange_token(conn, __MODULE__)
    end
  catch
    :client_update_required -> update_required(conn)
    :personal_issuance_disabled -> issuance_paused(conn)
  end

  def token(%Plug.Conn{} = conn, _params) do
    exchange_token(conn, __MODULE__)
  catch
    :client_update_required -> update_required(conn)
    :personal_issuance_disabled -> issuance_paused(conn)
  end

  defp exchange_token(conn, application) do
    TokenGenerator.exchange(Headers.personal_identity?(conn), fn -> oauth_module().token(conn, application) end)
  end

  defp refresh(conn, request) do
    exchange = fn ->
      with {:ok, user} <- check_refresh(request.refresh_token, request.client_id) do
        exchange_refresh(conn, user)
      end
    end

    case RefreshReplays.exchange("oauth", request.refresh_token, refresh_credential(request), exchange) do
      {:replay, tokens} ->
        # The spent token may have expired. Recheck ownership, revocation and SSO
        # on the live replacement bound to this client and scope instead.
        with {:ok, _user} <- check_refresh(tokens["refresh_token"], request.client_id) do
          require_personal_client(conn, request.client_id, tokens)
          {:ok, tokens}
        end

      result ->
        result
    end
  end

  # A linked personal grant can rotate back to a legacy pair. Hold the
  # owner lock from Boruta's account reload through the replacement insert
  # so detachment either sees that pair or precedes the reload.
  defp exchange_refresh(conn, user) do
    case Accounts.issue_user_credential(user, fn -> exchange_token(conn, CapturedTokenResponse) end) do
      {:error, :credentials_revoked} -> {:error, :invalid_refresh_token}
      result -> result
    end
  end

  defp require_personal_client(conn, client_id, tokens) do
    with false <- Headers.personal_identity?(conn),
         %{claims: %{"type" => "personal"} = claims} <- Tuist.Guardian.peek(tokens["access_token"]),
         false <- Clients.dynamic_mcp_grant?(client_id, claims["scopes"]) do
      throw(:client_update_required)
    end
  end

  defp update_required(conn), do: oauth_error(conn, "invalid_request", "Update your client to continue signing in.")

  defp issuance_paused(conn) do
    conn |> put_status(:service_unavailable) |> json(%{error: "temporarily_unavailable"})
  end

  # The tokens act for the user in every account, so they are renewed only
  # while their SSO claims (see `Tuist.OAuth.TokenGenerator`), the user's
  # linked identities, or the grace period still satisfy the user's
  # SSO-enforcing organizations. See `Accounts.refresh_sso_claims/2`.
  # Older JWTs may omit the issuer. Boruta's resource owner is a user ID;
  # Guardian's legacy subject is an account ID, never a fallback user ID.
  defp check_refresh(refresh_token, client_id) do
    case PersonalGrant.read(refresh_token, "refresh_token") do
      :legacy -> check_legacy_refresh(refresh_token, client_id)
      {:ok, %{subject: %{client_id: ^client_id, issued_by: user}, claims: claims}} -> check_sso(user, claims)
      _ -> {:error, :invalid_refresh_token}
    end
  end

  defp check_legacy_refresh(refresh_token, client_id) do
    with {:ok, %{"type" => "account", "typ" => "refresh_token", "sub" => account_id} = claims} <-
           Tuist.Guardian.decode_and_verify(refresh_token),
         %Token{sub: sub, client: %{id: ^client_id}} when is_binary(sub) <-
           AccessTokensAdapter.get_by(refresh_token: refresh_token),
         {id, ""} <- Integer.parse(sub),
         %User{active: true, disabled_at: nil, account: %{user_id: ^id} = account} = user <- Accounts.get_user_by_id(id),
         true <- account_id == to_string(account.id),
         true <-
           Map.get(claims, "user_id", id) in [id, to_string(id)] and Map.get(claims, "client_id", client_id) == client_id,
         false <- Accounts.credentials_revoked?(user, claims) or Accounts.credentials_revoked?(account, claims) do
      check_sso(user, claims)
    else
      _ -> {:error, :invalid_refresh_token}
    end
  end

  defp check_sso(user, claims) do
    case Accounts.refresh_sso_claims(user, claims) do
      {:ok, _} -> {:ok, user}
      {:error, :sso_required} -> :sso_required
    end
  end

  defp refresh_credential(%RefreshTokenRequest{} = request) do
    client_authentication = request.client_authentication || %{}

    Enum.map_join(
      [request.client_id, client_authentication[:type], client_authentication[:value], request.scope],
      <<0>>,
      &to_string/1
    )
  end

  defp protocol_agent_assertion(conn, assertion, params) do
    case Accounts.exchange_protocol_agent_assertion(
           assertion,
           Environment.app_url(route_type: :app),
           Map.get(params, "resource")
         ) do
      {:ok, response} -> oauth_json(conn, response)
      {:error, :signer_unavailable} -> issuance_paused(conn)
      {:error, :invalid_target} -> oauth_error(conn, "invalid_target", "The requested resource is not supported.")
      {:error, _reason} -> oauth_error(conn, "invalid_grant", "The identity assertion is invalid or expired.")
    end
  end

  defp workload_authorization_grant(conn, assertion, params) do
    tenant = Accounts.workload_authorization_grant_tenant(assertion)
    rate_limit_workload_authorization_grant!(conn, tenant)

    case Accounts.exchange_workload_authorization_grant(assertion, params["resource"], params["scope"]) do
      {:ok, response} ->
        oauth_json(conn, response)

      {:error, reason} ->
        log_refused_workload_authorization_grant(assertion, reason)
        workload_authorization_grant_error(conn, reason)
    end
  end

  # Refused exchanges are logged with the grant's unverified identifiers so an
  # operator can see who tried; the grant itself is never logged.
  defp log_refused_workload_authorization_grant(assertion, reason) do
    hints = Accounts.workload_authorization_grant_hints(assertion)

    Logger.warning("Refused a workload authorization grant: #{reason}",
      wag_outcome: to_string(reason),
      wag_issuer: hints["iss"],
      wag_subject: hints["sub"],
      wag_tenant: hints["aud_tenant"],
      wag_jti: hints["jti"]
    )
  end

  defp workload_authorization_grant_error(conn, reason) do
    case reason do
      :invalid_target ->
        oauth_error(
          conn,
          "invalid_target",
          "Workload authorization grants are only accepted for the MCP server at resource=#{Accounts.workload_authorization_grant_mcp_resource()}."
        )

      :invalid_scope ->
        oauth_error(conn, "invalid_scope", "Workload authorization grants can only receive the mcp scope.")

      # Depends only on the grant's own shape, so it reveals nothing.
      :missing_tenant ->
        oauth_error(
          conn,
          "invalid_grant",
          "The grant has no valid aud_tenant. Set aud_tenant on the agent platform's credential to the Tuist account handle.",
          workload_policy_error_uri()
        )

      :replay_detected ->
        oauth_error(conn, "invalid_grant", "This grant was already exchanged. The agent platform must sign a new grant.")

      # Customers of a shared issuer choose aud_tenant even on signed grants.
      # A policy mismatch must look the same as a missing policy.
      _reason ->
        oauth_error(
          conn,
          "invalid_grant",
          "The grant is invalid or expired, or no trust policy admits this agent. " <>
            "Check aud_tenant and the account's AI agent platform trust policies.",
          workload_policy_error_uri()
        )
    end
  end

  # The exchange is unauthenticated and verifying a grant can query the
  # database and fetch keys. Each caller address gets a budget per named
  # account, so agents of different accounts on a platform's shared egress
  # addresses don't exhaust each other's, and an overall budget, since the
  # named account is unverified and rotating it would otherwise lift the limit.
  defp rate_limit_workload_authorization_grant!(conn, tenant) do
    address = TuistWeb.RemoteIp.get(conn)

    if Environment.tuist_hosted?() and
         (rate_limited?("oauth2:wag:#{address}", 1_200) or rate_limited?("oauth2:wag:#{address}:#{tenant}", 300)) do
      raise TuistWeb.Errors.TooManyRequestsError,
        message: "Too many workload authorization grants. Please try again later."
    end
  end

  defp rate_limited?(key, limit) do
    match?(
      {:deny, _limit},
      TuistWeb.RateLimit.hit(key, limit: limit, window: to_timeout(minute: 1), failure_policy: :local)
    )
  end

  defp workload_policy_error_uri,
    do: "https://tuist.dev/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants"

  # Protocol agent credentials are public-client tokens with no client secret to
  # present, so they are revoked directly. Anything else is an authorization
  # server token backed by Boruta, which runs its own client checks.
  def revoke(%Plug.Conn{} = conn, %{"token" => token}) when is_binary(token) and token != "" do
    case Accounts.revoke_protocol_agent_access_token(token) do
      :ok -> revoke_success(conn)
      :not_found -> revoke_issued_token(conn, token)
    end
  end

  def revoke(%Plug.Conn{} = conn, _params) do
    oauth_error(conn, "invalid_request", "token is required.")
  end

  # Boruta authenticates the client but revokes a token issued to any client
  # (EEF-CVE-2026-49758, unfixed upstream). RFC 7009 2.1 limits revocation to
  # the issuing client, so an authenticated client presenting another client's
  # token gets the answer for an unknown token (2.2) and the token stays valid.
  defp revoke_issued_token(conn, token) do
    with {:ok, %RevokeRequest{client_id: client_id} = request} <- Request.revoke_request(conn),
         %Token{client: %{id: owner_id}} when owner_id != client_id <- issued_token(token) do
      case Authorization.Client.authorize(id: client_id, source: request.client_authentication, grant_type: "revoke") do
        {:ok, _client} -> revoke_success(conn)
        {:error, %Error{} = error} -> revoke_error(conn, error)
      end
    else
      _ -> oauth_module().revoke(conn, __MODULE__)
    end
  end

  defp issued_token(token) do
    AccessTokensAdapter.get_by(value: token) || AccessTokensAdapter.get_by(refresh_token: token)
  end

  @impl TokenApplication
  def token_success(conn, %TokenResponse{} = response) do
    oauth_json(conn, CapturedTokenResponse.token_data(response))
  end

  @impl RevokeApplication
  def revoke_success(%Plug.Conn{} = conn) do
    conn
    |> put_resp_header("pragma", "no-cache")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(:ok, "")
  end

  @impl RevokeApplication
  def revoke_error(conn, %Error{status: status, error: error, error_description: error_description}) do
    conn
    |> put_resp_header("pragma", "no-cache")
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> json(%{error: error, error_description: error_description})
  end

  @impl TokenApplication
  def token_error(conn, %Error{status: status, error: error, error_description: error_description}) do
    conn
    |> put_status(status)
    |> json(%{
      error: error,
      error_description: error_description
    })
  end

  defp oauth_json(conn, response) do
    conn
    |> put_resp_header("pragma", "no-cache")
    |> put_resp_header("cache-control", "no-store")
    |> json(response)
  end

  defp oauth_error(conn, error, description, error_uri \\ nil) do
    body = %{error: error, error_description: description}

    conn
    |> put_resp_header("pragma", "no-cache")
    |> put_resp_header("cache-control", "no-store")
    |> put_status(:bad_request)
    |> json(if(error_uri, do: Map.put(body, :error_uri, error_uri), else: body))
  end
end
