defmodule Tuist.IngestRepo.Migrations.CreateCheckLogs do
  @moduledoc """
  What the targets of check jobs print, as Struo streams it
  (`Tuist.Checks.Logs`): one row per chunk of a target's stdout or stderr.

  Every read is one target's output in the order it was printed, which the
  order key serves. Struo sends an event again until it is acknowledged, with
  the same time and sequence number, so the same key: `ReplacingMergeTree`
  collapses the copies.
  """
  use Ecto.Migration

  alias Tuist.IngestRepo.Migration

  def up do
    create table(:check_logs,
             primary_key: false,
             engine: Migration.engine("ReplacingMergeTree(inserted_at)"),
             options:
               "PARTITION BY toYYYYMM(inserted_at) ORDER BY (job_id, target_id, epoch_ms, struo_run_id, seq) TTL toDateTime(inserted_at) + INTERVAL 90 DAY"
           ) do
      add :job_id, :uuid, null: false
      add :account_id, :Int64, null: false
      # The token of the claim that printed it. Only the last claim is read.
      add :token_id, :uuid, null: false
      add :target_id, :string, null: false
      add :struo_run_id, :string, null: false
      add :seq, :UInt64, null: false
      add :epoch_ms, :Int64, null: false
      # Struo's number: 1 is stdout, 2 is stderr.
      add :stream, :UInt8, null: false
      add :bytes, :"String CODEC(ZSTD(3))"
      add :inserted_at, :"DateTime64(6, 'UTC')", null: false, default: fragment("now64(6)")
    end
  end

  def down do
    drop table(:check_logs)
  end
end
