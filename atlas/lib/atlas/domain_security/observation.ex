defmodule Atlas.DomainSecurity.Observation do
  use Atlas.Schema

  schema "domain_observations" do
    field :domain_id, Atlas.UUIDv7
    field :snapshot, :map
    field :events, :map
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
