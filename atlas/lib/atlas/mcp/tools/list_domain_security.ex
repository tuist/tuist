defmodule Atlas.MCP.Tools.ListDomainSecurity do
  use Atlas.MCP.Tool,
    name: "list_domain_security",
    schema: %{"type" => "object", "properties" => %{}, "additionalProperties" => false},
    output_schema: %{
      "type" => "object",
      "properties" => %{"domains" => %{"type" => "array", "items" => %{"type" => "object"}}},
      "required" => ["domains"],
      "additionalProperties" => false
    }

  alias Atlas.DomainSecurity
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description,
    do: "List Atlas domain IDs, profiles, monitoring status and current alerts. Use get_domain_security for evidence."

  def execute(conn, _) do
    with :ok <- Tool.authorize_scope(conn, "admin:read", "Domain security") do
      domains =
        for domain <- DomainSecurity.list(),
            do:
              Map.put(Map.take(domain, [:id, :name, :profile, :enabled, :checked_at]), :alerts, domain.result["alerts"])

      {:ok, %{domains: domains}}
    end
  end
end
