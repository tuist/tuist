defmodule Tuist.Repo.Migrations.AddRunnerSessionsImageIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:runner_sessions, [:image, :started_at],
             where: "image IS NOT NULL",
             concurrently: true
           )
  end
end
