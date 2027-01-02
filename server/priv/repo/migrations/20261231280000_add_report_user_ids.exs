defmodule Tuist.Repo.Migrations.AddReportUserIds do
  use Ecto.Migration

  def change do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'", "SET LOCAL lock_timeout = '1s'"

    for source <- [:test_impact_runs, :once_runs] do
      alter table(source) do
        add :actor_user_id, :bigint
      end
    end
  end
end
