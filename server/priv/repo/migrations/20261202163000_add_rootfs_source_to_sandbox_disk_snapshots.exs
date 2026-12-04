defmodule Tuist.Repo.Migrations.AddRootfsSourceToSandboxDiskSnapshots do
  use Ecto.Migration

  def change do
    alter table(:sandbox_disk_snapshots) do
      add :rootfs_source, :text
    end
  end
end
