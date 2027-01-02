defmodule Tuist.TestImpactAnalysis.RunRecord do
  @moduledoc """
  An impact run (`Tuist.TestImpactAnalysis.Run`) as PostgreSQL holds it, with
  the decision it made: what its shard plan, its shards and the fold read
  back, seconds to days after the runs request wrote it, so it lives where a
  write is read back whole. A dirty checkout's uncommitted files are four
  parallel arrays (`dirty_paths`, …); the decision is the selected tests, and
  the skipped ones that kept a matched path, as positions in the run's
  universe (`Tuist.TestImpactAnalysis.Decision.encode/1`), checked against
  the universe's size and digest when read. This is a PostgreSQL entity;
  `Tuist.TestImpactAnalysis.Storage` reads it as a `Run`.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "test_impact_runs" do
    field :project_id, :integer
    field :inserted_at, :utc_datetime_usec
    field :head_sha, :string
    field :commit_sha, :string
    field :baseline_sha, :string
    field :baseline_run_ids, {:array, Ecto.UUID}, default: []
    field :baseline_dirty, :boolean, default: false
    field :server_diff, :boolean, default: false
    field :auth_subject, :string, default: ""
    field :actor_account_id, :integer, default: 0
    field :actor_user_id, :integer
    field :auth_token_id, :string, default: ""
    field :git_branch, :string, default: ""
    field :dirty, :boolean, default: false
    field :strategy, :string, default: "coverage"
    field :build_system, :string
    field :platform, :string, default: ""
    field :build_context, :map, default: %{}
    field :requested_modules, {:array, :string}, default: []
    field :skipped_modules, :map, default: %{}
    field :outcome, :string
    field :reason, :string, default: ""
    field :matched_path, :string, default: ""
    field :matched_pattern, :string, default: ""
    field :tracked_files, {:array, :string}, default: []
    field :paths, {:array, :string}, default: []
    field :rules_version, :string, default: ""
    field :rule_trace, {:array, :map}, default: []
    field :dirty_paths, {:array, :string}, default: []
    field :dirty_statuses, {:array, :string}, default: []
    field :dirty_blobs, {:array, :string}, default: []
    field :dirty_head_blobs, {:array, :string}, default: []
    field :policy, :map
    field :requested_count, :integer, default: 0
    field :skipped_count, :integer, default: 0
    field :selected_count, :integer, default: 0
    field :universe_count, :integer, default: 0
    field :universe_digest, :binary
    field :decision, :binary
  end
end
