defmodule Tuist.Accounts.WorkloadAuthorizationGrants do
  @moduledoc """
  Exchanges Workload Authorization Grants (draft-carleton-workload-authz-grant)
  for access to the MCP server.

  An AI agent platform, such as Claude Managed Agents, signs a short-lived grant
  naming one agent, and the agent presents it at `/oauth2/token` as an RFC 7523
  JWT bearer assertion. When a `wag` trust policy of an account admits the
  agent, it receives a token that reads that account's projects through `/mcp`
  and nothing else: like the sandboxed agent identities the MCP pipeline
  accepts, it holds only the `mcp` preset, so every write is refused, and its
  `resource` claim binds it to the MCP endpoint.

  The token is not refreshed: the platform signs a new grant when it expires.
  Removing a policy stops new exchanges; tokens already issued expire within
  their lifetime.
  """
  import Ecto.Query

  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentAuthJTI
  alias Tuist.Environment
  alias Tuist.OIDC.Workload
  alias Tuist.Repo

  require Logger

  @access_token_ttl_seconds 600

  def mcp_resource, do: Environment.app_url(route_type: :app) <> "/mcp"

  def authorization_grant?(assertion), do: Workload.authorization_grant?(assertion)
  def authorization_grant_tenant(assertion), do: Workload.authorization_grant_tenant(assertion)
  def authorization_grant_hints(assertion), do: Workload.authorization_grant_hints(assertion)

  def exchange(assertion, resource, scope) do
    issuer = Environment.app_url(route_type: :app)

    with :ok <- validate_resource(resource),
         {:ok, policy, claims} <- Workload.authorization_grant(assertion, issuer),
         :ok <- validate_scope(if(scope in [nil, ""], do: claims["scope"], else: scope)),
         :ok <- record_jti(claims) do
      issue_access_token(policy, claims)
    end
  end

  # The MCP extension requires `resource`, and the token is only valid there.
  defp validate_resource(resource) do
    if resource == mcp_resource(), do: :ok, else: {:error, :invalid_target}
  end

  # The scope a platform requests, or asserts in the grant, is granted as far as
  # it names `mcp`, the only scope this grant can receive.
  defp validate_scope(scope) when scope in [nil, ""], do: :ok

  defp validate_scope(scope) when is_binary(scope) do
    if AccountToken.mcp_scope() in String.split(scope, " ", trim: true), do: :ok, else: {:error, :invalid_scope}
  end

  defp validate_scope(_scope), do: {:error, :invalid_scope}

  # A grant is accepted once. Expired records of the same issuer are deleted as
  # new ones arrive, which bounds the table to grants still within their
  # lifetime.
  defp record_jti(%{"iss" => issuer, "jti" => jti, "exp" => exp}) do
    now = DateTime.truncate(DateTime.utc_now(), :second)
    Repo.delete_all(from(record in AgentAuthJTI, where: record.issuer == ^issuer and record.expires_at < ^now))

    case %{issuer: issuer, jti: jti, expires_at: DateTime.from_unix!(exp)}
         |> AgentAuthJTI.create_changeset()
         |> Repo.insert() do
      {:ok, _record} -> :ok
      {:error, _changeset} -> {:error, :replay_detected}
    end
  end

  defp issue_access_token(policy, %{"iss" => issuer, "sub" => subject, "jti" => jti} = claims) do
    account = policy.account

    {:ok, access_token, _claims} =
      Tuist.Guardian.encode_and_sign(
        account,
        %{
          "type" => "account",
          "scopes" => [AccountToken.mcp_scope()],
          "all_projects" => true,
          "preferred_username" => account.name,
          "resource" => mcp_resource(),
          # An agent is its provider's issuer and subject together (WAG section 4).
          "workload_issuer" => issuer,
          "workload_subject" => subject,
          "oidc_trust_policy_id" => policy.id
        },
        ttl: {@access_token_ttl_seconds, :second}
      )

    Logger.info(
      "Exchanged a workload authorization grant from #{issuer} for agent #{subject} " <>
        "through trust policy #{policy.id} of account #{account.id} (jti #{jti})",
      wag_outcome: "exchanged",
      wag_issuer: issuer,
      wag_subject: subject,
      wag_tenant: claims["aud_tenant"],
      wag_jti: jti
    )

    {:ok,
     %{
       access_token: access_token,
       token_type: "Bearer",
       expires_in: @access_token_ttl_seconds,
       scope: AccountToken.mcp_scope()
     }}
  end
end
