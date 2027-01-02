defmodule Atlas.MCP.Tools.WatchDomainBrand do
  use Atlas.MCP.Tool,
    name: "watch_domain_brand",
    schema: %{
      "type" => "object",
      "properties" => %{"brand" => %{"type" => "string"}},
      "required" => ["brand"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{"added" => %{"type" => "array", "items" => %{"type" => "string"}}},
      "required" => ["added"],
      "additionalProperties" => false
    }

  alias Atlas.DomainSecurity
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description,
    do:
      "Start daily registration, certificate and HTTPS checks on up to 32 typo and suffix variants of a single brand label. Add owned domains first. Existing monitors stay unchanged."

  def execute(conn, args) do
    with :ok <- Tool.authorize_scope(conn, "admin:read", "Domain security"),
         :ok <- Tool.authorize_scope(conn, "admin:write", "Domain security"),
         brand when is_binary(brand) <- args["brand"],
         {:ok, added} <- DomainSecurity.watch_brand(brand) do
      {:ok, %{added: added}}
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Enter one brand label without a suffix."}
    end
  end
end
