defmodule Tuist.Repo.Migrations.EnqueueTestImpactSnapshotBackfill do
  @moduledoc """
  Queued the backfill of the test maps coverage-based test selection read
  before content-addressed evidence replaced them. The worker is gone, so
  this does nothing: the evidence tables are backfilled by
  `Tuist.IngestRepo.Migrations.BackfillTestEvidenceFromSnapshots`.
  """
  use Ecto.Migration

  def up, do: :ok
  def down, do: :ok
end
