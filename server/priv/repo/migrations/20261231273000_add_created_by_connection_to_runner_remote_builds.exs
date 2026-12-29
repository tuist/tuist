defmodule Tuist.Repo.Migrations.AddCreatedByConnectionToRunnerRemoteBuilds do
  use Ecto.Migration

  def change do
    alter table(:runner_remote_builds) do
      add :created_by_connection, :map
    end
  end
end
