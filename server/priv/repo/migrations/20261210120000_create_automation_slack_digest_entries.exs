defmodule Tuist.Repo.Migrations.CreateAutomationSlackDigestEntries do
  use Ecto.Migration

  def change do
    create table(:automation_slack_digest_entries, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :alert_id, references(:automation_alerts, type: :uuid, on_delete: :delete_all),
        null: false

      add :channel, :string, null: false
      add :phase, :string, null: false
      add :test_case_id, :uuid, null: false
      add :test_case_name, :text, null: false
      add :module_name, :text, null: false
      add :suite_name, :text

      timestamps(type: :timestamptz, updated_at: false)
    end

    # The table is created empty immediately above, so a non-concurrent index cannot block application writes.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:automation_slack_digest_entries, [:alert_id])
  end
end
