defmodule Tuist.Sandboxes.EgressChange do
  @moduledoc """
  One change to what an account's sandboxes may reach: a named egress policy
  created, updated or deleted, or a sandbox's own policy replaced
  (`sandbox_updated`), with who made it and the state before and after.
  Written with the change (`Tuist.Sandboxes.EgressPolicies.record_change/3`),
  never updated, and deleted after a year
  (`Tuist.Sandboxes.Workers.PruneEgressChangesWorker`). The policy and
  sandbox IDs have no foreign key, so a row outlives what it names; `actor` is `Tuist.Sandboxes.guest_actor/2`'s
  text, which outlives the user. The ID is a sequence, so ordering by it
  keeps the order of changes made in the same second or transaction.
  """
  use Ecto.Schema

  schema "sandbox_egress_changes" do
    field :action, Ecto.Enum, values: [:policy_created, :policy_updated, :policy_deleted, :sandbox_updated]
    field :actor, :string
    field :policy_id, Ecto.UUID
    field :sandbox_id, Ecto.UUID
    field :before, :map
    field :after, :map

    belongs_to :account, Tuist.Accounts.Account

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
