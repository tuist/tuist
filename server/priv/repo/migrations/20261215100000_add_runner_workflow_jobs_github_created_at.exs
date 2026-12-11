defmodule Tuist.Repo.Migrations.AddRunnerWorkflowJobsGithubCreatedAt do
  use Ecto.Migration

  def change do
    # Nullable with no default, so PostgreSQL records it in table metadata
    # without rewriting existing rows.
    alter table(:runner_workflow_jobs) do
      add :github_created_at, :timestamptz
    end
  end
end
