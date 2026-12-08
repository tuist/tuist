defmodule LuftServer.Repo.Migrations.AddOpenerToHomeSnapshots do
  use Ecto.Migration

  def change do
    alter table(:home_snapshots) do
      add :opener, :text
    end
  end
end
