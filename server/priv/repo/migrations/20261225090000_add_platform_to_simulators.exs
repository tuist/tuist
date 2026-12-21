defmodule Tuist.Repo.Migrations.AddPlatformToSimulators do
  use Ecto.Migration

  # A cloud simulator is an iOS simulator on a Mac or an Android emulator on
  # a Linux sandbox (`Tuist.Sandboxes.Simulators`). Existing rows are iOS.
  # Postgres 11+ stores a constant default without rewriting the table.
  def change do
    alter table(:simulators) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :platform, :string, null: false, default: "ios"
    end
  end
end
