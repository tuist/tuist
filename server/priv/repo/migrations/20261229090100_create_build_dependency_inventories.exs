defmodule Tuist.Repo.Migrations.CreateBuildDependencyInventories do
  use Ecto.Migration

  def change do
    create table(:build_dependency_inventories, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :build_system, :text, null: false, primary_key: true
      add :build_id, :text, null: false, primary_key: true
      add :inventory, :map, null: false
      add :inserted_at, :timestamptz, null: false
    end
  end
end
