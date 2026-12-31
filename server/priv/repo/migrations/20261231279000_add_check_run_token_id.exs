defmodule Tuist.Repo.Migrations.AddCheckRunTokenId do
  use Ecto.Migration

  def change do
    alter table(:check_runs) do
      # Keep attribution after the credential is revoked.
      add :created_by_token_id, :uuid
    end
  end
end
