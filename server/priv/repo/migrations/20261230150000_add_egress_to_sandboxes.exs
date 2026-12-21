defmodule Tuist.Repo.Migrations.AddEgressToSandboxes do
  use Ecto.Migration

  def change do
    alter table(:sandboxes) do
      add :egress, :map
    end

    alter table(:sandbox_disk_snapshots) do
      add :egress, :map
    end
  end
end
