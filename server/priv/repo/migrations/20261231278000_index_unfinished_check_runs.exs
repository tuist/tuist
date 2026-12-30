defmodule Tuist.Repo.Migrations.IndexUnfinishedCheckRuns do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:check_runs, [:updated_at],
             where: "status IN ('planning', 'running')",
             name: :check_runs_unfinished_index,
             concurrently: true
           )
  end
end
