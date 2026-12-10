defmodule Tuist.Accounts.AuthenticatedAccount do
  @moduledoc """
  This module defines an authenticated account from an account token.

  Fields:
  - `account` - The account that owns the token
  - `scopes` - List of scope strings the token has access to
  - `all_projects` - When true, token has access to all projects under the account
  - `project_ids` - When all_projects is false, list of project IDs the token can access
  - `token_id` - The ID of the token used for authentication
  - `created_by_account_id` - The ID of the account that created this token
  - `issued_by` - The user who authorized the token (set for OAuth tokens to enable cross-org access)
  - `agent_registration_id` - The auth.md registration that issued the token
  - `resource` - The only resource URL the token is valid at, such as the MCP
    endpoint for a token exchanged from a Workload Authorization Grant
  """
  @enforce_keys [:account, :scopes]
  defstruct [
    :account,
    :scopes,
    :all_projects,
    :project_ids,
    :token_id,
    :created_by_account_id,
    :issued_by,
    :agent_registration_id,
    :resource
  ]
end
