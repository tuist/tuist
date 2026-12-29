defmodule Tuist.Repo.Migrations.AddCreatorToSimulators do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Who created a simulator, as `sandboxes` records it: a user, or an account
  # token that names nobody. Shown on the simulator's dashboard page.
  def change do
    alter table(:simulators) do
      # Every existing row is NULL, so there is nothing for validation to scan;
      # new rows are still checked.
      add_if_not_exists :created_by_user_id,
                        references(:users, on_delete: :nilify_all, validate: false)

      add_if_not_exists :created_by_account_token_id,
                        references(:account_tokens,
                          type: :uuid,
                          on_delete: :nilify_all,
                          validate: false
                        )
    end

    # Deleting a user or token nilifies their simulators through these.
    create_if_not_exists index(:simulators, [:created_by_user_id],
                           where: "created_by_user_id IS NOT NULL",
                           concurrently: true
                         )

    create_if_not_exists index(:simulators, [:created_by_account_token_id],
                           where: "created_by_account_token_id IS NOT NULL",
                           concurrently: true
                         )
  end
end
