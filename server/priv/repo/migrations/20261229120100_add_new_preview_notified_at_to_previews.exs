defmodule Tuist.Repo.Migrations.AddNewPreviewNotifiedAtToPreviews do
  use Ecto.Migration

  def change do
    alter table(:previews) do
      add :new_preview_notified_at, :timestamptz
    end
  end
end
