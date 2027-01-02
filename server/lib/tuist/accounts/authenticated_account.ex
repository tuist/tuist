defmodule Tuist.Accounts.AuthenticatedAccount do
  @moduledoc """
  This module defines an authenticated account from an account token.

  Fields:
  - `account` - The account that owns the token, or the optional legacy link for a personal grant
  - `personal` - A verified scoped user grant whose subject stays the same through detachment
  - `scopes` - List of scope strings the token has access to
  - `all_projects` - When true, token has access to all projects under the account
  - `project_ids` - When all_projects is false, list of project IDs the token can access
  - `token_id` - The ID of the token used for authentication
  - `created_by_account_id` - The ID of the account that created this token
  - `created_by_user_id` - Durable creator attribution, never an OAuth delegation
  - `issued_by` - The user who authorized the token (set for OAuth tokens to enable cross-org access)
  - `client_id` - The OAuth client identified by the signed token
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
    :personal,
    :scopes,
    :all_projects,
    :project_ids,
    :token_id,
    :created_by_account_id,
    :created_by_user_id,
    :issued_by,
    :client_id,
    :agent_registration_id,
    :resource,
    :connection,
    :github_run,
    :workload_issuer,
    :workload_subject,
    :oidc_trust_policy_id
  ]

  @doc "Identifiers safe to keep after the connection is revoked."
  def connection_identity(%__MODULE__{connection: {type, id}})
      when type in [
             :amp_workspace_connection,
             :agent_environment,
             :oidc_trust_policy,
             :agent_registration,
             :devin_integration
           ], do: %{"type" => Atom.to_string(type), "id" => id}

  def connection_identity(%__MODULE__{connection: {:oauth_grant, client_id, grant_id}}),
    do: %{"type" => "oauth_grant", "client_id" => client_id, "id" => grant_id}

  def connection_identity(%__MODULE__{connection: :simulators_probe}), do: %{"type" => "simulators_probe"}
  def connection_identity(_subject), do: nil
end
