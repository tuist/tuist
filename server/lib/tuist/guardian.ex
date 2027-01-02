defmodule Tuist.Guardian do
  @moduledoc """
  Module for Guardian callbacks.
  """

  use Guardian, otp_app: :tuist

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Guardian.SecretFetcher
  alias Tuist.Projects.Project
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.DevinIntegrations

  def subject_for_token(%User{id: id}, _claims) do
    sub = to_string(id)
    {:ok, sub}
  end

  def subject_for_token(%Project{id: id}, _claims) do
    sub = to_string(id)
    {:ok, sub}
  end

  def subject_for_token(%Account{id: id}, _claims) do
    sub = to_string(id)
    {:ok, sub}
  end

  def subject_for_token(%AuthenticatedAccount{account: %Account{id: id}}, _claims) do
    sub = to_string(id)
    {:ok, sub}
  end

  def subject_for_token(_, _) do
    {:error, :invalid_subject}
  end

  # Cache tokens carry their bearer's cache grants so a cache node can authorize
  # without asking us. They must never resolve to a subject here, or a token
  # minted to reach the cache would also act as an API credential. The `sub` on
  # one is a project id, which would otherwise be read as a user id.
  def resource_from_claims(%{"typ" => "cache"}), do: {:error, :invalid_token_type}

  # A personal grant has a user subject but is not an unrestricted session.
  # Reserve only this new kind; leave existing credentials on their original paths.
  def resource_from_claims(%{"type" => "personal"}), do: {:error, :invalid_token_type}

  def resource_from_claims(%{"sub" => id, "type" => "account"} = claims) do
    case Accounts.get_account_by_id(id) do
      {:ok, account} ->
        user = load_user_from_claims(claims)

        case account_claims_error(account, user, claims) do
          nil ->
            {:ok,
             %AuthenticatedAccount{
               account: account,
               scopes: claims["scopes"],
               all_projects: Map.get(claims, "all_projects", false),
               project_ids: extract_project_ids(claims),
               issued_by: user,
               client_id: claims["client_id"],
               agent_registration_id: claims["agent_registration_id"],
               resource: claims["resource"],
               connection: connection(claims),
               github_run: claims["github_run"],
               workload_issuer: claims["workload_issuer"],
               workload_subject: claims["workload_subject"],
               oidc_trust_policy_id: claims["oidc_trust_policy_id"]
             }}

          error ->
            error
        end

      {:error, :not_found} ->
        {:error, :resource_not_found}
    end
  end

  def resource_from_claims(%{"type" => type}) when type != "user", do: {:error, :invalid_token_type}

  def resource_from_claims(%{"sub" => id} = claims) do
    case Accounts.get_user_by_id(id) do
      %User{} = user ->
        if Accounts.credentials_revoked?(user, claims), do: {:error, :credentials_revoked}, else: {:ok, user}

      nil ->
        {:ok, nil}
    end
  end

  defp account_claims_error(account, user, claims) do
    cond do
      Map.has_key?(claims, "user_id") and is_nil(user) ->
        {:error, :resource_not_found}

      # A legacy personal issuer is bound to its own linked account.
      # Organization credentials can name a member without an owner link.
      foreign_issuer?(account, user) ->
        {:error, :resource_not_found}

      credentials_revoked?(account, user, claims) ->
        {:error, :credentials_revoked}

      # The token was the deleted organization's, not its person's.
      is_nil(user) and Accounts.organization_deleted?(account) ->
        {:error, :resource_not_found}

      true ->
        nil
    end
  end

  defp foreign_issuer?(_account, nil), do: false
  defp foreign_issuer?(%{user_id: nil}, _user), do: false
  defp foreign_issuer?(account, user), do: account.user_id != user.id

  defp credentials_revoked?(account, user, claims) do
    Accounts.credentials_revoked?(account, claims) or
      (not is_nil(user) and Accounts.credentials_revoked?(user, claims)) or snapshot_build_ended?(claims) or
      not connection_stands?(claims, account)
  end

  # Saved disks may still hold the session of the build that made them.
  defp snapshot_build_ended?(%{"snapshot_build_command_id" => id}), do: not CommandCredentials.snapshot_build_running?(id)
  defp snapshot_build_ended?(_claims), do: false

  defp connection(%{"amp_workspace_connection_id" => id}) when is_integer(id), do: {:amp_workspace_connection, id}
  defp connection(%{"agent_environment_id" => id}) when is_integer(id), do: {:agent_environment, id}
  defp connection(%{"oidc_trust_policy_id" => id}) when is_integer(id), do: {:oidc_trust_policy, id}
  defp connection(%{"agent_registration_id" => id}) when is_binary(id), do: {:agent_registration, id}
  defp connection(%{"simulators_probe" => true}), do: :simulators_probe
  defp connection(%{"devin_integration_id" => id}) when is_binary(id), do: {:devin_integration, id}
  defp connection(_claims), do: nil

  # A Devin session's grant ends with its integration: disconnecting Devin
  # revokes the CI tokens its sessions exchanged, not only new exchanges, and
  # reconnecting (the same row, for the same or another Devin organization)
  # doesn't revive them.
  defp connection_stands?(%{"devin_integration_id" => id} = claims, account) when is_binary(id) do
    case claims["devin_org_id"] do
      org_id when is_binary(org_id) -> DevinIntegrations.grant_stands?(id, account.id, org_id, claims["iat"])
      _ -> false
    end
  end

  defp connection_stands?(_claims, _account), do: true

  defp load_user_from_claims(%{"user_id" => user_id})
       when is_integer(user_id) and user_id > 0 and user_id <= 9_223_372_036_854_775_807 do
    Accounts.get_user_by_id(user_id)
  end

  defp load_user_from_claims(%{"user_id" => user_id}) when is_binary(user_id) do
    case Integer.parse(user_id) do
      {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> Accounts.get_user_by_id(id)
      _ -> nil
    end
  end

  defp load_user_from_claims(_), do: nil

  defp extract_project_ids(%{"project_ids" => project_ids}) when is_list(project_ids), do: project_ids
  defp extract_project_ids(%{"project_id" => project_id}) when not is_nil(project_id), do: [project_id]
  defp extract_project_ids(_), do: nil

  # Older servers copy unknown claims on refresh but always replace the token ID.
  # Bind the client's opt-in to the ID Guardian just generated for this rotation.
  def build_claims(%{"typ" => "refresh", "user_v1" => true, "jti" => id} = claims, %User{}, _opts) do
    {:ok, Map.put(claims, "user_v1_jti", id)}
  end

  def build_claims(claims, _resource, _opts), do: {:ok, claims}

  # Check the sign-in still stands under the user lock before storing a token.
  def after_encode_and_sign(%User{} = user, claims, token, options) do
    Accounts.issue_user_credential(user, fn -> store_token(user, claims, token, options) end)
  end

  def after_encode_and_sign(resource, claims, token, options), do: store_token(resource, claims, token, options)

  defp store_token(resource, claims, token, _options) do
    with {:ok, _} <-
           Guardian.DB.after_encode_and_sign(
             resource,
             claims["typ"],
             claims,
             stored_token_hash(token, claims)
           ) do
      {:ok, token}
    end
  end

  # Claims-only callers also must not accept a personal grant under the legacy key.
  def on_verify(%{"type" => "personal"}, _token, _options), do: {:error, :invalid_token_type}

  def on_verify(claims, token, _options) do
    if SecretFetcher.accepted?(__MODULE__, token, claims) do
      with {:ok, _} <- Guardian.DB.on_verify(claims, token) do
        {:ok, claims}
      end
    else
      {:error, :token_expired}
    end
  end

  def on_refresh({old_token, old_claims}, {new_token, new_claims}, _options) do
    with {:ok, _, _} <-
           Guardian.DB.on_refresh(
             {old_token, old_claims},
             {stored_token_hash(new_token, new_claims), new_claims}
           ) do
      {:ok, {old_token, old_claims}, {new_token, new_claims}}
    end
  end

  def on_revoke(claims, token, _options \\ []) do
    with {:ok, _} <- Guardian.DB.on_revoke(claims, token) do
      {:ok, claims}
    end
  end

  defp stored_token_hash(token, claims) do
    types = :guardian |> Application.fetch_env!(Guardian.DB) |> Keyword.get(:token_types, [])

    # Guardian.DB discards unconfigured types, so stateless cache credentials
    # are never stored. An empty list means every type is stored.
    if types == [] or claims["typ"] in types do
      Bcrypt.hash_pwd_salt(token <> Tuist.Environment.secret_key_password())
    end
  end
end
