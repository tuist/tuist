defmodule Tuist.TestImpactAnalysis.DiffRecord do
  @moduledoc """
  The files that changed between a coverage-based selection's baseline and
  the checked-out commit, as the client's diff or the server listed them,
  keyed by project, commit (a dirty checkout's own key, `Runs.diff_sha/1`) and
  baseline. `changed_files` is the list of `{path, status, blob,
  affected_modules}` tuples compressed by `:erlang.term_to_binary/2`;
  `changed_files_count` keeps the diff's total size, which a released
  client's capped diff exceeds. This is a PostgreSQL entity;
  `Tuist.TestImpactAnalysis.Storage` reads it.
  """
  use Ecto.Schema

  @primary_key false
  schema "test_impact_diffs" do
    field :project_id, :integer, primary_key: true
    field :commit_sha, :string, primary_key: true
    field :baseline_sha, :string, primary_key: true
    field :changed_files, :binary
    field :changed_files_count, :integer
    field :inserted_at, :utc_datetime_usec
  end
end
