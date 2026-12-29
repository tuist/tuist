defmodule Tuist.TestImpactAnalysis.Baseline do
  @moduledoc """
  A commit coverage-based test selection can diff against: the full runs of
  one scope (repository, scheme, platform) at that commit whose evidence was
  whole, kept #{31} days. Its runs give the checkout's blobs and which tests
  exist; each test's evidence is found by content
  (`Tuist.TestImpactAnalysis.TestEvidence`). This is a PostgreSQL entity.
  """
  use Ecto.Schema

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "test_impact_baselines" do
    field :project_id, :integer
    field :repository_id, :integer
    field :commit_sha, :string
    field :scheme, :string, default: ""
    field :platform, :string, default: ""
    field :git_branch, :string, default: ""
    field :test_run_ids, {:array, Ecto.UUID}, default: []
    # Runs from a dirty checkout: the impact run that recorded its uncommitted files.
    field :dirty_impact_run_id, Ecto.UUID
    # What the run policy reads (`Tuist.TestImpactAnalysis.RunPolicy`): the
    # repository files the runs measured (nil before it was written), and
    # whether one of them recorded test-level evidence, and when the newest
    # of those ran (nil on baselines written before it).
    field :measured_files, :integer
    field :evidence_collected, :boolean, default: false
    field :recorded_at, :utc_datetime_usec
    field :ran_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
