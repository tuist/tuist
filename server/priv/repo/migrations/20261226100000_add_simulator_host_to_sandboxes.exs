defmodule Tuist.Repo.Migrations.AddSimulatorHostToSandboxes do
  use Ecto.Migration

  def change do
    alter table(:sandboxes) do
      add :simulator_host, :boolean, null: false, default: false
    end
  end
end
