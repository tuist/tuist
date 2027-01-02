defmodule Tuist.IngestRepo.Migrations.AddTestCaseEventUser do
  use Ecto.Migration

  def up,
    do:
      execute(
        "ALTER TABLE test_case_events ADD COLUMN IF NOT EXISTS actor_user_id Nullable(Int64)"
      )

  def down, do: execute("ALTER TABLE test_case_events DROP COLUMN IF EXISTS actor_user_id")
end
