defmodule Atlas.MCP.Tools.SaveDomainSecurity do
  use Atlas.MCP.Tool,
    name: "save_domain_security",
    schema: %{
      "type" => "object",
      "required" => ~w(name profile),
      "properties" => %{
        "name" => %{"type" => "string"},
        "profile" => %{"type" => "string", "enum" => ~w(parked web mail watch)},
        "expires" => %{
          "type" => ["string", "null"],
          "description" => "Fallback registration date of expiry (YYYY-MM-DD)."
        },
        "auto_renew" => %{
          "type" => ["boolean", "null"],
          "description" => "Manually verified registrar setting. This does not change renewal."
        },
        "target" => %{
          "type" => ["string", "null"],
          "description" => "Expected HTTPS redirect hostname for apex and www."
        },
        "selectors" => %{"type" => "array", "items" => %{"type" => "string"}},
        "trademark" => %{"type" => ["string", "null"]},
        "dispute" => %{"type" => ["string", "null"]},
        "enabled" => %{"type" => "boolean"}
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{"domain_id" => %{"type" => "string"}},
      "required" => ["domain_id"],
      "additionalProperties" => false
    }

  alias Atlas.DomainSecurity
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description,
    do:
      "Create or update a monitor by hostname. Use parked for no mail, mail for MX and DKIM, web for HTTPS and mail policy, watch for third parties. Enabled monitors run immediately and daily."

  def execute(conn, args) do
    with :ok <- Tool.authorize_scope(conn, "admin:read", "Domain security"),
         :ok <- Tool.authorize_scope(conn, "admin:write", "Domain security"),
         {:ok, domain} <- DomainSecurity.save(args) do
      {:ok, %{domain_id: domain.id}}
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Invalid monitor. Check the hostname, profile, date and DKIM selectors."}
    end
  end
end
