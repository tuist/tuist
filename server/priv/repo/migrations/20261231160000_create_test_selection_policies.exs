defmodule Tuist.Repo.Migrations.CreateTestSelectionPolicies do
  @moduledoc """
  The run policy of coverage-based test selection
  (`Tuist.TestImpactAnalysis.RunPolicy`), one row per project that changed it
  from the defaults:

  - `long_lived_branches`: branch patterns that behave like the default branch.
  - `rules`: the ordered branch rules, each `branches` and `mode`; the last
    one is the catch-all (`branches: ["*"]`).

  `test_impact_runs.policy` keeps, on each run, the rules that decided it and
  the answer, as they were when the run asked: a later change to the rules
  doesn't rewrite why an earlier run ran what it ran.
  Nullable without a default, so it's added without rewriting the table.
  """
  use Ecto.Migration

  def change do
    create table(:test_selection_policies, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all), primary_key: true
      add :long_lived_branches, {:array, :string}, null: false, default: []
      add :rules, :map, null: false

      timestamps(type: :timestamptz)
    end

    alter table(:test_impact_runs) do
      add :policy, :map
    end
  end
end
