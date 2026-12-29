defmodule Tuist.Repo.Migrations.AddCandidatePoolLifecycleToRunnerImageRolloutLines do
  @moduledoc """
  When the server created a rollout line's candidate RunnerPool and when it
  deleted it again (`Tuist.Runners.ImageRollouts`). A pool is open between
  the two; dispatch and claims look the open ones up
  (`Tuist.Runners.Catalog.candidate_pool_name/1`).
  """
  use Ecto.Migration

  def change do
    alter table(:runner_image_rollout_lines) do
      add :candidate_opened_at, :timestamptz
      add :candidate_closed_at, :timestamptz
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollout_lines, [:candidate_pool],
             where: "candidate_opened_at IS NOT NULL AND candidate_closed_at IS NULL",
             name: :runner_image_rollout_lines_open_candidates_index
           )
  end
end
