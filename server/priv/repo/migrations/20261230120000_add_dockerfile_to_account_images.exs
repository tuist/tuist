defmodule Tuist.Repo.Migrations.AddDockerfileToAccountImages do
  # `source` stays text; `modify` only drops NOT NULL. The rollback deletes
  # the images that have no source yet before restoring it.
  # excellent_migrations:safety-assured-for-this-file column_type_changed
  # excellent_migrations:safety-assured-for-this-file column_removed
  # excellent_migrations:safety-assured-for-this-file raw_sql_executed
  # excellent_migrations:safety-assured-for-this-file not_null_added
  use Ecto.Migration

  # An image Tuist builds from a Dockerfile has no source until its build
  # pushes one to the account image registry (`Tuist.Images.Builds`).
  # Dropping NOT NULL only relaxes the constraint and takes a brief lock.
  def up do
    alter table(:account_images) do
      add :dockerfile, :text
      modify :source, :text, null: true
    end
  end

  def down do
    execute "DELETE FROM account_images WHERE source IS NULL"

    alter table(:account_images) do
      remove :dockerfile
      modify :source, :text, null: false
    end
  end
end
