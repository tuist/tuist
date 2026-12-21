defmodule Tuist.MCP.Components.Tools.GetOrganizationContext do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_organization_context",
    title: "Get Organization Context",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string"},
        "domains" => %{
          "type" => "array",
          "items" => %{"type" => "string", "enum" => ["testing", "builds"]},
          "minItems" => 1,
          "maxItems" => 2,
          "uniqueItems" => true
        }
      },
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string"},
        "window_days" => %{"type" => "integer"},
        "groups" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "domain" => %{"type" => "string"},
              "build_system" => %{"type" => "string"},
              "refreshed_at" => %{"type" => "string"},
              "observations" => %{"type" => "object", "additionalProperties" => %{"type" => "integer"}}
            },
            "required" => ["domain", "build_system", "refreshed_at", "observations"],
            "additionalProperties" => false
          }
        }
      },
      "required" => ["account_handle", "window_days", "groups"],
      "additionalProperties" => false
    }

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization.Access
  alias Tuist.Authorization.Checks
  alias Tuist.MCP.Tool
  alias Tuist.OrganizationContext

  @impl EMCP.Tool
  def description do
    "Compare the last seven days of organization-wide activity by build system. Use testing for completed, flaky and sharded CI runs, and builds for clean Xcode builds and cache hits. Counts refresh daily."
  end

  def execute(conn, args) do
    domains = Map.get(args, "domains", ["testing", "builds"])
    assigns = conn.assigns

    with true <- OrganizationContext.enabled?(),
         nil <- assigns[:atlas_operator],
         nil <- assigns[:mcp_account_scope],
         {:ok, account} <- Tool.resolve_and_authorize_account(args, assigns, :read, :projects),
         false <- is_nil(account.organization_id),
         [_ | _] = allowed <- allowed_domains(Tool.authenticated_subject(assigns), account, domains) do
      {:ok, OrganizationContext.fetch(account, allowed)}
    else
      _ -> {:error, "Organization context unavailable."}
    end
  end

  defp allowed_domains(%AuthenticatedAccount{all_projects: true} = token, account, domains) do
    if Checks.accounts_match(token, account) do
      scoped = Enum.filter(domains, &Checks.scopes_permit(token, account, permission(&1)))
      if token.issued_by, do: allowed_domains(token.issued_by, account, scoped), else: scoped
    else
      []
    end
  end

  defp allowed_domains(%User{} = user, account, domains) do
    access = Access.for(user, account)
    Enum.filter(domains, &Access.permits?(access, permission(&1)))
  end

  defp allowed_domains(_, _, _), do: []
  defp permission("testing"), do: "project:tests:read"
  defp permission("builds"), do: "project:builds:read"
end
