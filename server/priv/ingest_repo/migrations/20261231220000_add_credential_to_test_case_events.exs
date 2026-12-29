defmodule Tuist.IngestRepo.Migrations.AddCredentialToTestCaseEvents do
  use Ecto.Migration

  # Names the CI run or account token that changed a test case. Nullable, so
  # existing rows and rows written by servers on the previous release read NULL.
  def up do
    execute("ALTER TABLE test_case_events ADD COLUMN IF NOT EXISTS credential Nullable(String)")
  end

  def down do
    execute("ALTER TABLE test_case_events DROP COLUMN IF EXISTS credential")
  end
end
