defmodule LuftServer.Repo.Migrations.CreateAttentionHomes do
  use Ecto.Migration

  def change do
    create table(:home_states, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, :bigint, null: false
      add :user_id, :bigint, null: false
      add :requested_generation, :bigint, null: false, default: 0
      add :completed_generation, :bigint, null: false, default: 0
      add :requested_at, :timestamptz
      add :failed_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    create unique_index(:home_states, [:account_id, :user_id])

    create table(:home_snapshots, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :state_id, references(:home_states, type: :uuid, on_delete: :delete_all), null: false
      add :generation, :bigint, null: false
      add :recipe_version, :integer, null: false
      add :items, {:array, :map}, null: false, default: []
      add :sources, {:array, :map}, null: false, default: []
      add :generated_at, :timestamptz, null: false
      add :expires_at, :timestamptz, null: false
    end

    create unique_index(:home_snapshots, [:state_id])
  end
end
