# excellent_migrations:safety-assured-for-this-file index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateTestEvidencePending do
  @moduledoc """
  The tests a run failed whose `failed` evidence confirmations not every
  ClickHouse replica holds yet (`Tuist.TestImpactAnalysis.TestEvidence`).
  Evidence is inserted without a quorum, so a replica behind could let an
  older `passed` confirmation skip a test the run failed: until the row is
  confirmed, decisions in its scope select those tests. Written only on a
  replicated ClickHouse cluster, and only for runs with failures.
  """
  use Ecto.Migration

  def change do
    create table(:test_evidence_pending, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :test_run_id, :uuid, null: false, primary_key: true
      add :scope, :decimal, precision: 20, scale: 0, null: false
      add :failed_test_case_ids, {:array, :uuid}, null: false
      add :recorded_at, :timestamptz, null: false
      add :confirmed_at, :timestamptz
      add :inserted_at, :timestamptz, null: false
    end

    create index(:test_evidence_pending, [:project_id, :scope], where: "confirmed_at IS NULL")
    create index(:test_evidence_pending, [:inserted_at])
  end
end
