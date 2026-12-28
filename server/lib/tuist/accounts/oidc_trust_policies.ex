defmodule Tuist.Accounts.OIDCTrustPolicies do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.Repo

  def list(%Account{id: account_id}) do
    Repo.all(from p in OIDCTrustPolicy, where: p.account_id == ^account_id, order_by: p.id)
  end

  def create(%Account{id: account_id}, attrs, actor \\ nil) do
    changeset = OIDCTrustPolicy.changeset(%OIDCTrustPolicy{account_id: account_id}, attrs)

    if changeset.valid? do
      Repo.transaction(fn ->
        Repo.one!(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")
        count = Repo.aggregate(from(p in OIDCTrustPolicy, where: p.account_id == ^account_id), :count)

        if count >= 20 do
          Repo.rollback(Changeset.add_error(changeset, :name, "cannot exceed 20 trust policies per account"))
        end

        case Repo.insert(changeset) do
          {:ok, policy} ->
            Audit.record!(account_id, "created", "oidc_trust_policy", policy.id, actor, policy_metadata(policy))
            policy

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)
    else
      {:error, changeset}
    end
  end

  def delete(%Account{id: account_id}, policy_id, actor \\ nil) do
    case Repo.get_by(OIDCTrustPolicy, id: policy_id, account_id: account_id) do
      nil ->
        {:error, :not_found}

      policy ->
        Repo.transaction(fn ->
          case Repo.delete(policy) do
            {:ok, policy} ->
              Audit.record!(account_id, "deleted", "oidc_trust_policy", policy.id, actor, policy_metadata(policy))
              policy

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)
    end
  end

  # Policies hold only public identifiers: issuer, key URL, audience, claims.
  defp policy_metadata(policy) do
    %{
      "name" => policy.name,
      "grant_profile" => to_string(policy.grant_profile),
      "issuer" => policy.issuer,
      "jwks_url" => policy.jwks_url,
      "audience" => policy.audience,
      "claims" => policy.claims
    }
  end

  def account_for_identity(%{account_handle: account_handle, grants: grants}) do
    policy_ids = Enum.map(grants, & &1.policy_id)

    policies =
      Repo.all(
        from policy in OIDCTrustPolicy,
          join: account in assoc(policy, :account),
          where: policy.id in ^policy_ids,
          where: policy.grant_profile == :ci,
          where: account.name == ^account_handle,
          preload: [account: account]
      )

    case Enum.find(policies, fn policy ->
           Enum.any?(grants, fn grant ->
             grant.policy_id == policy.id and grant.jwks_url == policy.jwks_url and
               OIDCTrustPolicy.matches?(policy, grant.claims)
           end)
         end) do
      nil -> {:error, :invalid_signature}
      policy -> {:ok, policy.account}
    end
  end

  # Unsigned hints only bound verification work; they never grant access.
  def candidates(issuer, account_handle, claims) do
    scalar_claims = Map.filter(claims, fn {_, value} -> is_binary(value) or is_integer(value) or is_boolean(value) end)
    audiences = List.wrap(claims["aud"])
    audiences = if Enum.all?(audiences, &is_binary/1), do: audiences, else: []

    Repo.all(
      from policy in OIDCTrustPolicy,
        join: account in assoc(policy, :account),
        where: policy.grant_profile == :ci,
        where: policy.issuer == ^issuer,
        where: account.name == ^account_handle,
        where: policy.audience in ^audiences,
        where: fragment("? @> ?", type(^scalar_claims, :map), policy.claims),
        order_by: policy.id,
        limit: 21
    )
  end

  @doc """
  The `wag` policies of the account named by `aud_tenant` that trust a Workload
  Identity Provider's issuer, with that account. Both values come from the
  unverified grant and only bound the work: the caller still verifies the grant
  under the policies' keys and checks the signed `aud_tenant` again.
  """
  def authorization_grant_candidates(issuer, aud_tenant) when is_binary(aud_tenant) do
    Repo.all(
      from policy in OIDCTrustPolicy,
        join: account in assoc(policy, :account),
        where: policy.grant_profile == :wag,
        where: policy.issuer == ^issuer,
        where: account.name == ^aud_tenant,
        order_by: policy.id,
        limit: 21,
        preload: [account: account]
    )
  end
end
