defmodule Tuist.Sandboxes.EgressPolicies do
  @moduledoc """
  An account's named egress policies (`Tuist.Sandboxes.EgressPolicy`).

  A Linux sandbox gets one of them by name (`egress_policy` on a create or a
  change), else the account's default one when its create names neither a
  policy nor `egress`. The sandboxes of agent sessions and Amp Orbs get the
  policy their integration chose, else the default (`agent_attrs/2`). It
  copies the policy's rules into its own `egress` and records the policy in
  `egress_policy_id`, so editing or deleting a policy leaves the sandboxes
  created before alone: only new sandboxes follow an edit. A snapshot records its
  source's policy, and a sandbox created from it takes that policy's rules
  as they are then, or the snapshot's copy once the policy is gone.
  """
  import Ecto.Query

  alias Tuist.RateLimit
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.EgressChange
  alias Tuist.Sandboxes.EgressPolicy
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @max_per_account 100

  # What one account may change, its sandboxes' egress included. Each change
  # stores the rules before and after for a year, up to about 250 KiB, so the
  # count alone would still let an account fill the database.
  @changes_per_minute 60
  @change_kib_per_day 50 * 1024

  def max_per_account, do: @max_per_account

  @doc "The account's policies, the default first, then by name."
  def list(account_id) do
    Repo.all(from(p in EgressPolicy, where: p.account_id == ^account_id, order_by: [desc: p.default, asc: p.name]))
  end

  @doc "A policy of the account by its ID or name."
  def get(account_id, ref) when is_binary(ref) do
    query = from(p in EgressPolicy, where: p.account_id == ^account_id)

    found =
      case EgressPolicy.cast_id(ref) do
        {:ok, id} -> Repo.one(from(p in query, where: p.id == ^id))
        :error -> Repo.one(from(p in query, where: p.name == ^ref))
      end

    if found, do: {:ok, found}, else: {:error, :egress_policy_not_found}
  end

  def get(_account_id, _ref), do: {:error, :egress_policy_not_found}

  @doc "The account's default policy, or nil."
  def default(account_id), do: Repo.one(from(p in EgressPolicy, where: p.account_id == ^account_id and p.default))

  @doc """
  The attributes that give an agent's sandbox its policy: the one
  `integration` (an agent environment, or a Devin or Amp integration) chose,
  else the account's default. None on macOS, which follows no policy yet.
  """
  def agent_attrs(%{account_id: account_id, egress_policy_id: id}, :linux) do
    chosen = id && Repo.get_by(EgressPolicy, id: id, account_id: account_id)

    case chosen || default(account_id) do
      nil -> %{}
      policy -> %{egress: policy.egress, egress_policy_id: policy.id}
    end
  end

  def agent_attrs(_integration, _platform), do: %{}

  @doc "Checks that the policy an integration's changeset chooses is its account's own."
  def validate_choice(changeset) do
    account_id = Ecto.Changeset.get_field(changeset, :account_id)

    changeset
    |> Ecto.Changeset.validate_change(:egress_policy_id, fn :egress_policy_id, id ->
      if Repo.get_by(EgressPolicy, id: id, account_id: account_id),
        do: [],
        else: [egress_policy_id: "must be one of this account's egress policies"]
    end)
    |> Ecto.Changeset.foreign_key_constraint(:egress_policy_id)
  end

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
  same transaction that unsets the previous one. `actor`, here and in
  `update/3` and `delete/2`, is who the change is recorded by
  (`record_change/3`).
  """
  def create(account_id, attrs, created_by_user_id \\ nil, actor \\ nil) do
    if count(account_id) >= @max_per_account do
      {:error, :egress_policy_limit}
    else
      changeset =
        EgressPolicy.changeset(
          %EgressPolicy{},
          attrs |> stringify() |> Map.merge(%{"account_id" => account_id, "created_by_user_id" => created_by_user_id})
        )

      with :ok <- allow_write(changeset) do
        Repo.transaction(fn ->
          replace_default(changeset, lock_all(account_id), actor)
          policy = changeset |> Repo.insert() |> ok_or_rollback()
          record_policy(:policy_created, policy, nil, contents(policy), actor)
          policy
        end)
      end
    end
  end

  @doc "Changes a policy's name, rules or default flag. Sandboxes already created keep their copy."
  def update(%EgressPolicy{} = policy, attrs, actor \\ nil) do
    attrs = attrs |> stringify() |> Map.take(["name", "egress", "default"])

    with :ok <- policy |> EgressPolicy.changeset(attrs) |> allow_write() do
      Repo.transaction(fn ->
        policies = lock_all(policy.account_id)
        current = find_or_rollback(policies, policy.id)
        changeset = EgressPolicy.changeset(current, attrs)
        replace_default(changeset, policies, actor)
        updated = changeset |> Repo.update() |> ok_or_rollback()

        if contents(updated) != contents(current),
          do: record_policy(:policy_updated, updated, contents(current), contents(updated), actor)

        updated
      end)
    end
  end

  @doc """
  Deletes a policy. Sandboxes and snapshots that came from it keep their
  copies and stop naming it.
  """
  def delete(%EgressPolicy{} = policy, actor \\ nil) do
    with :ok <- allow_change(policy.account_id, contents(policy)) do
      Repo.transaction(fn ->
        current = policy.account_id |> lock_all() |> find_or_rollback(policy.id)

        Repo.update_all(
          from(s in Sandbox, where: s.account_id == ^policy.account_id and s.egress_policy_id == ^policy.id),
          set: [egress_policy_id: nil]
        )

        Repo.update_all(
          from(s in DiskSnapshot, where: s.account_id == ^policy.account_id and s.egress_policy_id == ^policy.id),
          set: [egress_policy_id: nil]
        )

        deleted = Repo.delete!(current)
        record_policy(:policy_deleted, current, contents(current), nil, actor)
        deleted
      end)
    end
  end

  @doc """
  Counts one egress change against the account's limits, `states` being what
  its record will hold. Call it before the change, and before a node applies
  it. Refused with `{:egress_change_limit, seconds}`, the wait until the
  limit resets.
  """
  def allow_change(account_id, states) do
    kib = div(:erlang.external_size(states), 1024) + 1

    with {:allow, _count} <-
           changes_hit("count", account_id, limit: @changes_per_minute, window: to_timeout(minute: 1)),
         {:allow, _count} <-
           changes_hit("kib", account_id, limit: @change_kib_per_day, window: to_timeout(day: 1), increment: kib) do
      :ok
    else
      {:deny, retry_after_ms} -> {:error, {:egress_change_limit, max(1, div(retry_after_ms + 999, 1000))}}
    end
  end

  defp changes_hit(kind, account_id, opts),
    do: RateLimit.hit("sandboxes:egress:changes:#{kind}:account:#{account_id}", [failure_policy: :local] ++ opts)

  # Refused and empty writes record nothing, so they cost nothing.
  defp allow_write(%Ecto.Changeset{valid?: true, changes: changes} = changeset) when changes != %{} do
    written = Ecto.Changeset.apply_changes(changeset)
    allow_change(written.account_id, [contents(changeset.data), contents(written)])
  end

  defp allow_write(_changeset), do: :ok

  @doc """
  Records an egress change in `sandbox_egress_changes`
  (`Tuist.Sandboxes.EgressChange`). Call it in the change's transaction, so
  neither is stored without the other.
  """
  def record_change(action, fields, actor) do
    Repo.insert!(struct!(EgressChange, Map.merge(fields, %{action: action, actor: actor_name(actor)})))
  end

  defp record_policy(action, policy, before, later, actor) do
    fields = %{account_id: policy.account_id, policy_id: policy.id, before: before, after: later}
    record_change(action, fields, actor)

    "policy_" <> verb = Atom.to_string(action)
    by = if actor, do: " by #{actor_name(actor)}", else: ""
    Logger.info("sandboxes: egress policy #{policy.name} of account #{policy.account_id} #{verb}#{by}")
  end

  defp actor_name(nil), do: nil
  defp actor_name(actor), do: Sandboxes.guest_actor(actor, nil)

  defp contents(%EgressPolicy{} = policy),
    do: %{"name" => policy.name, "egress" => policy.egress, "default" => policy.default}

  defp count(account_id), do: Repo.aggregate(from(p in EgressPolicy, where: p.account_id == ^account_id), :count)

  # Every write locks the account's policies in one order, so what it records
  # as the state before is what it replaced.
  defp lock_all(account_id),
    do: Repo.all(from(p in EgressPolicy, where: p.account_id == ^account_id, order_by: p.id, lock: "FOR UPDATE"))

  defp find_or_rollback(policies, id), do: Enum.find(policies, &(&1.id == id)) || Repo.rollback(:egress_policy_not_found)

  defp ok_or_rollback({:ok, policy}), do: policy
  defp ok_or_rollback({:error, changeset}), do: Repo.rollback(changeset)

  # Only one default per account (a partial unique index): becoming the
  # default unsets the previous one first.
  defp replace_default(changeset, policies, actor) do
    if Ecto.Changeset.get_change(changeset, :default) == true do
      for policy <- policies, policy.default, policy.id != changeset.data.id do
        replaced = policy |> Ecto.Changeset.change(default: false) |> Repo.update!()
        record_policy(:policy_updated, replaced, contents(policy), contents(replaced), actor)
      end
    end
  end

  defp stringify(attrs), do: Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
end
