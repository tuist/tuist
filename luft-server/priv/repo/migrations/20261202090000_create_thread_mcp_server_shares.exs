defmodule LuftServer.Repo.Migrations.CreateThreadMCPServerShares do
  use Ecto.Migration

  # A person's own MCP server is offered in a thread other people take part in
  # only after they share it with that thread (`LuftServer.MCPServers.share/4`).
  # Removing the thread or the server removes the share.
  def change do
    create table(:thread_mcp_server_shares, primary_key: false) do
      add :thread_id, references(:threads, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :server_id, references(:mcp_servers, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :user_sub, :text, null: false

      timestamps(updated_at: false)
    end

    create index(:thread_mcp_server_shares, [:server_id])
  end
end
