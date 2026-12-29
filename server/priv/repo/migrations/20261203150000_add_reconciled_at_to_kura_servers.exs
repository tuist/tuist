defmodule Tuist.Repo.Migrations.AddReconciledAtToKuraServers do
  use Ecto.Migration

  # When the reconciler last projected this server's observed state, which is
  # what re-applies a manifest whose revision moved (a resized claim, say) to an
  # instance already on its image. The pass takes a bounded batch per tick, and
  # ordering it by `updated_at` starved every server past the batch: a
  # converged server writes nothing, so the same oldest rows won every tick.
  # Null sorts first, so an existing row is picked up as soon as this lands.
  def change do
    alter table(:kura_servers) do
      add :reconciled_at, :timestamptz
    end
  end
end
