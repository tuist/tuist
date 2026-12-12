defmodule Atlas.MCP.Proxy.Server do
  @moduledoc """
  Runtime configuration for an upstream MCP server that Atlas can proxy.
  """

  @derive {Inspect, except: [:bearer_token, :client_secret, :headers, :token_headers]}
  @enforce_keys [:name, :url]
  defstruct [
    :name,
    :url,
    auth_type: :none,
    authorization_url: nil,
    token_url: nil,
    registration_url: nil,
    revocation_url: nil,
    client_id: nil,
    client_secret: nil,
    scopes: [],
    max_scopes: [],
    discard_refresh_token: false,
    authorization_params: %{},
    token_headers: [],
    shared_oauth: false,
    shared_oauth_user_email: nil,
    transport: :streamable_http,
    headers: [],
    read_only: false,
    tool_allowlist: [],
    approval_required_tools: [],
    allowed_user_emails: [],
    call_policy: nil,
    atlas_identity_header: nil,
    bearer_token: nil,
    token_path: nil,
    protocol_version: "2025-03-26",
    receive_timeout: 15_000
  ]
end
