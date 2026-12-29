defmodule Tuist.Repo.Migrations.CreateTestImpactRuns do
  @moduledoc """
  `test_impact_runs`: coverage-based test selection's impact runs
  (`Tuist.TestImpactAnalysis.RunRecord`), each with the decision it made
  (`decision`, the selected tests as positions in its universe), written by
  the runs request and read back seconds later by its shard plan, its shards
  and the fold. ClickHouse keeps a copy while servers on the previous release
  still read it there; runs only it holds are read from it.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create_if_not_exists table(:test_impact_runs, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :head_sha, :string, size: 64, null: false
      add :commit_sha, :string, size: 64, null: false
      add :baseline_sha, :string, size: 64
      add :baseline_run_ids, {:array, :uuid}, null: false, default: []
      add :baseline_dirty, :boolean, null: false, default: false
      add :git_branch, :string, null: false, default: ""
      add :dirty, :boolean, null: false, default: false
      add :strategy, :string, size: 16, null: false, default: "coverage"
      add :build_system, :string, size: 16, null: false
      add :platform, :string, size: 64, null: false, default: ""
      add :build_context, :map, null: false, default: %{}
      add :requested_modules, {:array, :string}, null: false, default: []
      add :skipped_modules, :map, null: false, default: %{}
      add :outcome, :string, size: 16, null: false
      add :reason, :string, size: 64, null: false, default: ""
      add :matched_path, :text, null: false, default: ""
      add :matched_pattern, :text, null: false, default: ""
      add :tracked_files, {:array, :text}, null: false, default: []
      add :paths, {:array, :text}, null: false, default: []
      add :rules_version, :string, size: 16, null: false, default: ""
      add :rule_trace, {:array, :map}, null: false, default: []
      add :dirty_paths, {:array, :text}, null: false, default: []
      add :dirty_statuses, {:array, :string}, size: 1, null: false, default: []
      add :dirty_blobs, {:array, :string}, size: 64, null: false, default: []
      add :dirty_head_blobs, {:array, :string}, size: 64, null: false, default: []
      add :requested_count, :integer, null: false, default: 0
      add :skipped_count, :integer, null: false, default: 0
      add :selected_count, :integer, null: false, default: 0
      add :universe_count, :integer, null: false, default: 0
      add :universe_digest, :binary
      add :decision, :binary
      add :inserted_at, :timestamptz, null: false
    end

    create_if_not_exists index(:test_impact_runs, [:inserted_at], concurrently: true)

    # The daily prune clears a dirty run's files past their retention; once
    # cleared, a run leaves this index, so the prune reads only new ones.
    create_if_not_exists index(:test_impact_runs, [:inserted_at],
                           name: :test_impact_runs_dirty_files_inserted_at_index,
                           where: "dirty_paths <> '{}'",
                           concurrently: true
                         )
  end
end
