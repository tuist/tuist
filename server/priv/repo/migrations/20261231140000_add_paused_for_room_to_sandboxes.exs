defmodule Tuist.Repo.Migrations.AddPausedForRoomToSandboxes do
  use Ecto.Migration

  # Whether the sandbox's latest pause was made to free memory for another
  # placement on its node (`Capacity.reclaim_one/2`). The room a node holds
  # for recently paused sandboxes' resumes leaves those out: their memory is
  # what the placement paused them for. NULL, on rows from before it, reads
  # as false.
  def change do
    alter table(:sandboxes) do
      add_if_not_exists :paused_for_room, :boolean
    end
  end
end
