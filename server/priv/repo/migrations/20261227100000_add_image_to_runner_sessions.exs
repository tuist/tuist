defmodule Tuist.Repo.Migrations.AddImageToRunnerSessions do
  @moduledoc """
  The runner image the session's Pod ran, read from its runner container at
  dispatch. After a promotion the line's idle Pods keep their old image for
  a while, so the post-promotion check of runner image rollouts
  (`Tuist.Runners.ImageRollouts`) attributes a job to an image by this, not
  by its pool.
  """
  use Ecto.Migration

  def change do
    alter table(:runner_sessions) do
      add :image, :text
    end
  end
end
