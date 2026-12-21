defmodule Tuist.Repo.Migrations.AllowUnownedWarmSimulatorHosts do
  @moduledoc """
  Warm Android emulators (`Tuist.Sandboxes.Simulators.refill_warm/0`) boot
  before any account claims them, so their simulator, host sandbox and
  emulator command rows have no account until then. Dropping NOT NULL
  changes the catalog only, without rewriting or scanning the tables.
  Rolling back fails while such rows exist.
  """
  use Ecto.Migration

  def change do
    for table <- [:sandboxes, :simulators, :sandbox_commands] do
      alter table(table) do
        # credo:disable-for-next-line ExcellentMigrations.CredoCheck.MigrationsSafety
        modify :account_id, :bigint, null: true, from: {:bigint, null: false}
      end
    end
  end
end
