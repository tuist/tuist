defmodule Atlas.Accounts.ShadowObligationCheck do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:account_id, :binary_id, autogenerate: false}
  schema "shadow_obligation_checks" do
    field :checked_at, :utc_datetime_usec
    field :gaps, {:array, :string}
    field :conversation_revisions, :map, default: %{}
  end
end
