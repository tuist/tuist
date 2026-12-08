defmodule Tuist.Repo.Migrations.CreateRunnerImageRollouts do
  @moduledoc """
  Durable control-plane state for wave-based rollouts of macOS runner image
  releases (`Tuist.Runners.ImageRollouts`), modelled on `kura_rollouts`.

  `runner_image_rollouts` is one rollout of one `runner-image@` release; at
  most one is non-terminal at a time (partial unique index).
  `runner_image_rollout_lines` holds one row per catalog line the release
  moves: its baseline and target images, when hosts staged the target, the
  line probe's result and when the line was promoted.
  `runner_image_rollout_wave_assignments` freezes the account -> wave
  grouping at creation, and `runner_image_rollout_events` is the audit trail.
  """
  use Ecto.Migration

  def change do
    create table(:runner_image_rollouts, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :release, :string, null: false
      # 0 running, 1 paused, 2 completed, 3 aborted, 4 superseded
      add :status, :integer, null: false, default: 0
      # 0 progressive, 1 expedited
      add :mode, :integer, null: false, default: 0
      add :current_wave, :integer, null: false, default: 0
      add :wave_started_at, :timestamptz
      add :wave_healthy_since, :timestamptz
      add :paused_at, :timestamptz
      add :pause_reason, :text
      add :completed_at, :timestamptz

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:runner_image_rollouts, :runner_image_rollouts_status_valid,
             check: "status IN (0, 1, 2, 3, 4)"
           )

    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:runner_image_rollouts, :runner_image_rollouts_mode_valid,
             check: "mode IN (0, 1)"
           )

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_image_rollouts, ["(1)"],
             name: :runner_image_rollouts_single_active_index,
             where: "status IN (0, 1)"
           )

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollouts, [:release, :inserted_at])

    create table(:runner_image_rollout_lines, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :runner_image_rollout_id,
          references(:runner_image_rollouts, type: :binary_id, on_delete: :delete_all),
          null: false

      # The line's key as the candidate records name it, e.g. `bundle-27.stacked`.
      add :line, :string, null: false
      add :candidate_pool, :string, null: false
      add :baseline_image, :string
      add :target_image, :string, null: false
      add :staged_at, :timestamptz
      # 0 pending, 1 passed, 2 failed
      add :probe_status, :integer, null: false, default: 0
      add :probe_url, :text
      add :probed_at, :timestamptz
      add :skipped_reason, :text
      add :promoted_at, :timestamptz

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:runner_image_rollout_lines, :runner_image_rollout_lines_probe_status_valid,
             check: "probe_status IN (0, 1, 2)"
           )

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_image_rollout_lines, [:runner_image_rollout_id, :line])

    create table(:runner_image_rollout_wave_assignments, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :runner_image_rollout_id,
          references(:runner_image_rollouts, type: :binary_id, on_delete: :delete_all),
          null: false

      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :wave, :integer, null: false

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_image_rollout_wave_assignments, [
             :runner_image_rollout_id,
             :account_id
           ])

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollout_wave_assignments, [:runner_image_rollout_id, :wave])

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollout_wave_assignments, [:account_id])

    create table(:runner_image_rollout_events, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :runner_image_rollout_id,
          references(:runner_image_rollouts, type: :binary_id, on_delete: :delete_all),
          null: false

      add :action, :string, null: false
      add :actor, :string, null: false
      add :reason, :text
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:runner_image_rollout_events, [:runner_image_rollout_id, :inserted_at])
  end
end
