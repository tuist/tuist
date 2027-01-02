defmodule Tuist.Repo.Migrations.AddAccountTokenCreatorProvenance do
  use Ecto.Migration

  def after_begin do
    # Bound the time authentication can queue behind the exclusive table lock.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'", "SET LOCAL lock_timeout = '1s'"
  end

  def change do
    alter table(:account_tokens) do
      add :created_by_user_id, :bigint
      add :creator_kind, :text
    end
  end
end
