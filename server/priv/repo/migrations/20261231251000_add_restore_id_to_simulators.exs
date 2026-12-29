defmodule Tuist.Repo.Migrations.AddRestoreIdToSimulators do
  use Ecto.Migration

  # Names the restore that owns a `resuming` simulator, so another server can
  # take over one whose server stopped
  # (`Tuist.Sandboxes.Simulators.reap/0`). Null in every other state.
  def change do
    alter table(:simulators) do
      add :restore_id, :uuid
    end
  end
end
