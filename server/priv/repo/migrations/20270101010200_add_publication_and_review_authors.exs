defmodule Tuist.Repo.Migrations.AddPublicationAndReviewAuthors do
  use Ecto.Migration

  def after_begin do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "SET LOCAL lock_timeout = '1s'", "SET LOCAL lock_timeout = '1s'"
  end

  def change do
    for source <- [:previews, :artifact_publications] do
      alter table(source) do
        add :created_by_user_id, references(:users, on_delete: :nilify_all, validate: false)
        add :created_from_ci, :boolean
      end
    end

    for source <- [:snapshot_builds, :snapshot_commits] do
      alter table(source) do
        add :approved_by_user_id, references(:users, on_delete: :nilify_all, validate: false)
        add :rejected_by_user_id, references(:users, on_delete: :nilify_all, validate: false)
      end
    end
  end
end
