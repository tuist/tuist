defmodule Tuist.Repo.Migrations.CreateSimulatorArtifacts do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # One row per screenshot or recording kept from a cloud simulator
  # (`Tuist.Sandboxes.SimulatorArtifacts`). It outlives the `simulators` row,
  # which is deleted with the simulator, so it names the simulator without a
  # foreign key and keeps what its dashboard page shows of it.
  def change do
    create table(:simulator_artifacts, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :simulator_id, :uuid, null: false
      add :platform, :string, null: false
      add :device_type, :text, null: false
      add :kind, :string, null: false
      add :content_type, :string, null: false
      add :size_bytes, :bigint, null: false
      add :width, :integer
      add :height, :integer
      add :inserted_at, :timestamptz, null: false
    end

    create index(:simulator_artifacts, [:account_id, :simulator_id, :inserted_at],
             concurrently: true
           )

    create index(:simulator_artifacts, [:inserted_at], concurrently: true)
  end
end
