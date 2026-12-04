defmodule Tuist.Repo.Migrations.CreateKuraClaimCeilings do
  use Ecto.Migration

  # How far claim sizing may grow one account's Kura claim, when its plan's
  # ceiling is the wrong answer for it. The plan ceiling bounds what sizing does
  # unattended; an account whose write rate needs more is raised here by staff,
  # once they have checked that every region it runs in can place the larger
  # claim. Absence of the row is the normal state and means "the plan decides",
  # so there is no default row and no backfill.
  #
  # Its own table rather than a column on `kura_placer_claims`: that row's
  # `updated_at` is when sizing last resized the account, and every growth rung
  # reads only the days after it, so setting a ceiling there would restart the
  # evidence the next growth needs.
  def change do
    create table(:kura_claim_ceilings) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :ceiling, :string, null: false

      timestamps(type: :timestamptz)
    end

    # The table is new and empty, so building its unique index inline cannot block writes.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:kura_claim_ceilings, [:account_id])
  end
end
