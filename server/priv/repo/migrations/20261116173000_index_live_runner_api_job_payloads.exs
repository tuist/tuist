defmodule Tuist.Repo.Migrations.IndexLiveRunnerApiJobPayloads do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The hourly payload sweep reads only jobs still holding a payload, a few
  # rows out of the whole job history.
  def change do
    create index(:runner_api_jobs, [:inserted_at],
             where: "payload IS NOT NULL",
             name: :runner_api_jobs_live_inserted_at_index,
             concurrently: true
           )
  end
end
