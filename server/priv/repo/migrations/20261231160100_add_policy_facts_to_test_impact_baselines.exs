defmodule Tuist.Repo.Migrations.AddPolicyFactsToTestImpactBaselines do
  @moduledoc """
  What the run policy (`Tuist.TestImpactAnalysis.RunPolicy`) reads from a
  baseline, written once by the fold that makes it:

  - `measured_files`: how many repository files its runs measured, test files
    included, which the policy's changed-file share divides by. Null on
    baselines written before it, which the policy counts on read.
  - `evidence_collected`: whether one of its runs recorded test-level
    evidence, which the policy reads as the scope having recorded at the
    baseline's `ran_at`. False on earlier baselines, so for up to a day a
    scope may record once more than it needed to.

  The partial index serves that read: the scope's newest recording baseline.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    alter table(:test_impact_baselines) do
      add_if_not_exists :measured_files, :integer
      # A constant default: PostgreSQL 11+ adds it without rewriting the table.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add_if_not_exists :evidence_collected, :boolean, null: false, default: false
    end

    # The scope and its newest recording: one index-only read per decision.
    # excellent_migrations:safety-assured-for-next-line many_columns_index
    create_if_not_exists index(
                           :test_impact_baselines,
                           [:project_id, :repository_id, :scheme, :platform, :ran_at],
                           where: "evidence_collected",
                           name: :test_impact_baselines_recorded_index,
                           concurrently: true
                         )
  end

  def down do
    drop_if_exists index(
                     :test_impact_baselines,
                     [:project_id, :repository_id, :scheme, :platform, :ran_at],
                     name: :test_impact_baselines_recorded_index,
                     concurrently: true
                   )

    alter table(:test_impact_baselines) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :measured_files, :integer
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove_if_exists :evidence_collected, :boolean
    end
  end
end
