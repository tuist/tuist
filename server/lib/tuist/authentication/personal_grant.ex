defmodule Tuist.Authentication.PersonalGrant do
  @moduledoc """
  Scoped user grants use a dedicated Ed25519 key. Legacy Guardian readers
  cannot verify them, even if user and account IDs collide. Verification
  remains available independently of issuance.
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
  @claims ~w(iss aud type typ sub user_id jti iat nbf exp auth_time scopes all_projects resource client_id agent_registration_id sso sso_grace_until preferred_username email)

  def issue(%User{active: true, disabled_at: nil, email_verified_at: proof} = user, purpose, attrs, expiry)
      when not is_nil(proof) and purpose in [:access_token, :refresh_token] do
    now = System.system_time(:second)

    claims =
      attrs
      |> Map.take(~w(client_id agent_registration_id scopes resource sso sso_grace_until))
      |> Map.merge(Tuist.Authentication.handle_claims(user))
      |> Map.merge(if attrs["client_id"], do: %{"email" => user.email}, else: %{})
      |> Map.merge(%{
        "type" => "personal",
        "typ" => Atom.to_string(purpose),
        "iss" => "tuist",
        "aud" => "tuist-api",
        "user_id" => user.id,
        "sub" => to_string(user.id),
        "iat" => now,
        "auth_time" => Map.get(attrs, "auth_time", now),
        "exp" => expiry,
        "jti" => UUIDv7.generate(),
        "all_projects" => true
      })

    with %JOSE.JWK{} = key <- Environment.personal_grant_signing_key(),
         :ok <- validate(claims, now),
         true <- current_owner?(user, claims),
         false <- Accounts.credentials_revoked?(user, claims) do
      {_, token} = key |> JOSE.JWT.sign(%{"alg" => "EdDSA", "typ" => @header_type}, claims) |> JOSE.JWS.compact()
      {:ok, token, claims}
    else
      nil -> {:error, :signer_unavailable}
      _ -> {:error, :issuance_disabled}
    end
  end

  def issue(_, _, _, _), do: {:error, :issuance_disabled}

  # Only the protected header selects a reader. A failed personal verification
  # is terminal; it must never retry as a session, project or account token.
  def read(token, purpose \\ "access_token") do
    if personal_header?(token) do
      with {:ok, claims} <- verified_claims(token, purpose),
           %User{active: true, disabled_at: nil} = user <-
             Accounts.get_user_by_id(claims["user_id"]),
           true <- current_owner?(user, claims),
           false <- Accounts.credentials_revoked?(user, claims),
           {:ok, connection, grant} <- source(token, claims) do
        subject = %AuthenticatedAccount{
          account: user.account,
          personal: true,
          issued_by: user,
          client_id: claims["client_id"],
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

  # Detachment already holds the owner locks and reads unrevoked rows with
  # their clients. This check never authenticates a request or returns a subject.
  def independent_oauth?(%{type: "access_token"} = row, %User{active: true, disabled_at: nil} = user) do
    grant = Map.put(row, :client, %{id: row.client_id, authorize_scope: row.authorize_scope})

    (not row.access_live or independent_token?(row.value, "access_token", user, grant)) and
      (not row.refresh_live or independent_token?(row.refresh_token, "refresh_token", user, grant))
  end

  def independent_oauth?(_, _), do: false

  defp independent_token?(token, purpose, user, grant) do
    with {:ok, claims} <- verified_claims(token, purpose),
         true <- claims["user_id"] == user.id and current_owner?(user, claims),
         false <- Accounts.credentials_revoked?(user, claims),
         {:ok, _, _} <- oauth_source(grant, claims) do
      true
    else
      _ -> false
    end
  end

  defp verified_claims(token, purpose) do
    with %JOSE.JWK{} = key <- Environment.personal_grant_public_key(),
         {:ok, %{"typ" => ^purpose} = claims} <- verify(key, token),
         :ok <- validate(claims, System.system_time(:second)) do
      {:ok, claims}
    else
      _ -> :error
    end
  end

  defp current_owner?(%User{account: nil, email_verified_at: proof}, _), do: not is_nil(proof)

  defp current_owner?(%User{id: id, account: %Account{user_id: id} = account}, claims),
    do: not Accounts.credentials_revoked?(account, claims)

  defp current_owner?(_, _), do: false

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
           "typ" => purpose,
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
       when purpose in ["access_token", "refresh_token"] and is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 and
              is_binary(jti) and jti != "" and is_integer(issued) and is_integer(auth) and auth > 0 and auth <= issued and
              issued <= now and is_integer(expiry) and expiry > now and is_list(scopes) do
    nbf = Map.get(claims, "nbf", issued)

    if sub == to_string(id) and is_integer(nbf) and nbf <= now and Map.drop(claims, @claims) == %{} and
         (not is_map_key(claims, "resource") or is_binary(claims["resource"])) do
      :ok
    end
  end

  defp validate(_, _), do: :error

  defp source(token, %{"typ" => "refresh_token", "client_id" => id} = claims)
       when is_binary(id) and not is_map_key(claims, "agent_registration_id") and not is_map_key(claims, "resource") do
    with %Token{} = grant <- Boruta.AccessTokensAdapter.get_by(refresh_token: token) do
      oauth_source(grant, claims)
    end
  end

  defp source(_, %{"typ" => "refresh_token"}), do: :error

  defp source(token, %{"client_id" => id} = claims)
       when is_binary(id) and not is_map_key(claims, "agent_registration_id") do
    with {:ok, %Token{} = grant} <- AccessToken.authorize(value: token) do
      oauth_source(grant, claims)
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

  defp oauth_source(%{client: %{id: id} = client, sub: sub} = grant, %{"client_id" => id, "sub" => sub} = claims)
       when is_binary(id) and not is_map_key(claims, "agent_registration_id") do
    with true <- claims["scopes"] == TokenGenerator.grant_scopes(grant.scope, client, id),
         {:ok, grant_id} <- Ecto.UUID.cast(grant.id) do
      case claims do
        %{"typ" => "refresh_token"} when not is_map_key(claims, "resource") ->
          {:ok, nil, grant}

        %{"typ" => "access_token", "exp" => expiry} when is_integer(grant.expires_at) and expiry <= grant.expires_at ->
          # Ports rechecks this row and its successors after rotation.
          {:ok, {:oauth_grant, id, grant_id}, grant}

        _ ->
          :error
      end
    end
  end

  defp oauth_source(_, _), do: :error
end
