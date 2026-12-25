defmodule Tuist.Authentication do
  @moduledoc ~S"""
  A module to deal with authentication in the system.
  """
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication.PersonalGrant
  alias Tuist.Cache
  alias Tuist.Guardian.SecretFetcher
  alias Tuist.Projects

  # Callers without a request path never accept a token bound to one resource.
  def authenticated_subject(token) do
    case authenticated_subject_snapshot(token) do
      nil -> nil
      %{subject: subject} -> if resource_allowed?(subject, nil), do: subject
    end
  end

  def authenticated_subject_snapshot(token) do
    case PersonalGrant.read(token) do
      :legacy -> legacy_snapshot(token)
      {:ok, %{subject: subject, claims: claims}} -> snapshot(reject_if_inactive_account_user(subject), claims["exp"])
      {:error, :invalid_personal_grant} -> nil
    end
  end

  def access_claims(token) do
    case PersonalGrant.read(token) do
      :legacy -> Tuist.Guardian.decode_and_verify(token)
      {:ok, %{claims: claims}} -> {:ok, claims}
      {:error, _} = error -> error
    end
  end

  # UserInfo bypasses the authentication plug. Boruta checks the stored
  # grant, but not its personal signature, issuer status or resource binding.
  def authorize_userinfo(value, path) do
    case PersonalGrant.read(value) do
      :legacy ->
        Boruta.Oauth.Authorization.AccessToken.authorize(value: value)

      {:ok, %{subject: subject, oauth_grant: %Boruta.Oauth.Token{} = grant}} ->
        if resource_allowed?(subject, path), do: {:ok, grant}, else: {:error, :invalid_personal_grant}

      _ ->
        {:error, :invalid_personal_grant}
    end
  end

  defp legacy_snapshot(token) do
    case resource_from_access_token(token) do
      {:ok, %AuthenticatedAccount{} = resource, claims} ->
        if Accounts.agent_registration_credential_revoked?(claims) do
          nil
        else
          snapshot(reject_if_inactive_account_user(resource), Map.get(claims, "exp"))
        end

      {:ok, resource, claims} ->
        subject = resource |> Tuist.Repo.preload(:account) |> reject_if_inactive_user()
        snapshot(subject, Map.get(claims, "exp"))

      _ ->
        account_or_project_token(token)
    end
  end

  # A refresh token is good for one exchange, where the database has to know it.
  # As a credential nothing would look it up, so a forged one would pass.
  defp resource_from_access_token(token) do
    with {:ok, _resource, claims} = result <- Tuist.Guardian.resource_from_token(token) do
      if SecretFetcher.refresh_token?(claims), do: {:error, :invalid_token_type}, else: result
    end
  end

  @doc """
  Whether `subject` may authenticate a request to `request_path`. A token bound
  to one resource, such as the MCP endpoint for one exchanged from a Workload
  Authorization Grant, authenticates only requests to that resource, and never
  when the path is unknown.
  """
  def resource_allowed?(%AuthenticatedAccount{resource: resource}, request_path) when is_binary(resource) do
    case URI.parse(resource).path do
      path when is_binary(path) and is_binary(request_path) ->
        request_path == path or String.starts_with?(request_path, path <> "/")

      _ ->
        false
    end
  end

  def resource_allowed?(_subject, _request_path), do: true

  defp snapshot(nil, _expiry), do: nil
  defp snapshot(subject, %DateTime{} = expiry), do: snapshot(subject, DateTime.to_unix(expiry))
  defp snapshot(subject, expiry), do: %{subject: subject, expires_at: expiry}

  defp reject_if_inactive_user(%User{active: false}), do: nil
  defp reject_if_inactive_user(%User{} = user), do: Accounts.touch_last_sign_in(user)
  defp reject_if_inactive_user(other), do: other

  defp reject_if_inactive_account_user(%AuthenticatedAccount{account: %Account{} = account} = resource) do
    account = Tuist.Repo.preload(account, :user)

    if inactive_issuer?(resource) or Accounts.account_owner_inactive?(account) do
      nil
    else
      touch_issuer_sign_in(resource, account)
      %{resource | account: account}
    end
  end

  defp reject_if_inactive_account_user(resource), do: resource

  defp inactive_issuer?(%AuthenticatedAccount{issued_by: %User{active: false}}), do: true
  defp inactive_issuer?(_resource), do: false

  # A token that names its person is that person's activity. One that names
  # nobody, such as CI's, says nothing about the person behind an organization.
  defp touch_issuer_sign_in(%AuthenticatedAccount{issued_by: %User{id: id}}, %Account{user: %User{id: id} = user}),
    do: Accounts.touch_last_sign_in(user)

  defp touch_issuer_sign_in(%AuthenticatedAccount{issued_by: nil}, %Account{organization_id: nil, user: %User{} = user}),
    do: Accounts.touch_last_sign_in(user)

  defp touch_issuer_sign_in(_resource, _account), do: :ok

  # A token somebody made on their own account is how most operators actually
  # reach the API, so authenticating with one is activity. Without this an
  # operator who only ever uses the command line looks dormant to the inactivity
  # sweep and is eventually retired while working every day. A token another
  # member made on the account says nothing about its person.
  defp touch_account_owner_sign_in(%AccountToken{account: %Account{} = account} = token) do
    with true <- token.created_by_account_id in [nil, account.id],
         %Account{user: %User{} = user} <- Tuist.Repo.preload(account, :user) do
      Accounts.touch_last_sign_in(user)
    end
  end

  defp account_or_project_token(token) do
    project_token = Projects.get_project_by_full_token(token)

    if is_nil(project_token) do
      case Accounts.account_token(token, preload: [:account, :account_token_projects]) do
        {:ok, account_token} ->
          touch_account_owner_sign_in(account_token)

          snapshot(
            %AuthenticatedAccount{
              account: account_token.account,
              scopes: account_token.scopes,
              all_projects: account_token.all_projects,
              project_ids: Enum.map(account_token.account_token_projects, & &1.project_id),
              token_id: account_token.id,
              created_by_account_id: account_token.created_by_account_id
            },
            account_token.expires_at
          )

        _ ->
          nil
      end
    else
      snapshot(project_token, nil)
    end
  end

  @doc """
    Refreshes a given token, updating the account handle in the `preferred_username` claim.

    This overrides the default `refresh/2` function in `Tuist.Guardian` in order to support us updating the handle. Guardian's `on_*` hooks
    only run _after_ a token has been refreshed, resulting in the need to override the `refresh/2` function to update the handle _before_ a
    new token is signed.

    This follows the same functionality as the `refresh` function:
    1. Decode the old token to make sure it is valid.
    2. Drop the `jti`, `iss`, `iat`, `nbf`, and `exp` claims from the old token. [`Guardian.Token.Jwt.reset_claims/3`]
    3. Sign a new token.
    4. Call `on_refresh`, which is a wrapper around `on_encode_and_sign` and `on_revoke` - the `on_revoke_and_sign` hook is automatically
       called by us calling `encode_and_sign` here, we are calling `on_revoke` manually.

  """
  def refresh(old_token, opts) do
    # `:sso_claims` replaces the old token's (see `Tuist.Accounts.refresh_sso_claims/2`).
    {sso_claims, opts} = Keyword.pop(opts, :sso_claims)
    {origin, opts} = Keyword.pop(opts, :origin)

    with {:ok, resource, old_claims} <- Tuist.Guardian.resource_from_token(old_token, %{}, opts),
         {:ok, {:resource, resource}} when resource != nil <-
           {:ok, {:resource, preload_account(resource)}},
         {:ok, {preferred_username, subject}} <- refresh_subject(resource),
         new_claims =
           old_claims
           |> Map.drop(["jti", "iss", "iat", "nbf", "exp"])
           # Keeps the original sign-in time, which credential revocation
           # compares against (see `Tuist.Accounts.credentials_revoked?/2`).
           |> Map.put_new("auth_time", old_claims["iat"])
           |> replace_sso_claims(sso_claims)
           # Where this refresh came from, never the old token's: a session
           # outlives a laptop's trip, and a stale origin would keep placing
           # its cache traffic where it used to be.
           |> Map.delete("cache_origin")
           |> Map.merge(origin_claims(origin))
           |> Map.put("preferred_username", preferred_username),
         {:ok, new_token, new_claims} <- __MODULE__.encode_and_sign(subject, new_claims, opts) do
      Tuist.Guardian.on_revoke(old_claims, old_token)
      {:ok, {old_token, old_claims}, {new_token, new_claims}}
    else
      {:error, reason} ->
        {:error, reason}

      {:ok, {:resource, nil}} ->
        {:error, "The token user doesn't exist"}
    end
  end

  @doc """
  The `cache_origin` claim for a token issued to a request from `origin`
  (`TuistWeb.RemoteIp.origin/1`). Kura reads it off any credential it has
  confirmed to attribute cache traffic to where the client is, which is what
  placement reads. Clients that send the credential they signed in with
  rather than an exchanged cache token, such as the module cache's REAPI
  client, are attributed only through this. Coarse placement context, never
  authorization evidence.
  """
  def origin_claims(nil), do: %{}
  def origin_claims(origin), do: %{"cache_origin" => origin}

  @doc """
  Names the shared credential behind a change, for audit logs: the GitHub
  Actions run or the account token that made it. An account's tokens all act as
  that account, so the account alone doesn't say which one did. Returns `nil`
  for a person's own credential, which the account already identifies, and for
  one we can't name.
  """
  def credential_label(%AuthenticatedAccount{issued_by: nil, github_run: %{"repository" => repository} = run}) do
    "GitHub Actions run #{run["run_id"]} of #{repository} on #{run["ref"]} (#{run["workflow_ref"]})"
  end

  def credential_label(%AuthenticatedAccount{issued_by: nil, token_id: token_id}) when is_binary(token_id) do
    case Tuist.Repo.get(AccountToken, token_id) do
      # Revoking a token frees its name for another one, so the name alone
      # could point at the wrong token.
      %AccountToken{name: name} -> "account token #{name} (#{token_id})"
      nil -> nil
    end
  end

  def credential_label(_subject), do: nil

  defp replace_sso_claims(claims, nil), do: claims

  defp replace_sso_claims(claims, sso_claims) do
    claims |> Map.drop(["sso", "sso_grace_until"]) |> Map.merge(sso_claims)
  end

  defp preload_account(%User{} = user), do: Tuist.Repo.preload(user, :account)
  defp preload_account(%AuthenticatedAccount{} = resource), do: resource
  defp preload_account(_), do: nil

  # Access tokens of deactivated users are already rejected, so don't keep
  # extending their refresh chain either.
  defp refresh_subject(%User{active: false}), do: {:error, :inactive_user}
  defp refresh_subject(%User{account: %{name: name}} = user), do: {:ok, {name, user}}

  defp refresh_subject(%AuthenticatedAccount{account: %{name: name}} = resource), do: {:ok, {name, resource}}

  def exchange(old_token, from_type, to_type, options) do
    Tuist.Guardian.exchange(old_token, from_type, to_type, options)
  end

  def encode_and_sign(resource, claims \\ %{}, opts \\ []) do
    cache_claims_subject = cache_claims_subject(resource, claims)

    claims =
      claims
      |> Map.delete("accounts")
      |> Map.merge(Cache.embedded_cache_claims(cache_claims_subject, recent: 5))

    Tuist.Guardian.encode_and_sign(resource, claims, opts)
  end

  defp cache_claims_subject(%Account{} = account, claims) do
    if Map.get(claims, "type") == "account" or Map.get(claims, :type) == "account" do
      %AuthenticatedAccount{
        account: account,
        scopes: Map.get(claims, "scopes") || Map.get(claims, :scopes) || [],
        all_projects: Map.get(claims, "all_projects") || Map.get(claims, :all_projects) || false,
        project_ids: extract_project_ids(claims),
        issued_by: issued_by_user(claims)
      }
    else
      account
    end
  end

  defp cache_claims_subject(resource, _claims), do: resource

  defp issued_by_user(claims) do
    case Map.get(claims, "user_id") || Map.get(claims, :user_id) do
      nil -> nil
      user_id -> Accounts.get_user_by_id(user_id)
    end
  end

  defp extract_project_ids(claims) do
    cond do
      is_list(Map.get(claims, "project_ids")) -> Map.get(claims, "project_ids")
      is_list(Map.get(claims, :project_ids)) -> Map.get(claims, :project_ids)
      not is_nil(Map.get(claims, "project_id")) -> [Map.get(claims, "project_id")]
      not is_nil(Map.get(claims, :project_id)) -> [Map.get(claims, :project_id)]
      true -> nil
    end
  end

  def revoke(token, opts \\ []) do
    Tuist.Guardian.revoke(token, opts)
  end

  def decode_and_verify(token, claims_to_check \\ %{}, opts \\ []) do
    Tuist.Guardian.decode_and_verify(token, claims_to_check, opts)
  end
end
