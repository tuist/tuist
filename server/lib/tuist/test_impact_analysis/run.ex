defmodule Tuist.TestImpactAnalysis.Run do
  @moduledoc """
  The selection coverage-based test selection made for one `tuist test`
  invocation: the commits and diff it used, its scope, the outcome (`selected`,
  or `fallback` when the run continued as default selective testing) and why,
  the trace of the rules that decided it, and the counts. `tracked_files`
  are the patterns the project configured on top of its build system's
  defaults (`Tuist.TestImpactAnalysis.TrackedFiles`), and `matched_pattern`
  the one a `tracked_file_changed` fallback's `matched_path` matched. The counts cover
  every test module in scope: `skipped_modules` maps each module the client
  skipped because its hash matched to its number of tests in the baseline,
  and those tests count as requested and skipped. Shard plans and test runs
  point to it; it knows nothing about either. PostgreSQL holds it with its
  decision (`Tuist.TestImpactAnalysis.RunRecord`), read as this struct. The
  ClickHouse table it names holds the runs written before, which nothing
  reads any more.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "test_impact_runs" do
    field :project_id, Ch, type: "Int64"
    field :inserted_at, Ch, type: "DateTime64(6)"
    field :head_sha, Ch, type: "String"
    field :commit_sha, Ch, type: "String"
    field :baseline_sha, Ch, type: "Nullable(String)"
    field :baseline_run_ids, Ch, type: "Array(UUID)", default: []
    field :git_branch, Ch, type: "String", default: ""
    field :dirty, :boolean, default: false
    field :strategy, Ch, type: "LowCardinality(String)", default: "coverage"
    field :build_system, Ch, type: "LowCardinality(String)"
    field :platform, Ch, type: "LowCardinality(String)", default: ""
    field :build_context, Ch, type: "Map(LowCardinality(String), String)", default: %{}
    field :requested_modules, Ch, type: "Array(LowCardinality(String))", default: []
    field :skipped_modules, Ch, type: "Map(LowCardinality(String), UInt32)", default: %{}
    field :outcome, Ch, type: "LowCardinality(String)"
    field :reason, Ch, type: "LowCardinality(String)", default: ""
    field :matched_path, Ch, type: "String", default: ""
    field :matched_pattern, Ch, type: "String", default: ""
    field :tracked_files, Ch, type: "Array(String)", default: []
    field :paths, Ch, type: "Array(String)", default: []
    field :rules_version, Ch, type: "LowCardinality(String)", default: ""

    field :rule_trace, Ch,
      type: "Array(Tuple(LowCardinality(String), UInt32, UInt32, LowCardinality(String)))",
      default: []

    # A dirty checkout's uncommitted changes: the changed files its client
    # marked `dirty`, as path, status and blob. Kept for the file retention,
    # and left out of queries unless selected, since lists never need it.
    field :dirty_files, Ch,
      type: "Array(Tuple(String, LowCardinality(String), String))",
      default: [],
      load_in_query: false

    # For each of `dirty_files`, the checked-out commit's blob of the path
    # (empty when the working tree added it or the client didn't say).
    field :dirty_head_blobs, Ch, type: "Array(String)", default: [], load_in_query: false

    # The baseline came from a dirty checkout, so the run's diff was laid over
    # its uncommitted files and stored under the run (`Runs.diff_sha/1`).
    field :baseline_dirty, :boolean, default: false

    field :requested_count, Ch, type: "UInt32", default: 0
    field :skipped_count, Ch, type: "UInt32", default: 0
    field :selected_count, Ch, type: "UInt32", default: 0

    # The decision (`Tuist.TestImpactAnalysis.Decision.encode/1`), from the
    # PostgreSQL row (`Tuist.TestImpactAnalysis.RunRecord`).
    field :universe_count, :integer, virtual: true, default: 0
    field :universe_digest, :binary, virtual: true
    field :decision, :binary, virtual: true
    # The groups the decision stored (`Decision.stored_groups/1`): nil until
    # read, `:error` when it stored none or its universe changed.
    field :selected_tests, :any, virtual: true
  end

  def create_changeset(run \\ %__MODULE__{}, attrs) do
    run
    |> cast(attrs, [
      :id,
      :project_id,
      :inserted_at,
      :head_sha,
      :commit_sha,
      :baseline_sha,
      :baseline_run_ids,
      :git_branch,
      :dirty,
      :strategy,
      :build_system,
      :platform,
      :build_context,
      :requested_modules,
      :skipped_modules,
      :outcome,
      :reason,
      :matched_path,
      :matched_pattern,
      :tracked_files,
      :paths,
      :rules_version,
      :rule_trace,
      :dirty_files,
      :dirty_head_blobs,
      :baseline_dirty,
      :requested_count,
      :skipped_count,
      :selected_count
    ])
    |> validate_required([:id, :project_id, :inserted_at, :head_sha, :commit_sha, :build_system, :outcome])
  end
end
