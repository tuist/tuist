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
  decision (`Tuist.TestImpactAnalysis.RunRecord`), read as this struct.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  embedded_schema do
    field :project_id, :integer
    field :inserted_at, :naive_datetime_usec
    field :head_sha, :string
    field :commit_sha, :string
    field :baseline_sha, :string
    field :baseline_run_ids, {:array, Ecto.UUID}, default: []
    field :git_branch, :string, default: ""
    field :dirty, :boolean, default: false
    field :strategy, :string, default: "coverage"
    field :build_system, :string
    field :platform, :string, default: ""
    field :build_context, {:map, :string}, default: %{}
    field :requested_modules, {:array, :string}, default: []
    field :skipped_modules, {:map, :integer}, default: %{}
    field :outcome, :string
    field :reason, :string, default: ""
    field :matched_path, :string, default: ""
    field :matched_pattern, :string, default: ""
    field :tracked_files, {:array, :string}, default: []
    field :paths, {:array, :string}, default: []
    field :rules_version, :string, default: ""

    field :rule_trace, {:array, :any}, default: []

    # A dirty checkout's uncommitted changes: the changed files its client
    # marked `dirty`, as path, status and blob. Empty on a run read back:
    # `Tuist.TestImpactAnalysis.Storage.dirty_files/2` reads them.
    field :dirty_files, {:array, :any}, default: []

    # For each of `dirty_files`, the checked-out commit's blob of the path
    # (empty when the working tree added it or the client didn't say).
    field :dirty_head_blobs, {:array, :string}, default: []

    # The baseline came from a dirty checkout, so the run's diff was laid over
    # its uncommitted files and stored under the run (`Runs.diff_sha/1`).
    field :baseline_dirty, :boolean, default: false
    # The diff the server took from Git file state (`resolve_baseline`). It's
    # stored; a run recorded while it wasn't reads it from there again
    # (`Tuist.Tests.Selections.get_diff/1`).
    field :server_diff, :boolean, default: false

    # Who created the run, from the request's authentication: the
    # credential's kind (`user`, `project` or `account`), the account of the
    # user it's attributed to (0 when none) and an account token's id.
    field :auth_subject, :string, default: ""
    field :actor_account_id, :integer, default: 0
    field :actor_user_id, :integer
    field :auth_token_id, :string, default: ""

    # The run policy's answer, for a client that asked for it
    # (`Tuist.TestImpactAnalysis.RunPolicy`): the rule that matched and what
    # it decided, as they were when the run asked. Nil for other clients.
    field :policy, :map

    field :requested_count, :integer, default: 0
    field :skipped_count, :integer, default: 0
    field :selected_count, :integer, default: 0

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
      :server_diff,
      :auth_subject,
      :actor_account_id,
      :actor_user_id,
      :auth_token_id,
      :policy,
      :requested_count,
      :skipped_count,
      :selected_count
    ])
    |> validate_required([:id, :project_id, :inserted_at, :head_sha, :commit_sha, :build_system, :outcome])
  end
end
