defmodule Tuist.Repo.Migrations.AddSetByAndReasonToKuraClaimCeilings do
  use Ecto.Migration

  # Who raised an account's ceiling and why, like `kura_claim_proposals.resolved_by`.
  # Nullable: the rows set before these columns have neither.
  def change do
    alter table(:kura_claim_ceilings) do
      add :set_by, :string
      add :reason, :text
    end
  end
end
