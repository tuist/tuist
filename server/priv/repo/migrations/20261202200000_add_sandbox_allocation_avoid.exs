defmodule Tuist.Repo.Migrations.AddSandboxAllocationAvoid do
  use Ecto.Migration

  def up do
    alter table(:sandbox_nodes) do
      # The runners controller keeps the host whole for a protected warm
      # floor: placement uses it only when no other node can take the work.
      # NULL from controllers that predate it, read as not avoided.
      # Staging ran this migration as 20261202190000 before it was renumbered
      # off the sandbox_node_keys collision, so the column may already exist.
      add_if_not_exists :allocation_avoid, :boolean
    end
  end

  def down do
    alter table(:sandbox_nodes) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :allocation_avoid, :boolean
    end
  end
end
