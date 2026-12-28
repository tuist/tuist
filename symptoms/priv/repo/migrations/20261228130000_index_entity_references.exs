defmodule Symptoms.Repo.Migrations.IndexEntityReferences do
  @moduledoc false
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Deleting a stale entity cascades through these foreign keys; without an
  # index leading with the column, each deleted entity scans the table.
  def change do
    create index(:source_entities, [:entity_id], concurrently: true)
    create index(:edges, [:caller_id], concurrently: true)
    create index(:edges, [:callee_id], concurrently: true)
    create index(:version_tests, [:entity_id], concurrently: true)
    create index(:symptoms, [:entity_id], where: "entity_id IS NOT NULL", concurrently: true)
  end
end
