defmodule Tuist.Repo.Migrations.AddProjectInsertedAtIndexToTestImpactRuns do
  @moduledoc """
  `(project_id, inserted_at)` on `test_impact_runs`, for the Test Selection
  page's reads of a project's runs over a period (`Tuist.Tests.Selections`),
  which used to read ClickHouse's copy ordered the same way. Without it they
  scan every project's runs in the period through the `inserted_at` index.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create_if_not_exists index(:test_impact_runs, [:project_id, :inserted_at], concurrently: true)
  end
end
