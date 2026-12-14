defmodule LuftServer.MCPServers.ThreadShare do
  @moduledoc """
  A person's own MCP server shared with one thread that other people take part
  in, so that person's runs in it may call the server. Only
  `LuftServer.MCPServers` reads and writes these rows.
  """
  use Ecto.Schema

  @primary_key false
  schema "thread_mcp_server_shares" do
    field :thread_id, :binary_id, primary_key: true
    field :server_id, :binary_id, primary_key: true
    field :user_sub, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
