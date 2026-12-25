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
  alias Tuist.Cache
  alias Tuist.OAuth.Clients
  alias Tuist.Repo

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
  defp sso_claims(%Token{resource_owner: %ResourceOwner{extra_claims: %{"sso" => sso}}}, _user), do: %{"sso" => sso}

  # `TuistWeb.Oauth.TokenController` refuses refreshes that
  # `Accounts.refresh_sso_claims/2` refuses before Boruta gets here. Should
  # the grace period end in between, the claims carry over unchanged so the
  # next refresh is refused rather than granted a new period.
  defp sso_claims(%Token{previous_token: previous}, user) when is_binary(previous) do
    claims = previous_claims(previous)

    case Accounts.refresh_sso_claims(user, claims) do
      {:ok, sso_claims} -> sso_claims
      {:error, :sso_required} -> Map.take(claims, ["sso", "sso_grace_until"])
    end
  end

  defp sso_claims(%Token{previous_code: previous}, _user) when is_binary(previous) do
    previous |> previous_claims() |> Map.take(["sso"])
  end

  defp sso_claims(_token, _user), do: %{}

  # Tokens exchanged for a code or refreshed keep the time of the sign-in that
  # authorized the grant, which `Tuist.Accounts.credentials_revoked?/2` checks.
  defp auth_time_claim(%Token{previous_token: previous}) when is_binary(previous), do: inherited_auth_time(previous)
  defp auth_time_claim(%Token{previous_code: previous}) when is_binary(previous), do: inherited_auth_time(previous)
  defp auth_time_claim(_token), do: %{}

  defp inherited_auth_time(previous) do
    case previous_claims(previous) do
      %{"auth_time" => auth_time} -> %{"auth_time" => auth_time}
      %{"iat" => iat} -> %{"auth_time" => iat}
      _ -> %{}
    end
  end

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
  defp parse_scopes(scope, %{authorize_scope: true}, _client_id), do: String.split(scope || "", " ", trim: true)

  defp parse_scopes(scope, _client, client_id) do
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
         %User{} = user <- Repo.get(User, user_id),
         %User{identity_id: id, username: name} = user when not is_nil(id) and name not in [nil, ""] <-
           Accounts.login_identity(user),
         client when not is_nil(client) <- Clients.get_client(client_id) do
      scopes = parse_scopes(scope, client, client_id)
      account = Accounts.identity_account(user)

      claims = %{
        "type" => "account",
        "scopes" => scopes,
        "all_projects" => true,
        "user_id" => user.id,
        "client_id" => client_id,
        "preferred_username" => user.username,
        "email" => user.email
      }

      cache_subject = %AuthenticatedAccount{
        account: account,
        scopes: scopes,
        all_projects: true,
        issued_by: user
      }

      claims =
        claims
        |> Map.merge(auth_time_claim(token))
        |> Map.merge(sso_claims(token, user))
        |> Map.merge(Cache.embedded_cache_claims(cache_subject, recent: 5))

      {:ok, jwt_token, _claims} =
        Tuist.Guardian.encode_and_sign(account, claims,
          token_type: Atom.to_string(token_type),
          ttl: {ttl_for(token_type, client), :second}
        )

      jwt_token
    else
      _ -> nil
    end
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
