defmodule Tuist.Repo.Migrations.AddArchiveSealToSandboxes do
  use Ecto.Migration

  def change do
    # The tenant key version and ID an archive was sealed with on its node
    # (`Tuist.Sandboxes.Archives`); NULL for an unsealed archive.
    alter table(:sandboxes) do
      add :archive_seal, :map
    end

    alter table(:sandbox_disk_snapshots) do
      add :archive_seal, :map
    end
  end
end
