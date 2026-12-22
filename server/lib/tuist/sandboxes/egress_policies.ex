defmodule Tuist.Sandboxes.EgressPolicies do
  @moduledoc """
  An account's named egress policies (`Tuist.Sandboxes.EgressPolicy`).

  A Linux sandbox gets one of them by name (`egress_policy` on a create or a
  change), else the account's default one when its create names neither a
  policy nor `egress`. It copies the policy's rules into its own `egress`
  and records the policy in `egress_policy_id`, so editing or deleting a
  policy leaves the sandboxes created before alone: only new sandboxes
  follow an edit. A snapshot records its
  source's policy, and a sandbox created from it takes that policy's rules
  as they are then, or the snapshot's copy once the policy is gone.
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.EgressPolicy
  alias Tuist.Sandboxes.Sandbox

  @max_per_account 100

  def max_per_account, do: @max_per_account

  @doc "The account's policies, the default first, then by name."
  def list(account_id) do
    Repo.all(from(p in EgressPolicy, where: p.account_id == ^account_id, order_by: [desc: p.default, asc: p.name]))
  end

  @doc "A policy of the account by its ID or name."
  def get(account_id, ref) when is_binary(ref) do
    query = from(p in EgressPolicy, where: p.account_id == ^account_id)

    found =
      case Ecto.UUID.cast(ref) do
        {:ok, id} -> Repo.one(from(p in query, where: p.id == ^id))
        :error -> Repo.one(from(p in query, where: p.name == ^ref))
      end

    if found, do: {:ok, found}, else: {:error, :egress_policy_not_found}
  end

  def get(_account_id, _ref), do: {:error, :egress_policy_not_found}

  @doc "The account's default policy, or nil."
  def default(account_id), do: Repo.one(from(p in EgressPolicy, where: p.account_id == ^account_id and p.default))

  @doc "Names of the given policy IDs, for showing which policy sandboxes follow."
  def names(account_id, ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [],
      do: %{},
      else:
        Map.new(
          Repo.all(from(p in EgressPolicy, where: p.account_id == ^account_id and p.id in ^ids, select: {p.id, p.name}))
        )
  end

  @doc """
  Creates a policy. `default: true` makes it the account's default in the
  same transaction that unsets the previous one.
  """
  def create(account_id, attrs, created_by_user_id \\ nil) do
    if count(account_id) >= @max_per_account do
      {:error, :egress_policy_limit}
    else
      changeset =
        EgressPolicy.changeset(
          %EgressPolicy{},
          attrs |> stringify() |> Map.merge(%{"account_id" => account_id, "created_by_user_id" => created_by_user_id})
        )

      in_transaction(changeset, &Repo.insert/1)
    end
  end

  @doc "Changes a policy's name, rules or default flag. Sandboxes already created keep their copy."
  def update(%EgressPolicy{} = policy, attrs) do
    attrs = attrs |> stringify() |> Map.take(["name", "egress", "default"])
    policy |> EgressPolicy.changeset(attrs) |> in_transaction(&Repo.update/1)
  end

  @doc """
  Deletes a policy. Sandboxes and snapshots that came from it keep their
  copies and stop naming it.
  """
  def delete(%EgressPolicy{} = policy) do
    Repo.transaction(fn ->
      Repo.update_all(from(s in Sandbox, where: s.account_id == ^policy.account_id and s.egress_policy_id == ^policy.id),
        set: [egress_policy_id: nil]
      )

      Repo.update_all(
        from(s in DiskSnapshot, where: s.account_id == ^policy.account_id and s.egress_policy_id == ^policy.id),
        set: [egress_policy_id: nil]
      )

      Repo.delete!(policy)
    end)
  end

  defp count(account_id), do: Repo.aggregate(from(p in EgressPolicy, where: p.account_id == ^account_id), :count)

  # Only one default per account (a partial unique index): becoming the
  # default unsets the previous one first.
  defp in_transaction(changeset, write) do
    Repo.transaction(fn ->
      if Ecto.Changeset.get_change(changeset, :default) == true do
        account_id = Ecto.Changeset.get_field(changeset, :account_id)
        id = changeset.data.id

        from(p in EgressPolicy, where: p.account_id == ^account_id and p.default)
        |> then(&if(id, do: where(&1, [p], p.id != ^id), else: &1))
        |> Repo.update_all(set: [default: false])
      end

      case write.(changeset) do
        {:ok, policy} -> policy
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp stringify(attrs), do: Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
end
