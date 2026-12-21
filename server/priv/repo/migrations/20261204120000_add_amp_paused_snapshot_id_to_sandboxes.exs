defmodule Tuist.Repo.Migrations.AddAmpPausedSnapshotIdToSandboxes do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    # The Amp project snapshot ID (`ORB_SNAPSHOT_ID`) an Orb last paused with,
    # recorded instead of saving its disks when the Orb's repository has a
    # `[sandbox.linux]` prebuild (`Tuist.Sandboxes.AmpOrbs`). A spawn naming
    # that ID finds the repository here, in `repository`, and boots from the
    # repository's prebuild. NULL for every other row.
    alter table(:sandboxes) do
      add :amp_paused_snapshot_id, :string
    end

    create index(:sandboxes, [:account_id, :amp_paused_snapshot_id],
             where: "amp_paused_snapshot_id IS NOT NULL",
             concurrently: true
           )
  end
end
