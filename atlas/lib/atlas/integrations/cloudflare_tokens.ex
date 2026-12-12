defmodule Atlas.Integrations.CloudflareTokens do
  @moduledoc """
  Reads Cloudflare account API tokens and adds one narrow grant to one, through
  the caller's own `cloudflare-tokens` connection.

  That connection's OAuth grant is capped to account-token management and
  zone reads, and agents can call only its `whoami`. This module is the only
  path to its `execute`: it sends requests it builds itself, never code an
  agent wrote, so the grant can only be used for what these functions do.

  The one write adds Zone Read and DNS Write on one zone to one token, for a
  DNS controller such as cert-manager or external-dns that has to manage a new
  zone. It keeps every other policy, the token's IP condition, expiry and
  status, and changes nothing when the token already has the grant. Otherwise
  it waits for the caller's approval of that exact call, whose arguments pin
  the token's policies before and after and its `modified_on`, so a token
  edited after the request was filed needs a new approval. Cloudflare's PUT
  takes no revision, so an edit landing between the read and the PUT would be
  overwritten; the token is read back after the update to confirm the grant.

  User-owned tokens have no OAuth scope, so they stay a dashboard edit by
  their owner. Rolling a token's secret is out of scope: the update keeps it.
  """

  alias Atlas.Audit
  alias Atlas.MCP
  alias Atlas.MCP.Proxy
  alias Atlas.Users.User

  @server "cloudflare-tokens"
  @approval_tool "grant-zone-dns-edit"
  # Zone Read and DNS Write. IDs are stable; the names shown in the approval
  # come from Cloudflare's own permission group list.
  @zone_read "c8fed203ed3043cba015a93ad1616f1f"
  @dns_write "4755a26eedb94da69e1066d98aa820be"
  @token_fields ~w(id name status issued_on modified_on last_used_on expires_on not_before)

  @doc "Whether the caller is a person the connection is reserved for, over their own MCP connection."
  def allowed_context?(%{assigns: %{current_user: %User{} = user, audit_interface: "mcp"}}) do
    # Deployment configuration only: a server an administrator adds at
    # /admin/mcps cannot reserve itself for named people, so a row with this
    # name must never open these tools.
    :atlas
    |> Application.get_env(:mcp_proxy, [])
    |> Proxy.configured_servers()
    |> Enum.find(&(&1.name == @server))
    |> case do
      nil -> false
      server -> Proxy.user_allowed?(server, user)
    end
  end

  def allowed_context?(_conn), do: false

  @doc "Checks a tool's arguments against its input schema; the MCP server does not enforce string-keyed schemas."
  def validate(tool, args) do
    case ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(tool.input_schema()), args) do
      :ok -> :ok
      {:error, _errors} -> {:error, "Arguments do not match the #{tool.name()} schema."}
    end
  end

  @doc "The account's API tokens (up to 50) with their policies. Cloudflare never returns token values."
  def list_tokens(conn, account_id) do
    case request(conn, account_id, "GET", "/accounts/#{account_id}/tokens", query: %{"per_page" => 50}) do
      {:ok, %{"result" => tokens} = body} when is_list(tokens) ->
        {:ok,
         %{
           tokens: Enum.map(tokens, &summary/1),
           total: get_in(body, ["result_info", "total_count"]) || length(tokens)
         }}

      {:ok, _body} ->
        {:error, "Cloudflare returned an invalid token list."}

      error ->
        error
    end
  end

  @doc "Adds Zone Read and DNS Write on `zone` to the account token, after the caller approves the exact change."
  def grant_zone_dns_edit(conn, %{"accountId" => account_id, "tokenId" => token_id, "zone" => zone}) do
    with {:ok, _user} <- mcp_user(conn),
         {:ok, zone_id} <- zone_id(conn, account_id, zone),
         {:ok, token} <- fetch_token(conn, account_id, token_id) do
      result = %{tokenId: token_id, tokenName: token["name"], zone: zone, zoneId: zone_id, changed: false}

      if grants_dns_edit?(token["policies"], account_id, zone_id),
        do: {:ok, result},
        else: add_grant(conn, token, account_id, zone, zone_id, result)
    end
  end

  defp add_grant(conn, token, account_id, zone, zone_id, result) do
    before = Enum.map(token["policies"] || [], &policy_body/1)

    with :ok <- denied_for_zone(token["policies"], account_id, zone_id),
         {:ok, groups} <- permission_groups(conn, account_id),
         after_policies = before ++ [new_policy(zone_id, groups)],
         # Pinning the policies and modified_on means an approval covers this
         # token as it was read; a later edit makes the same call file anew.
         {:ok, approval} <-
           approve(conn, %{
             "accountId" => account_id,
             "tokenId" => token["id"],
             "tokenName" => token["name"],
             "modifiedOn" => token["modified_on"],
             "zone" => zone,
             "zoneId" => zone_id,
             "policiesBefore" => before,
             "policiesAfter" => after_policies
           }),
         {:ok, _body} <-
           request(conn, account_id, "PUT", "/accounts/#{account_id}/tokens/#{token["id"]}",
             body: update_body(token, after_policies)
           ) do
      # Cloudflare accepted the change, so it is recorded whatever the read-back
      # says, and the session that could rewrite every account token ends now
      # rather than at its access token's expiry.
      confirmed = confirm(conn, account_id, token["id"], zone_id)
      audit(token, account_id, zone, zone_id, approval, confirmed == :ok)
      _ = MCP.end_oauth_session(conn.assigns.current_user, @server)

      with :ok <- confirmed, do: {:ok, %{result | changed: true}}
    end
  end

  defp permission_groups(conn, account_id) do
    case request(conn, account_id, "GET", "/accounts/#{account_id}/tokens/permission_groups") do
      {:ok, %{"result" => groups}} when is_list(groups) ->
        found = for %{"id" => id} = group <- groups, id in [@zone_read, @dns_write], do: Map.take(group, ["id", "name"])

        if length(found) == 2,
          do: {:ok, Enum.sort_by(found, &(&1["id"] != @zone_read))},
          else: {:error, "Cloudflare no longer lists the Zone Read and DNS Write permission groups Atlas grants."}

      {:ok, _body} ->
        {:error, "Cloudflare returned an invalid permission group list."}

      error ->
        error
    end
  end

  defp mcp_user(%{assigns: %{current_user: %User{} = user, audit_interface: "mcp"}}), do: {:ok, user}

  defp mcp_user(_conn),
    do: {:error, "Cloudflare token changes need a person's approval and are only callable over Atlas MCP."}

  defp zone_id(conn, account_id, zone) do
    case request(conn, account_id, "GET", "/zones", query: %{"name" => zone, "account.id" => account_id}) do
      {:ok, %{"result" => [%{"id" => id, "name" => ^zone}]}} -> {:ok, id}
      {:ok, _body} -> {:error, "Cloudflare account #{account_id} has no zone named #{zone}."}
      error -> error
    end
  end

  defp fetch_token(conn, account_id, token_id) do
    case request(conn, account_id, "GET", "/accounts/#{account_id}/tokens/#{token_id}") do
      {:ok, %{"result" => %{"id" => ^token_id} = token}} -> {:ok, token}
      {:ok, _body} -> {:error, "Cloudflare returned no account token #{token_id}."}
      error -> error
    end
  end

  defp confirm(conn, account_id, token_id, zone_id) do
    case fetch_token(conn, account_id, token_id) do
      {:ok, token} ->
        if grants_dns_edit?(token["policies"], account_id, zone_id),
          do: :ok,
          else:
            {:error,
             "Cloudflare accepted the update but the token does not grant DNS Write on the zone. Read it with " <>
               "cloudflare_list_account_tokens before trying again."}

      error ->
        error
    end
  end

  defp approve(conn, arguments) do
    case MCP.authorize_tool_call(conn.assigns.current_user, @server, @approval_tool, arguments) do
      {:ok, approval} ->
        {:ok, approval}

      {:approval_required, approval} ->
        {:error,
         "Adding Zone Read and DNS Write on #{arguments["zone"]} to Cloudflare token #{arguments["tokenName"]} needs a " <>
           "person's approval for this exact change. Ask the person you are working for to approve request " <>
           "#{approval.id} at #{AtlasWeb.Endpoint.url()}/approvals/#{approval.id} (it expires at " <>
           "#{DateTime.to_iso8601(approval.expires_at)}), then repeat the call with identical arguments. If the token " <>
           "changes in the meantime, the repeated call files a new request. Never approve it yourself."}
    end
  end

  # Allow policies covering the zone must together hold both groups.
  defp grants_dns_edit?(policies, account_id, zone_id) do
    granted =
      for %{"effect" => "allow"} = policy <- policies || [],
          covers_zone?(policy["resources"], account_id, zone_id),
          group <- policy["permission_groups"] || [],
          do: group["id"]

    @zone_read in granted and @dns_write in granted
  end

  # Deny is evaluated before allow, so an added allow would not take effect.
  defp denied_for_zone(policies, account_id, zone_id) do
    if Enum.any?(policies || [], &(&1["effect"] == "deny" and covers_zone?(&1["resources"], account_id, zone_id))),
      do:
        {:error,
         "The token has a deny policy covering this zone, so an added grant would not apply. Change it in the dashboard."},
      else: :ok
  end

  defp covers_zone?(resources, account_id, zone_id) when is_map(resources) do
    Map.has_key?(resources, "com.cloudflare.api.account.zone.#{zone_id}") or
      Map.has_key?(resources, "com.cloudflare.api.account.zone.*") or
      match?(%{"com.cloudflare.api.account.zone.*" => _}, resources["com.cloudflare.api.account.#{account_id}"])
  end

  defp covers_zone?(_resources, _account_id, _zone_id), do: false

  defp new_policy(zone_id, groups) do
    %{
      "effect" => "allow",
      "resources" => %{"com.cloudflare.api.account.zone.#{zone_id}" => "*"},
      "permission_groups" => groups
    }
  end

  defp policy_body(policy) do
    policy
    |> Map.take(["id", "effect", "resources"])
    |> Map.put("permission_groups", Enum.map(policy["permission_groups"] || [], &Map.take(&1, ["id", "name"])))
  end

  # A PUT replaces the token's settings, so everything it had goes back.
  defp update_body(token, policies) do
    token
    |> Map.take(["name", "status", "condition", "expires_on", "not_before"])
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.put("policies", policies)
  end

  defp summary(token) do
    token
    |> Map.take(@token_fields)
    |> Map.put("policies", Enum.map(token["policies"] || [], &policy_body/1))
  end

  defp audit(token, account_id, zone, zone_id, approval, confirmed?) do
    Audit.record("cloudflare_token.dns_edit_granted", %{
      target_type: "cloudflare_token",
      target_id: token["id"],
      target_label: token["name"],
      metadata: %{
        "account_id" => account_id,
        "zone" => zone,
        "zone_id" => zone_id,
        "approval_id" => approval.id,
        "confirmed" => confirmed?
      }
    })
  end

  # One request through the connection's `execute`. The code is built here
  # from JSON, so no caller-provided text runs as code.
  defp request(conn, account_id, method, path, opts \\ []) do
    request =
      %{"method" => method, "path" => path}
      |> put_present("query", opts[:query])
      |> put_present("body", opts[:body])

    arguments = %{
      "code" => "async () => cloudflare.request(#{JSON.encode!(request)})",
      "account_id" => account_id,
      "truncate" => false
    }

    case Proxy.call_upstream_tool(@server, conn, "execute", arguments) do
      {:ok, %{"isError" => true} = result} -> {:error, "Cloudflare refused #{method} #{path}: #{text(result)}"}
      {:ok, result} -> decode(text(result), method, path)
      {:error, message} when is_binary(message) -> {:error, message}
      {:error, _reason} -> {:error, "Could not reach Cloudflare through #{@server} for #{method} #{path}."}
    end
  end

  defp decode(text, method, path) do
    case JSON.decode(text || "") do
      {:ok, body} -> {:ok, body}
      {:error, _reason} -> {:error, "Cloudflare returned a response Atlas could not read for #{method} #{path}."}
    end
  end

  defp text(%{"content" => content}) when is_list(content),
    do: Enum.find_value(content, fn item -> item["type"] == "text" && item["text"] end)

  defp text(_result), do: nil

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
