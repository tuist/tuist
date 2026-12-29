defmodule Symptoms.Repo.Migrations.IndexObservedHistory do
  @moduledoc false
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    # Observed baselines span window sizes, unlike null-history queries.
    create index(:stream_windows, [:entity_id, :source, :window_start],
             name: :stream_windows_observed_history_index,
             where: "NOT open_symptom AND observed IS NOT NULL",
             concurrently: true
           )
  end
end
