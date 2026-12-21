defmodule Atlas.MCP.Tools.GrantCloudflareTokenZoneDNSEdit do
  @moduledoc "Adds Zone Read and DNS Write on one zone to a Cloudflare account token. See `Atlas.Integrations.CloudflareTokens`."

  use Atlas.MCP.Tool,
    name: "cloudflare_grant_token_zone_dns_edit",
    schema: %{
      "type" => "object",
      "required" => ["accountId", "tokenId", "zone"],
      "properties" => %{
        "accountId" => %{
          "type" => "string",
          "pattern" => "^[0-9a-f]{32}$",
          "description" => "The Cloudflare account ID."
        },
        "tokenId" => %{
          "type" => "string",
          "pattern" => "^[0-9a-f]{32}$",
          "description" => "The account token's id from cloudflare_list_account_tokens, never its value."
        },
        "zone" => %{
          "type" => "string",
          "pattern" => "^[a-z0-9-]+(\\.[a-z0-9-]+)+$",
          "description" => "The zone name in that account, for example `tuist.run`."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["tokenId", "tokenName", "zone", "zoneId", "changed"],
      "properties" => %{
        "tokenId" => %{"type" => "string"},
        "tokenName" => %{"type" => ["string", "null"]},
        "zone" => %{"type" => "string"},
        "zoneId" => %{"type" => "string"},
        "changed" => %{"type" => "boolean"}
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.CloudflareTokens
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "[cloudflare-tokens] Add Zone Read and DNS Write on one zone to a Cloudflare account API token, for a DNS " <>
      "controller (cert-manager, external-dns) that must manage a new zone, through your own cloudflare-tokens " <>
      "connection. Every other policy, the IP condition, expiry and status are kept, and the token's value is not " <>
      "rolled. A token that already has the grant is left alone. Otherwise the first call files a request showing " <>
      "the policies before and after and returns a link; the person approves it in Atlas, and the same call with " <>
      "identical arguments then applies it once and reads the token back to confirm. Tokens under a person's " <>
      "profile are not reachable; their owner edits them in the dashboard."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "Cloudflare token changes"),
         :ok <- CloudflareTokens.validate(__MODULE__, args) do
      CloudflareTokens.grant_zone_dns_edit(conn, args)
    end
  end
end
