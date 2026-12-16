defmodule Tuist.Repo.Migrations.CreateBazelMigrations do
  use Ecto.Migration

  def change do
    create table(:bazel_migrations, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :project_id, references(:projects, on_delete: :nilify_all)
      add :repository, :string, null: false
      add :base_branch, :string, null: false
      add :base_sha, :string
      add :project_name, :string, null: false
      add :status, :string, null: false
      add :steps, :map, null: false, default: %{}
      add :error, :text
      # Vault-encrypted JSON of the build files Tuist accepted from the agent.
      add :deliverable, :binary
      add :deliverable_sha256, :string
      add :branch, :string
      add :pr_url, :string
      add :consented_at, :timestamptz, null: false
      add :verified_at, :timestamptz
      add :approved_at, :timestamptz
      add :published_at, :timestamptz

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:bazel_migrations, [:account_id, :inserted_at])

    create table(:chatgpt_connections, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :client_id, :string, null: false
      add :subject, :string, null: false
      add :email, :string
      add :access_token, :binary, null: false
      add :refresh_token, :binary
      add :expires_at, :timestamptz, null: false
      add :scope, :string

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:chatgpt_connections, [:user_id])
  end
end
