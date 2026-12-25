defmodule Tuist.Authentication.PersonalGrant do
  @moduledoc """
  Verification only, using a dedicated Ed25519 public key. Legacy Guardian
  readers cannot verify these grants, even if user and account IDs collide.
  The signed subject is a person, but authorization still uses the scoped
  account principal and its current issuer permissions while the link exists.
  """

  alias Boruta.Oauth.Authorization.AccessToken
  alias Boruta.Oauth.Token
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AgentAuth
  alias Tuist.Accounts.AgentAuthCredential
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.OAuth.TokenGenerator
  alias Tuist.Repo

  @header_type "tuist-personal+jwt"
  @claims ~w(iss aud type typ sub user_id jti iat nbf exp auth_time scopes all_projects resource client_id agent_registration_id sso sso_grace_until)

  # Only the protected header selects a reader. A failed personal verification
  # is terminal; it must never retry as a session, project or account token.
  def read(token) do
    if personal_header?(token) do
      with %JOSE.JWK{} = key <- Environment.personal_grant_public_key(),
           {:ok, claims} <- verify(key, token),
           :ok <- validate(claims, System.system_time(:second)),
           %User{active: true, disabled_at: nil, account: %Account{} = account} = user <-
             Accounts.get_user_by_id(claims["user_id"]),
           true <- account.user_id == user.id,
           false <- Accounts.credentials_revoked?(user, claims),
           false <- Accounts.account_credentials_revoked?(account, claims),
           {:ok, connection, grant} <- source(token, claims) do
        subject = %AuthenticatedAccount{
          account: account,
          issued_by: user,
          scopes: claims["scopes"],
          all_projects: true,
          resource: claims["resource"],
          agent_registration_id: claims["agent_registration_id"],
          connection: connection
        }

        {:ok, %{subject: subject, claims: claims, oauth_grant: grant}}
      else
        _ -> {:error, :invalid_personal_grant}
      end
    else
      :legacy
    end
  end

  defp personal_header?(token) do
    match?({:ok, %{"typ" => @header_type}}, token |> JOSE.JWS.peek_protected() |> JSON.decode())
  rescue
    _ -> false
  end

  defp verify(key, token) do
    case JOSE.JWT.verify_strict(key, ["EdDSA"], token) do
      {true, %JOSE.JWT{fields: claims}, %JOSE.JWS{fields: %{"typ" => @header_type}}} -> {:ok, claims}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # Both supported issuers grant all projects. MCP can authorize as the
  # associated user, so a restricted project list cannot be honored.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate(
         %{
           "iss" => "tuist",
           "aud" => "tuist-api",
           "type" => "personal",
           "typ" => "access_token",
           "sub" => sub,
           "user_id" => id,
           "jti" => jti,
           "iat" => issued,
           "auth_time" => auth,
           "exp" => expiry,
           "all_projects" => true,
           "scopes" => scopes
         } = claims,
         now
       )
       when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 and is_binary(jti) and jti != "" and
              is_integer(issued) and is_integer(auth) and auth > 0 and auth <= issued and issued <= now and
              is_integer(expiry) and expiry > now and is_list(scopes) do
    nbf = Map.get(claims, "nbf", issued)

    if sub == to_string(id) and is_integer(nbf) and nbf <= now and Map.drop(claims, @claims) == %{} and
         (not is_map_key(claims, "resource") or is_binary(claims["resource"])) do
      :ok
    end
  end

  defp validate(_, _), do: :error

  defp source(token, %{"client_id" => id, "sub" => sub} = claims)
       when is_binary(id) and not is_map_key(claims, "agent_registration_id") do
    with {:ok, %Token{client: %{id: ^id} = client, sub: ^sub, expires_at: expiry} = grant} <-
           AccessToken.authorize(value: token),
         true <- is_integer(expiry) and claims["exp"] <= expiry,
         true <- claims["scopes"] == TokenGenerator.grant_scopes(grant.scope, client, id),
         {:ok, grant_id} <- Ecto.UUID.cast(grant.id) do
      # Ports rechecks this row and its successors. Rotation can spend this
      # row's refresh token without invalidating the presented access token.
      {:ok, {:oauth_grant, id, grant_id}, grant}
    else
      _ -> :error
    end
  end

  defp source(_token, %{"agent_registration_id" => id, "user_id" => user_id} = claims)
       when is_binary(id) and not is_map_key(claims, "client_id") do
    with true <- claims["scopes"] == AgentAuth.scopes(),
         {:ok, ^id} <- UUIDv7.cast(id),
         %AgentRegistration{status: :claimed, claimed_by_user_id: ^user_id} <- Repo.get(AgentRegistration, id),
         %AgentAuthCredential{revoked_at: nil, expires_at: expiry} <-
           Repo.get_by(AgentAuthCredential, agent_registration_id: id, jti: claims["jti"]),
         true <- claims["exp"] <= DateTime.to_unix(expiry) do
      {:ok, {:agent_registration, id}, nil}
    else
      _ -> :error
    end
  end

  defp source(_, _), do: :error
end
