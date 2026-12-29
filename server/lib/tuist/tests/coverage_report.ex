defmodule Tuist.Tests.CoverageReport do
  @moduledoc """
  A test run's published coverage: its totals merged across the shards
  reported so far, with what measured them: the build system, the coverage
  tool and its version, the repository's Git object format, the scheme (the
  configuration the figures belong to) and the platform the tests ran on,
  which coverage-based test selection matches baselines by, the project's
  coverage `paths` (`Tuist.Tests.Coverage.Scope`) the run was stored under,
  and how many files the reports listed, test files included (what says a
  run gathered coverage when its product code all came prebuilt and no
  product line was measured). `version` ranks a computation by how many
  shards it included, then by the newest report it saw, and
  `report_shards`/`report_inserted_at` pin the report of each shard the
  totals cover (the `inserted_at` its `coverage_run_files` rows share).
  The run's own `ran_at`, `git_branch`, `pull_request_number` and
  `git_dirty` are what the coverage runs lists order and filter by; rows
  written before them got them from `test_runs`
  (`Tuist.Tests.Coverage.Workers.ReportsBackfillWorker`). `Tuist.Tests.Coverage.Workers.TotalsWorker` writes it once every
  ClickHouse replica holds those reports' rows, and a newer computation
  replaces it only when it ranks higher (`version`), so whichever replica a
  reader of the pinned rows hits holds them.

  This is the ledger every reader finds a run's coverage through: a commit's
  fold, coverage-based test selection, carry, the run page and the runs
  lists. This is a PostgreSQL entity.
  """
  use Ecto.Schema

  @primary_key false
  schema "coverage_reports" do
    field :project_id, :integer, primary_key: true
    field :test_run_id, Ecto.UUID, primary_key: true
    field :git_commit_sha, :string
    field :build_system, :string
    field :coverage_tool, :string
    field :coverage_tool_version, :string
    field :git_object_format, :string
    field :scheme, :string
    field :platform, :string
    field :paths, {:array, :string}
    field :covered_lines, :integer
    field :executable_lines, :integer
    field :partial, :boolean
    field :files, :integer
    field :version, :integer
    field :report_shards, {:array, :integer}
    field :report_inserted_at, {:array, :utc_datetime_usec}
    field :ran_at, :utc_datetime_usec
    field :git_branch, :string
    field :pull_request_number, :integer
    field :git_dirty, :boolean
    field :inserted_at, :utc_datetime_usec
  end
end
