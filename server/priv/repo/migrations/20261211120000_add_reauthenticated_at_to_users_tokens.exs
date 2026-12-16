defmodule Tuist.Repo.Migrations.AddReauthenticatedAtToUsersTokens do
  use Ecto.Migration

  # When a browser session's user last confirmed who they are on the session's
  # own page, which counts as a fresh sign-in for changing security settings
  # without moving the session's creation time (its absolute lifetime).
  def change do
    alter table(:users_tokens) do
      add :reauthenticated_at, :timestamptz
    end
  end
end
