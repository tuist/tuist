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
  - `connection` - The record a token was issued through, when one can revoke
    it: `{:amp_workspace_connection, id}`, `{:agent_environment, id}`,
    `{:oidc_trust_policy, id}`, `{:agent_registration, id}` or, once resolved
    from the bearer (`Tuist.Sandboxes.Ports.viewer/2`),
    `{:oauth_grant, client_id, grant_id}`. Anything derived from the token
    can end with it. `:simulators_probe` marks the cloud simulators probe
    workflow's token, which no record revokes.
  - `github_run` - The GitHub Actions run a token was exchanged for, as GitHub
    signed it (`repository`, `repository_id`, `workflow_ref`, `ref`,
    `event_name` and `run_id`). It attributes what the token changes, and lets
    a default branch run quarantine test cases (`Checks.default_branch_run/2`).
  - `workload_issuer`, `workload_subject`, `oidc_trust_policy_id` - For a token
    exchanged from a Workload Authorization Grant, the agent (its platform's
    issuer and subject together) and the trust policy that admitted it, so its
    requests stay attributable to that agent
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
    :resource,
    :connection,
    :github_run,
    :workload_issuer,
    :workload_subject,
    :oidc_trust_policy_id
  ]
end
