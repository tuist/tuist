defmodule Tuist.Kura.ClaimCeiling do
  @moduledoc """
  A per-account override of how far claim sizing may grow the account's Kura
  claim. Without a row the plan's ceiling in `Tuist.Kura.ClaimSizing` applies.

  Staff set it for an account whose writes need more than its plan's ceiling,
  after checking that every region the account runs in can place the larger
  claim: a claim applies all or nothing across them. Sizing still decides
  whether and when to grow; this only moves where it stops.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Kura.PlacerClaim

  schema "kura_claim_ceilings" do
    field :ceiling, :string
    # The operator handle that set it and why (`Tuist.Kura.PlacerClaims.put_ceiling/4`).
    field :set_by, :string
    field :reason, :string

    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end

  def changeset(ceiling, attrs) do
    ceiling
    |> cast(attrs, [:account_id, :ceiling, :set_by, :reason])
    |> validate_required([:account_id, :ceiling, :set_by, :reason])
    |> PlacerClaim.validate_claim_size(:ceiling)
    |> foreign_key_constraint(:account_id)
    |> unique_constraint(:account_id)
  end
end
