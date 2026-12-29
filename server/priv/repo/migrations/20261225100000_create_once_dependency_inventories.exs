# All indexes are on tables created in this migration.
# excellent_migrations:safety-assured-for-this-file index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateOnceDependencyInventories do
  use Ecto.Migration

  def change do
    alter table(:once_runs) do
      # Postgres 11+ stores this constant default without rewriting the table.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :dependency_inventory_lost, :boolean, null: false, default: false
    end

    create table(:once_dependency_scopes, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :once_run_id, references(:once_runs, type: :uuid, on_delete: :delete_all), null: false
      add :scope_id, :text, null: false
      add :completion, :map
      add :invalid, :boolean, null: false, default: false
    end

    create unique_index(:once_dependency_scopes, [:once_run_id, :scope_id])

    create table(:once_dependency_receipts, primary_key: false) do
      add :once_run_id, references(:once_runs, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :seq, :bigint, primary_key: true

      add :scope_record_id,
          references(:once_dependency_scopes, type: :uuid, on_delete: :delete_all), null: false

      add :chunk_index, :bigint
    end

    create index(:once_dependency_receipts, [:scope_record_id, :chunk_index])

    create table(:once_dependency_scans, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :once_run_id, references(:once_runs, type: :uuid, on_delete: :delete_all), null: false
      add :coordinate, :map, null: false
      add :status, :text, null: false, default: "pending"
      add :advisories, {:array, :map}, null: false, default: []
      add :database, :text
      add :scanned_at, :timestamptz
      add :next_scan_at, :timestamptz, null: false
    end

    create index(:once_dependency_scans, [:once_run_id])
    create index(:once_dependency_scans, [:next_scan_at, :id])

    create table(:once_dependencies, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :scope_record_id,
          references(:once_dependency_scopes, type: :uuid, on_delete: :delete_all), null: false

      add :namespace, :text, null: false
      add :name, :text, null: false
      add :version, :text, null: false
      add :source_id, :binary, null: false
      add :revision, :text, null: false
      add :osv, :map
      add :scan_id, references(:once_dependency_scans, type: :uuid, on_delete: :nilify_all)
    end

    create index(:once_dependencies, [:scope_record_id, :id])
    create index(:once_dependencies, [:scan_id])
  end
end
