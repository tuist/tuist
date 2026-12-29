defmodule Tuist.Repo.Migrations.AddHelperPortToSimulators do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The Mac port a simulator's resident helper (`simstream agent`)
  # takes agent actions on. Unique per Mac, like `view_port`.
  def change do
    alter table(:simulators) do
      add_if_not_exists :helper_port, :integer
    end

    create_if_not_exists unique_index(:simulators, [:sandbox_id, :helper_port],
                           where: "helper_port IS NOT NULL",
                           concurrently: true
                         )
  end
end
