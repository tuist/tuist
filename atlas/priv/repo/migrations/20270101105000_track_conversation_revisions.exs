defmodule Atlas.Repo.Migrations.TrackConversationRevisions do
  use Ecto.Migration

  def change do
    alter table(:shadow_obligation_checks) do
      add :conversation_revisions, :map, null: false, default: %{}
    end
  end
end
