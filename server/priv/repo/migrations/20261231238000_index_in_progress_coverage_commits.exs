defmodule Tuist.Repo.Migrations.IndexInProgressCoverageCommits do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:coverage_commits, [:updated_at],
             name: :coverage_commits_in_progress_index,
             where: "NOT complete",
             concurrently: true
           )
  end
end
