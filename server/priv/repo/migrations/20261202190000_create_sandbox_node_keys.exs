defmodule Tuist.Repo.Migrations.CreateSandboxNodeKeys do
  use Ecto.Migration

  def change do
    create table(:sandbox_node_keys, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :node_name, :string, null: false
      add :version, :integer, null: false
      add :share, :map, null: false

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:sandbox_node_keys, [:node_name, :version])
  end
end
