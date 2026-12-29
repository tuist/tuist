defmodule Tuist.Repo.Migrations.AddSavedCopyToSimulators do
  use Ecto.Migration

  # An idle iOS simulator is paused (`Tuist.Sandboxes.Simulators.reap/0`): its
  # device is saved to the account's storage and taken off its Mac. `paused_at`
  # is when, and `saved_bytes` the size of the saved copy. Both are null while
  # the simulator is on a Mac.
  def change do
    alter table(:simulators) do
      add :paused_at, :timestamptz
      add :saved_bytes, :bigint
    end
  end
end
