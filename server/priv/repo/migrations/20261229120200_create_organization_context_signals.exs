defmodule Tuist.Repo.Migrations.CreateOrganizationContextSignals do
  use Ecto.Migration

  def change do
    create table(:organization_context_signals, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all), primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :ci_runs, :bigint, null: false
      add :flaky, :bigint, null: false
      add :slow, :bigint, null: false
      add :sharded, :bigint, null: false
      add :clean_builds, :bigint, null: false
      add :uncached, :bigint, null: false
      add :cached, :bigint, null: false
      add :refreshed_at, :timestamptz, null: false
    end

    # The table is empty and invisible to other sessions until this transaction commits.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:organization_context_signals, [:account_id])
  end
end
