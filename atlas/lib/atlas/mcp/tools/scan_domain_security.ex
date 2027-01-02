defmodule Atlas.MCP.Tools.ScanDomainSecurity do
  use Atlas.MCP.Tool,
    name: "scan_domain_security",
    schema: %{
      "type" => "object",
      "properties" => %{"domain_id" => %{"type" => "string"}},
      "required" => ["domain_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{"queued" => %{"type" => "boolean"}},
      "required" => ["queued"],
      "additionalProperties" => false
    }

  alias Atlas.DomainSecurity
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description,
    do: "Queue a new observation for an active Atlas domain monitor. Read results with get_domain_security."

  def execute(conn, args) do
    with :ok <- Tool.authorize_scope(conn, "admin:read", "Domain security"),
         :ok <- Tool.authorize_scope(conn, "admin:write", "Domain security"),
         :ok <- DomainSecurity.rescan(args["domain_id"]) do
      {:ok, %{queued: true}}
    else
      {:error, :inactive} -> {:error, "Unknown or inactive monitor."}
      error -> error
    end
  end
end
