defmodule Tuist.Tests.CoverageReport do
  @moduledoc """
  A test run's published coverage: its totals merged across the shards
  reported so far, with what measured them (as `Tuist.Tests.CoverageRun`
  describes), and the report of each shard they cover (`report_shards`,
  `report_inserted_at`: the `inserted_at` its `coverage_run_files` rows
  share). `Tuist.Tests.Coverage.Workers.TotalsWorker` writes it once every
  ClickHouse replica holds those reports' rows, and a newer computation
  replaces it only when it ranks higher (`version`), so whichever replica a
  reader of the pinned rows hits holds them.

  This is the ledger every reader finds a run's coverage through: a commit's
  fold, coverage-based test selection, carry and the run page. ClickHouse's
  `coverage_runs` keeps an analytics copy. This is a PostgreSQL entity.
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
    field :inserted_at, :utc_datetime_usec
  end
end
