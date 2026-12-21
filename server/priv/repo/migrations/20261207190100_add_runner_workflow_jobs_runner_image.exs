defmodule Tuist.Repo.Migrations.AddRunnerWorkflowJobsRunnerImage do
  use Ecto.Migration

  # The OCI image a queued job runs, for jobs whose runner profile selects an
  # account image (`Tuist.Runners.Profile.account_image_id`). Those jobs queue
  # on a shared `-images` pool whose runner Pods each run one job's image, so
  # dispatch hands a Pod only jobs of its own image. NULL for every other job.
  # Nullable and without a default, so adding it is a catalog-only change.
  def change do
    alter table(:runner_workflow_jobs) do
      add :runner_image, :text
    end
  end
end
