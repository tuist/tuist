defmodule Tuist.Repo.Migrations.AddSandboxAllocationDiskGuard do
  use Ecto.Migration

  def up do
    alter table(:sandbox_nodes) do
      # The host carries tuist.dev/disk-guard: its /data is close to the
      # kubelet's eviction threshold, so remote execution VMs are not placed
      # there. NULL from controllers that predate it, read as not held.
      add_if_not_exists :allocation_disk_guard, :boolean
    end
  end

  def down do
    alter table(:sandbox_nodes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :allocation_disk_guard, :boolean
    end
  end
end
