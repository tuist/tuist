defmodule Tuist.Repo.Migrations.AddViewPortToSimulators do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The port simstream serves a simulator's live view on, on its Mac. Unique
  # per Mac, so two simulators sharing one never serve on the same port.
  def change do
    alter table(:simulators) do
      add_if_not_exists :view_port, :integer
    end

    create_if_not_exists unique_index(:simulators, [:sandbox_id, :view_port],
                           where: "view_port IS NOT NULL",
                           concurrently: true
                         )
  end
end
