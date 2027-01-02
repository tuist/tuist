defmodule Atlas.Repo.Migrations.CreateShadowObligations do
  use Ecto.Migration

  def change do
    create table(:shadow_obligations, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :source_key, :text, null: false
      add :action, :text, null: false
      add :evidence, :map, null: false
      add :deadline, :date
      add :check_on, :date
      add :state, :text, null: false
      add :reason, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:shadow_obligations, [:account_id, :source_key])

    create table(:shadow_obligation_checks, primary_key: false) do
      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :checked_at, :utc_datetime_usec, null: false
      add :gaps, {:array, :text}, null: false
    end
  end
end
