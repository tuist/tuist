# The table and its index are new in this transaction, so building the index
# blocks no existing readers or writes.
# excellent_migrations:safety-assured-for-this-file index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateUserGitHubConnections do
  use Ecto.Migration

  def change do
    # One GitHub account per Tuist user, but a GitHub account may be connected
    # to several Tuist users: the connection only says who the user is on
    # GitHub for repository permission checks. Sign-in identities stay in
    # `oauth2_identities`, where a GitHub account belongs to one user.
    create table(:user_github_connections, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :github_id, :string, null: false
      add :github_login, :string, null: false

      timestamps(type: :timestamptz)
    end

    create unique_index(:user_github_connections, [:user_id])
  end
end
