defmodule Tuist.Accounts.AuditEvent do
  @moduledoc """
  An append-only record of a security-relevant change to an account's
  configuration: who changed which trust policy, webhook endpoint or account
  image, and how. It never holds secrets: no signing secrets, tokens or grants.
  """
  use Ecto.Schema

  import Ecto.Changeset

  schema "account_audit_events" do
    field :account_id, :integer
    field :action, :string
    field :resource_type, :string
    field :resource_id, :string
    field :actor, :map
    field :metadata, :map, default: %{}

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:account_id, :action, :resource_type, :resource_id, :actor, :metadata])
    |> validate_required([:account_id, :action, :resource_type, :resource_id, :actor])
  end
end
