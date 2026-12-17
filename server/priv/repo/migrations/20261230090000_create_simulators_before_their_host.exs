defmodule Tuist.Repo.Migrations.CreateSimulatorsBeforeTheirHost do
  use Ecto.Migration

  # A simulator's row is inserted before a host is chosen, so a create can
  # answer while it waits for room (`Tuist.Sandboxes.Simulators.create/3`),
  # and a create that failed meanwhile keeps its row, `failed` with the
  # reason, for the caller polling it.
  def change do
    execute "ALTER TABLE simulators ALTER COLUMN sandbox_id DROP NOT NULL",
            "ALTER TABLE simulators ALTER COLUMN sandbox_id SET NOT NULL"

    alter table(:simulators) do
      add :error_code, :text
      add :error_message, :text
    end
  end
end
