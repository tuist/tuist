defmodule Tuist.OAuth.TokenGenerator do
  @moduledoc """
  Custom token generator for Boruta that uses Guardian to generate JWT tokens.

  OAuth tokens are generated as scoped AuthenticatedAccount JWTs with
  all_projects access. The scopes from the OAuth grant determine what
  operations the token can perform. A `user_id` claim is included so
  that cross-organization project listing can resolve the originating user.
  A `client_id` claim lets persistent event subscriptions recheck the grant.
  An `sso` claim records the single sign-on the authorizing browser session
  proved, so refreshing the tokens can check the user's SSO-enforcing
  organizations again, and an `sso_grace_until` claim the end of the grace
  period tokens without that proof refresh in (see
  `Tuist.Accounts.refresh_sso_claims/2`).
  """

  @behaviour Boruta.Oauth.TokenGenerator

  alias Boruta.Ecto.Token
  alias Boruta.Oauth.ResourceOwner
  alias Boruta.Oauth.TokenGenerator
  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication.PersonalGrant
  alias Tuist.Cache
  alias Tuist.Environment
  alias Tuist.OAuth.Clients
  alias Tuist.Repo

  # Boruta invokes the generator synchronously, without passing the connection.
  # Scope negotiation to this exchange, never to the shared OAuth client.
  def exchange(personal?, fun) do
    previous = Process.put(__MODULE__, personal?)

    try do
      fun.()
    after
      if is_nil(previous), do: Process.delete(__MODULE__), else: Process.put(__MODULE__, previous)
    end
  end

  @impl TokenGenerator
  def generate(token_type, %Token{sub: sub, client_id: client_id, scope: scope} = token) do
    generate_user_token(token_type, sub, client_id, scope, token)
  end

  # Boruta generates an authorization code with the resource owner the
  # authorize request passed, the tokens exchanged for a code with that code
  # as `previous_code`, and refreshed tokens with the access token they replace
  # as `previous_token`. The previous values come from Boruta's own token
  # store, which holds only tokens this module generated, so their claims are
  # read without verifying again (the access token may have expired).
  defp grant_claims(token, user) do
    previous = previous_claims(token.previous_token || token.previous_code)
    proof = sso_claims(token, user, previous)

    # Rotation never advances the sign-in time past a credential revocation.
    case previous do
      %{"auth_time" => time} -> Map.put(proof, "auth_time", time)
      %{"iat" => time} -> Map.put(proof, "auth_time", time)
      _ -> proof
    end
  end

  defp sso_claims(%Token{resource_owner: %ResourceOwner{extra_claims: %{"sso" => sso}}}, _user, _claims),
    do: %{"sso" => sso}

  # `TuistWeb.Oauth.TokenController` refuses refreshes that
  # `Accounts.refresh_sso_claims/2` refuses before Boruta gets here. Should
  # the grace period end in between, the claims carry over unchanged so the
  # next refresh is refused rather than granted a new period.
  defp sso_claims(%Token{previous_token: previous}, user, claims) when is_binary(previous) do
    case Accounts.refresh_sso_claims(user, claims) do
      {:ok, sso_claims} -> sso_claims
      {:error, :sso_required} -> Map.take(claims, ["sso", "sso_grace_until"])
    end
  end

  defp sso_claims(_token, _user, claims), do: Map.take(claims, ["sso"])

  defp previous_claims(nil), do: %{}

  defp previous_claims(previous) do
    case Tuist.Guardian.peek(previous) do
      %{claims: claims} when is_map(claims) -> claims
      _ -> %{}
    end
  end

  @default_user_scopes [
    "account:cache:read",
    "account:cache:write",
    "project:admin:read",
    "project:cache:read",
    "project:cache:write",
    "project:previews:read",
    "project:previews:write",
    "project:bundles:read",
    "project:bundles:write",
    "project:tests:read",
    "project:tests:write",
    "project:builds:read",
    "project:builds:write",
    "project:runs:read",
    "project:runs:write"
  ]

  # Clients limited to the scopes they were granted (`authorize_scope`, the
  # Luft server) never get the defaults: a blank scope on any grant,
  # including a refresh, means no scopes, not every project.
  def grant_scopes(scope, %{authorize_scope: true}, _client_id), do: String.split(scope || "", " ", trim: true)

  def grant_scopes(scope, _client, client_id) do
    if Clients.first_party?(client_id), do: parse_scopes(scope), else: third_party_scopes(scope)
  end

  # Anyone can register a client, so one that names no scope gets the `mcp`
  # preset, not the write-capable defaults the first-party apps rely on. That
  # also covers grants issued before `TuistWeb.Oauth.AuthorizeController`
  # started recording `mcp` for them, so refreshing those can't keep the
  # defaults.
  defp third_party_scopes(scope) do
    case String.split(scope || "", " ", trim: true) do
      [] -> [AccountToken.mcp_scope()]
      scopes -> scopes
    end
  end

  defp parse_scopes(nil), do: @default_user_scopes
  defp parse_scopes(""), do: @default_user_scopes
  # Luft asked for `threads` before it became a first-party client; those
  # sessions keep their default access until they sign in again.
  defp parse_scopes("threads"), do: @default_user_scopes

  defp parse_scopes(scope), do: String.split(scope, " ", trim: true)

  defp parse_user_id(sub) when is_binary(sub), do: Integer.parse(sub)
  defp parse_user_id(_sub), do: :error

  defp ttl_for(:access_token, client), do: client.access_token_ttl
  defp ttl_for(:refresh_token, client), do: client.refresh_token_ttl

  defp generate_user_token(token_type, sub, client_id, scope, token) do
    with {user_id, ""} <- parse_user_id(sub),
         user when not is_nil(user) <- User |> Repo.get(user_id) |> Repo.preload(:account),
         client when not is_nil(client) <- Clients.get_client(client_id) do
      scopes = grant_scopes(scope, client, client_id)
      proof = grant_claims(token, user)
      ttl = ttl_for(token_type, client)

      personal? = personal_grant?(client_id, scopes)

      if is_nil(user.account) and personal? == false, do: throw(:client_update_required)

      if is_nil(user.account) or (personal? == true and rotate_linked_grant?(user)) do
        issue_personal(user, token_type, client_id, scopes, proof, ttl)
      else
        issue_legacy(user, token_type, client_id, scopes, proof, ttl)
      end
    else
      _ -> nil
    end
  end

  # Authorization codes are generated outside the token exchange.
  defp personal_grant?(client_id, scopes) do
    case Process.get(__MODULE__) do
      false -> Clients.dynamic_mcp_grant?(client_id, scopes)
      other -> other
    end
  end

  defp rotate_linked_grant?(user) do
    Environment.rotate_linked_grants?() and not is_nil(user.email_verified_at) and
      is_nil(user.provisioned_by_organization_id) and not user.scim_address_unproven and
      is_nil(user.account.organization_deleted_at)
  end

  defp issue_personal(user, purpose, client_id, scopes, proof, ttl) do
    attrs = Map.merge(proof, %{"client_id" => client_id, "scopes" => scopes})

    case PersonalGrant.issue(user, purpose, attrs, System.system_time(:second) + ttl) do
      {:ok, jwt, _} -> jwt
      {:error, reason} when reason in [:issuance_disabled, :signer_unavailable] -> throw(:personal_issuance_disabled)
    end
  end

  defp issue_legacy(user, token_type, client_id, scopes, proof, ttl) do
    claims = %{
      "type" => "account",
      "scopes" => scopes,
      "all_projects" => true,
      "user_id" => user.id,
      "client_id" => client_id,
      "preferred_username" => user.account.name,
      "email" => user.email
    }

    cache_subject = %AuthenticatedAccount{
      account: user.account,
      scopes: scopes,
      all_projects: true,
      issued_by: user
    }

    claims =
      claims
      |> Map.merge(proof)
      |> Map.merge(Cache.embedded_cache_claims(cache_subject, recent: 5))

    {:ok, jwt_token, _claims} =
      Tuist.Guardian.encode_and_sign(user.account, claims,
        token_type: Atom.to_string(token_type),
        ttl: {ttl, :second}
      )

    jwt_token
  end

  @impl TokenGenerator
  def secret(client) do
    Boruta.TokenGenerator.secret(client)
  end

  @impl TokenGenerator
  def tx_code_input_mode, do: :numeric

  @impl TokenGenerator
  def tx_code_length, do: 6
end
