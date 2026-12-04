defmodule Tuist.Repo.Migrations.EnqueueTestRunSelectionsDurationBackfill do
  @moduledoc """
  Queues `test_run_selections` to be recorded again for the test runs that
  point to an impact run (`Tuist.Tests.Workers.RunSelectionsBackfillWorker`
  in its `impact_runs` phase), so their rows gain the estimated duration of
  the tests they avoided (`avoided_duration_by`) back to when coverage-based
  selection was adopted. Only on a server that has projects.
  """
  use Ecto.Migration

  import Ecto.Query

  def up do
    if repo().exists?(from(p in "projects", select: 1)) do
      now = NaiveDateTime.utc_now()

      repo().insert_all("oban_jobs", [
        %{
          state: "available",
          queue: "default",
          worker: "Tuist.Tests.Workers.RunSelectionsBackfillWorker",
          args: %{phase: "impact_runs"},
          max_attempts: 20,
          inserted_at: now,
          scheduled_at: now
        }
      ])
    end
  end

  def down, do: :ok
end
