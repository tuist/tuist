defmodule Atlas.MCP.Tools.SendEmailBroadcast do
  @moduledoc false

  use Atlas.MCP.Tool,
    name: "send_email_broadcast",
    schema: %{
      "type" => "object",
      "required" => ["audience_id", "subject", "body_markdown"],
      "properties" => %{
        "audience_id" => %{"type" => "string"},
        "subject" => %{"type" => "string"},
        "body_markdown" => %{"type" => "string"},
        "from_name" => %{"type" => "string"},
        "from_email" => %{"type" => "string"},
        "reply_to_email" => %{"type" => "string"}
      }
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{"broadcast" => Atlas.MCP.Serializers.GTMEmail.broadcast_schema()},
      "required" => ["broadcast"],
      "additionalProperties" => false
    }

  alias Atlas.GTM
  alias Atlas.GTM.Audiences
  alias Atlas.MCP.Serializers.GTMEmail
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Prepare an email broadcast to a subscribed Atlas audience. This creates a fixed delivery record for every current recipient. Every broadcast needs the person's approval of the exact message: the first call files a request and returns a link, the person approves it in Atlas, and the same call with identical arguments then stores it once with status `awaiting_approval`. Nothing is sent until a second person, not the one who called, approves it under Outbound > Email in Atlas, so say that it is waiting, not sent. Never approve it yourself. Broadcasts leave from, and take replies at, the company address Atlas is configured with, so omit from_email and reply_to_email."
  end

  def execute(conn, args) do
    with audience when not is_nil(audience) <- GTM.get_email_audience(args["audience_id"]),
         attrs = Map.take(args, ~w(subject body_markdown from_name from_email reply_to_email)),
         # Nobody should approve a message that would then be refused.
         %Ecto.Changeset{valid?: true} <- GTM.change_email_broadcast(audience, attrs),
         recipient_emails = audience |> Audiences.subscribed_recipients() |> Enum.map(& &1.email),
         :ok <-
           Tool.authorize_send(
             conn,
             "send-email-broadcast",
             # The name is the agent's to choose and membership can change, so
             # the person approves who the broadcast reaches now.
             Map.merge(attrs, %{
               "audience_id" => audience.id,
               "audience_name" => audience.name,
               "recipient_emails" => recipient_emails
             }),
             "Sending a broadcast"
           ),
         {:ok, broadcast} <-
           GTM.queue_email_broadcast(
             audience,
             Map.put(attrs, "expected_recipient_emails", recipient_emails),
             Tool.current_user(conn)
           ) do
      {:ok, %{broadcast: GTMEmail.broadcast(broadcast)}}
    else
      nil ->
        {:error, "Email audience not found."}

      %Ecto.Changeset{} = changeset ->
        {:error, "Could not queue broadcast: #{Tool.format_changeset_errors(changeset)}"}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, "Could not queue broadcast: #{Tool.format_changeset_errors(changeset)}"}

      {:error, :recipients_changed} ->
        {:error,
         "The audience's recipients changed since the broadcast was approved. Call again to request a new approval."}

      {:error, message} when is_binary(message) ->
        {:error, message}

      {:error, reason} ->
        {:error, "Could not queue broadcast: #{inspect(reason)}"}
    end
  end
end
