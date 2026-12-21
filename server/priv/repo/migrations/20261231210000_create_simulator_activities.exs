defmodule Tuist.Repo.Migrations.CreateSimulatorActivities do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # What agents and people did to a cloud simulator, for the timeline on its
  # dashboard page (`Tuist.Sandboxes.Simulators.record_activity/3`). Rows go
  # with their simulator.
  def change do
    create_if_not_exists table(:simulator_activities, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :simulator_id, references(:simulators, type: :uuid, on_delete: :delete_all), null: false
      add :action, :string, null: false
      add :source, :string, null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :account_token_id, references(:account_tokens, type: :uuid, on_delete: :nilify_all)
      add :details, :map, null: false, default: %{}
      add :error_code, :string
      add :inserted_at, :timestamptz, null: false
    end

    create_if_not_exists index(:simulator_activities, [:simulator_id, :inserted_at],
                           concurrently: true
                         )

    # Deleting a user or token nilifies their activity through these.
    create_if_not_exists index(:simulator_activities, [:user_id],
                           where: "user_id IS NOT NULL",
                           concurrently: true
                         )

    create_if_not_exists index(:simulator_activities, [:account_token_id],
                           where: "account_token_id IS NOT NULL",
                           concurrently: true
                         )
  end
end
