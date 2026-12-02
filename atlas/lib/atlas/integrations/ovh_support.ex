defmodule Atlas.Integrations.OVHSupport do
  @moduledoc """
  OVHcloud US support tickets through the caller's own `ovh-orders` OAuth
  session, the identity the proxied OVH tools use.

  This calls OVH's REST API (`/support/tickets`) directly, like
  `ovh_set_server_display_name` and the OVH invoice tools, rather than proxying
  OVH's `v1_support` MCP section, which would need every person to connect a
  fourth OVH session. The session's OAuth scope is `all`; what it can do on
  `/support` is bounded by the person's OVH IAM policy
  (`account:apiovh:support/tickets/*`), which a 401/403 names.

  Reads run on the caller's word. Opening, replying to and closing a ticket
  speak to OVH for the whole account, so each waits for the caller to approve
  that exact call, recorded under `ovh-orders`.
  """

  alias Atlas.MCP
  alias Atlas.MCP.Proxy
  alias Atlas.Users.User

  @server "ovh-orders"
  @api "https://api.us.ovhcloud.com/1.0"
  @ticket_fields ~w(ticketId ticketNumber subject state type category product serviceName creationDate updateDate lastMessageFrom canBeClosed)
  @message_fields ~w(messageId from creationDate body)

  @doc "The newest `limit` tickets matching OVH's own filters, with their details."
  def list_tickets(user, filters, limit) do
    with {:ok, token} <- access_token(user),
         {:ok, ids} when is_list(ids) <- request(token, :get, "/support/tickets", params: filters) do
      ids = ids |> Enum.filter(&is_integer/1) |> Enum.sort(:desc)

      tickets =
        ids
        |> Enum.take(limit)
        |> Enum.reduce_while({:ok, []}, fn id, {:ok, acc} ->
          case ticket(token, id) do
            {:ok, ticket} -> {:cont, {:ok, [ticket | acc]}}
            error -> {:halt, error}
          end
        end)

      with {:ok, tickets} <- tickets, do: {:ok, %{tickets: Enum.reverse(tickets), total: length(ids)}}
    else
      {:ok, _body} -> {:error, "OVH returned an invalid ticket list."}
      error -> error
    end
  end

  @doc "A ticket and its messages, oldest first, by `ticketId` or by the `ticketNumber` OVH's console shows."
  def get_ticket(user, ref) do
    with {:ok, token} <- access_token(user),
         {:ok, id} <- ticket_id(token, ref),
         {:ok, ticket} <- ticket(token, id),
         {:ok, messages} when is_list(messages) <- request(token, :get, "/support/tickets/#{id}/messages") do
      messages =
        messages
        |> Enum.map(&Map.take(&1, @message_fields))
        |> Enum.sort_by(&{&1["creationDate"], &1["messageId"]})

      {:ok, %{ticket: ticket, messages: messages}}
    else
      {:ok, _body} -> {:error, "OVH returned invalid ticket messages."}
      error -> error
    end
  end

  @doc "The ticket's summary, read with the caller's session."
  def fetch_ticket(user, ticket_id) do
    with {:ok, token} <- access_token(user), do: ticket(token, ticket_id)
  end

  def create_ticket(user, args) do
    with {:ok, token} <- access_token(user),
         {:ok, %{"ticketId" => _} = created} <- request(token, :post, "/support/tickets/create", json: args) do
      {:ok, Map.take(created, ["ticketId", "ticketNumber", "messageId"])}
    else
      {:ok, _body} -> {:error, "OVH returned no ticketId. Check ovh_list_support_tickets before opening it again."}
      error -> error
    end
  end

  def reply(user, ticket_id, body) do
    with {:ok, token} <- access_token(user),
         {:ok, _body} <- request(token, :post, "/support/tickets/#{ticket_id}/reply", json: %{"body" => body}) do
      :ok
    end
  end

  def close(user, ticket_id) do
    with {:ok, token} <- access_token(user),
         {:ok, _body} <- request(token, :post, "/support/tickets/#{ticket_id}/close") do
      :ok
    end
  end

  @doc "Checks a tool's arguments against its input schema before anything reaches OVH or files an approval."
  def validate(tool, args) do
    case ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(tool.input_schema()), args) do
      :ok -> :ok
      {:error, _errors} -> {:error, "Arguments do not match the #{tool.name()} schema."}
    end
  end

  @doc """
  Runs only on the caller's approval of this exact call over Atlas MCP: the first
  call files the request and returns its link, the identical call after approval
  passes once.
  """
  def approve(%{assigns: %{current_user: %User{} = user, audit_interface: "mcp"}}, tool, args, action) do
    case MCP.authorize_tool_call(user, @server, tool, args) do
      {:ok, _approval} ->
        :ok

      {:approval_required, approval} ->
        {:error,
         "#{action} needs a person's approval for this exact call. Ask the person you are working for to approve " <>
           "request #{approval.id} at #{AtlasWeb.Endpoint.url()}/approvals/#{approval.id} " <>
           "(it expires at #{DateTime.to_iso8601(approval.expires_at)}), then repeat the call with identical " <>
           "arguments. Never approve it yourself."}
    end
  end

  def approve(_conn, _tool, _args, _action),
    do: {:error, "OVH support ticket writes need a person's approval and are only callable over Atlas MCP."}

  defp ticket_id(_token, %{"ticketId" => id}) when is_integer(id), do: {:ok, id}

  defp ticket_id(token, %{"ticketNumber" => number}) when is_integer(number) do
    case request(token, :get, "/support/tickets", params: [ticketNumber: number]) do
      {:ok, [id]} when is_integer(id) -> {:ok, id}
      {:ok, []} -> {:error, "No OVH support ticket numbered #{number} in your account."}
      {:ok, _ids} -> {:error, "OVH returned several tickets numbered #{number}; pass ticketId instead."}
      error -> error
    end
  end

  defp ticket_id(_token, _ref), do: {:error, "Pass ticketId or ticketNumber."}

  defp ticket(token, id) do
    case request(token, :get, "/support/tickets/#{id}") do
      {:ok, %{"ticketId" => _} = ticket} -> {:ok, Map.take(ticket, @ticket_fields)}
      {:ok, _body} -> {:error, "OVH returned invalid details for ticket #{id}."}
      error -> error
    end
  end

  defp access_token(user) do
    with {:ok, server} <- Proxy.fetch_server(@server),
         false <- server.shared_oauth,
         {:ok, token} <- MCP.access_token_for(user, server) do
      {:ok, token}
    else
      _ -> {:error, "Connect your own #{@server} account at #{AtlasWeb.Endpoint.url()}/admin/mcps, then retry."}
    end
  end

  defp request(token, method, path, opts \\ []) do
    opts = [method: method, url: @api <> path, auth: {:bearer, token}, retry: false, redirect: false] ++ opts

    case Req.request(opts) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} when status in [401, 403] ->
        {:error,
         "OVH rejected #{label(method)} #{path} for your #{@server} session (HTTP #{status}). Reconnect it at " <>
           "#{AtlasWeb.Endpoint.url()}/admin/mcps; if that does not help, your OVH user lacks the " <>
           "account:apiovh:support/tickets/* IAM actions this needs (an OVH account admin grants them), " <>
           "so file or follow the ticket in the OVH console."}

      {:ok, %Req.Response{status: 404}} ->
        {:error, "OVH could not find #{path} in your account."}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, "OVH returned HTTP #{status} for #{label(method)} #{path}: #{message(body)}"}

      {:error, _reason} when method == :get ->
        {:error, "Could not reach OVH's API for GET #{path}. Retry."}

      # A write that timed out may still have reached OVH; opening a ticket twice
      # files two.
      {:error, _reason} ->
        {:error,
         "Could not reach OVH's API for #{label(method)} #{path}; it may still have applied. Check with " <>
           "ovh_get_support_ticket or ovh_list_support_tickets before calling again."}
    end
  end

  defp message(%{"message" => message}) when is_binary(message), do: message
  defp message(body), do: inspect(body)

  defp label(method), do: method |> Atom.to_string() |> String.upcase()
end
