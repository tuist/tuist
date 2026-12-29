defmodule Tuist.Repo.Migrations.AddCachedCheckoutsToRunnerAPIJobs do
  use Ecto.Migration

  def change do
    alter table(:runner_api_jobs) do
      # The repository's default branch as the caller names it: a job whose ref
      # is `refs/heads/<default_branch>` moves its cached checkout's master.
      add :default_branch, :string
      # A constant default is stored in the catalog (PostgreSQL 11+): no rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :cached_checkout, :boolean, null: false, default: true
    end

    alter table(:runner_cache_volumes) do
      # The HTTPS URL an API job's checkout volume clones from, which hosts
      # restore its master with. GitHub volumes build it from `repository`.
      add :clone_url, :string, size: 2048
    end
  end
end
