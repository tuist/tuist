defmodule Tuist.Repo.Migrations.AddSandboxAllocationWarmCpuMilli do
  use Ecto.Migration

  def change do
    alter table(:sandbox_nodes) do
      # The CPU request a remote execution worker is kept at for its warm
      # slots; NULL from controllers that predate it.
      add :allocation_warm_cpu_milli, :bigint
    end
  end
end
