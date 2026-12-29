defmodule Tuist.Repo.Migrations.AddArchiveTailToSandboxDiskSnapshots do
  use Ecto.Migration

  # Where a disk snapshot archive's disk stream starts when its disks are
  # chunked ahead of it (lazy disks), so a node boots on them while they
  # arrive: `%{"tail_offset" => offset, "tail_sha256" => sha256, "lazy_disks" => true}`.
  def change do
    alter table(:sandbox_disk_snapshots) do
      add_if_not_exists :archive_tail, :map
    end
  end
end
