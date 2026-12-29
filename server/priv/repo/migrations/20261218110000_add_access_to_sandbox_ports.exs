defmodule Tuist.Repo.Migrations.AddAccessToSandboxPorts do
  use Ecto.Migration

  def change do
    alter table(:sandbox_ports) do
      # A constant default is metadata-only on PostgreSQL 11+: no table rewrite.
      # `members` (signed-in browsers and the exposure's access token) or
      # `public` (anyone with the URL).
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :visibility, :string, null: false, default: "members"
      # Bumped to revoke the exposure's signed access token.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :token_generation, :integer, null: false, default: 0
    end
  end
end
