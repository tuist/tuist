defmodule Tuist.Repo.Migrations.AddMemoryToSandboxDiskSnapshots do
  use Ecto.Migration

  # A Linux disk snapshot saved with its source's memory image: the shape
  # (`vcpus`, `memory_mb`) a sandbox created from it restores into, and what
  # the image allocates on its node (`memory_bytes`). Nil for disk-only ones.
  def change do
    alter table(:sandbox_disk_snapshots) do
      add_if_not_exists :vcpus, :integer
      add_if_not_exists :memory_mb, :integer
      add_if_not_exists :memory_bytes, :bigint
    end
  end
end
