defmodule Tuist.Repo.Migrations.CreateJobClaims do
  use Ecto.Migration

  # Deduplication keys for jobs enqueued from request paths
  # (`Tuist.JobClaims`). Oban's own unique check searches oban_jobs.args
  # through a GIN index, and on 2026-12-16 the planner swapped that for a full
  # table scan. A primary-key lookup leaves it no other plan.
  def change do
    create table(:job_claims, primary_key: false) do
      add :key, :text, primary_key: true
      # Only SQL reads and writes this, against now(), so it is timestamptz.
      add :expires_at, :timestamptz, null: false
    end
  end
end
