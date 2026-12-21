defmodule Tuist.Repo.Migrations.AddWatchToRunnerImageRolloutLines do
  @moduledoc """
  The post-promotion check of a runner image rollout line
  (`Tuist.Runners.ImageRollouts`): for a day after promotion the line's jobs
  on the target image are compared with the same accounts' jobs on the line
  the week before. `watch_status` is 0 watching, 1 cleared, 2 regressed (the
  previous image could not be put back, so an operator was alerted) and 3
  reverted (the line was re-pinned to its baseline). NULL before promotion.
  `watch_checked_at` is the last comparison.
  """
  use Ecto.Migration

  def change do
    alter table(:runner_image_rollout_lines) do
      add :watch_status, :integer
      add :watch_checked_at, :timestamptz
      add :watch_ended_at, :timestamptz
    end

    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:runner_image_rollout_lines, :runner_image_rollout_lines_watch_status_valid,
             check: "watch_status IN (0, 1, 2, 3)"
           )

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollout_lines, [:target_image], where: "watch_status = 3")
  end
end
