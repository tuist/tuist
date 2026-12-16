defmodule Tuist.Repo.Migrations.AddArchiveCachedEpochToSandboxes do
  use Ecto.Migration

  def change do
    # The residency epoch of the pause a paused sandbox's archive was
    # uploaded from while its jail stayed on its node as a cache
    # (`Tuist.Sandboxes.Archives`). The jail is a disposable copy of the
    # archive only while the row is still paused in that epoch; NULL for
    # every other row.
    alter table(:sandboxes) do
      add :archive_cached_epoch, :integer
    end
  end
end
