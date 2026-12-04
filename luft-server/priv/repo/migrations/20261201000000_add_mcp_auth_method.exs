defmodule LuftServer.Repo.Migrations.AddMCPAuthMethod do
  use Ecto.Migration

  def change do
    alter table(:mcp_servers) do
      # Existing connections retain their OAuth behavior until re-added.
      add :auth_method, :text, null: false, default: "oauth"
    end

    create constraint(:mcp_servers, :mcp_servers_auth_method,
             check: "auth_method IN ('none', 'oauth')"
           )
  end
end
