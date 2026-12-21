defmodule Tuist.Repo.Migrations.AddPlatformToRunnerImageRollouts do
  @moduledoc """
  Which runner image a rollout moves (`Tuist.Runners.ImageRollouts`): 0 the
  macOS `runner-image@` releases, 1 the Linux `linux-runner-image@` ones.
  At most one rollout per platform is non-terminal, so a Linux release no
  longer supersedes a macOS rollout. Existing rows are macOS rollouts.
  """
  use Ecto.Migration

  def change do
    # A constant default rewrites no rows on PostgreSQL 11 and later.
    alter table(:runner_image_rollouts) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :platform, :integer, null: false, default: 0
    end

    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:runner_image_rollouts, :runner_image_rollouts_platform_valid,
             check: "platform IN (0, 1)"
           )

    # The table holds one row per release, so building it in the transaction
    # blocks nothing.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_image_rollouts, [:platform],
             name: :runner_image_rollouts_single_active_per_platform_index,
             where: "status IN (0, 1)"
           )

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    drop unique_index(:runner_image_rollouts, ["(1)"],
           name: :runner_image_rollouts_single_active_index,
           where: "status IN (0, 1)"
         )
  end
end
