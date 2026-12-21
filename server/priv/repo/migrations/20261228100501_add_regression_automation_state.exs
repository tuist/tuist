defmodule Tuist.Repo.Migrations.AddRegressionAutomationState do
  use Ecto.Migration

  def change do
    # Keep the marker even after deleting an automation. A cascading or
    # nullifying FK would destroy history or silently restart legacy sends.
    alter table(:alert_rules) do
      add :migrated_automation_id, :uuid
    end

    create table(:automation_regression_states, primary_key: false) do
      add :alert_id, references(:automation_alerts, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :legacy_rule_id, :uuid
      add :generation, :integer, null: false
      add :sequence, :bigint, null: false
      add :active, :boolean, null: false
      add :last_triggered_at, :timestamptz
    end
  end
end
