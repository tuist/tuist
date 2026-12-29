defmodule Atlas.MCP.Tools.ListCloudflareAccountTokens do
  @moduledoc "Lists a Cloudflare account's API tokens. See `Atlas.Integrations.CloudflareTokens`."

  use Atlas.MCP.Tool,
    name: "cloudflare_list_account_tokens",
    schema: %{
      "type" => "object",
      "required" => ["accountId"],
      "properties" => %{
        "accountId" => %{
          "type" => "string",
          "pattern" => "^[0-9a-f]{32}$",
          "description" => "The Cloudflare account ID, for example from cloudflare__execute GET /accounts."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["tokens", "total"],
      "properties" => %{
        "tokens" => %{"type" => "array", "items" => %{"type" => "object"}},
        "total" => %{
          "type" => "integer",
          "description" => "Tokens in the account, including those beyond the first 50."
        }
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.CloudflareTokens
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "[cloudflare-tokens] List a Cloudflare account's API tokens (account-owned, not those under a person's profile) " <>
      "through your own cloudflare-tokens connection: id, name, status, dates and policies. Token values are never " <>
      "returned. Use it to find the token a DNS controller uses before cloudflare_grant_token_zone_dns_edit."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "Cloudflare account tokens"),
         :ok <- CloudflareTokens.validate(__MODULE__, args) do
      CloudflareTokens.list_tokens(conn, args["accountId"])
    end
  end
end
