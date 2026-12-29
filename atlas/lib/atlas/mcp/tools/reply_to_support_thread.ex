defmodule Atlas.MCP.Tools.ReplyToSupportThread do
  use Atlas.MCP.Tool,
    name: "reply_to_support_thread",
    schema: %{
      "type" => "object",
      "required" => ["thread_id", "body"],
      "properties" => %{
        "thread_id" => %{"type" => "string"},
        "body" => %{
          "type" => "string",
          "description" =>
            "Customer reply to queue for delivery. Interpreted as Markdown: it is rendered to sanitized HTML for the email body and to a plain-text alternative for clients that cannot show HTML, so headings, bold, links, and lists all work. Write it as Markdown, not HTML."
        },
        "reply_all" => %{"type" => "boolean"},
        "attachments" => %{
          "type" => "array",
          "maxItems" => 5,
          "description" =>
            "Optional files to send with the reply. Each file can be at most 5 megabytes; all files together can be at most 15 megabytes.",
          "items" => %{
            "type" => "object",
            "required" => ["filename", "content_base64"],
            "properties" => %{
              "filename" => %{"type" => "string"},
              "content_type" => %{"type" => "string"},
              "content_base64" => %{
                "type" => "string",
                "description" => "File bytes encoded using Base64."
              }
            }
          }
        }
      }
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "thread" => Atlas.MCP.Serializers.Support.thread_schema(),
        "message" => Atlas.MCP.Serializers.Support.message_schema()
      },
      "required" => ["thread", "message"],
      "additionalProperties" => false
    }

  alias Atlas.MCP.Serializers.Support, as: SupportSerializer
  alias Atlas.MCP.Tool
  alias Atlas.Support

  @impl EMCP.Tool
  def description,
    do:
      "Queue a reply to a customer support conversation through contact@tuist.dev. The body is written in Markdown and delivered as sanitized HTML (with a plain-text fallback). Every reply needs the person's approval of the exact reply: the first call files a request and returns a link, the person approves it in Atlas, and the same call with identical arguments then queues it once. Never approve it yourself."

  def execute(conn, %{"thread_id" => id} = args) do
    with :ok <- Tool.authorize_scope(conn, "support:write", "Support tools"),
         {:ok, reply_attrs} <- reply_attrs(args),
         {:ok, reply_attrs} <- approve(conn, id, reply_attrs) do
      case Support.reply(id, reply_attrs, Tool.current_user(conn)) do
        {:ok, %{thread: thread, message: message}} ->
          {:ok, %{thread: SupportSerializer.thread(thread), message: SupportSerializer.message(message)}}

        {:error, :not_found} ->
          {:error, "Support conversation not found: #{id}"}

        {:error, :body_required} ->
          {:error, "body is required."}

        {:error, :recipients_changed} ->
          {:error,
           "The conversation's recipients changed since the reply was approved. Call again to request a new approval."}

        {:error, reason} ->
          {:error, "Could not queue support reply: #{inspect(reason)}"}
      end
    end
  end

  def execute(_conn, _args), do: {:error, "thread_id and body are required."}

  @preview_chars 20_000

  # The thread's sender, and anyone they copied, may be whoever wrote the mail
  # the agent just read, so the person approves the resolved recipients, the
  # text and each file's whole text, and the reply goes to those
  # recipients or to nobody.
  defp approve(conn, id, reply_attrs) do
    case Support.get_thread(id) do
      nil ->
        {:error, "Support conversation not found: #{id}"}

      thread ->
        {to, cc} = recipients = Support.reply_recipients(thread, reply_attrs["reply_all"] in [true, "true", "on"])

        with {:ok, attachments} <- summarize_attachments(reply_attrs["attachments"]),
             :ok <-
               Tool.authorize_send(
                 conn,
                 "reply-to-support-thread",
                 %{
                   "thread_id" => thread.id,
                   "to_emails" => to,
                   "cc_emails" => cc,
                   "body" => reply_attrs["body"],
                   "attachments" => attachments
                 },
                 "Replying to a support conversation"
               ) do
          {:ok, Map.put(reply_attrs, "expected_recipients", recipients)}
        end
    end
  end

  defp summarize_attachments(attachments) do
    Enum.reduce_while(attachments, {:ok, []}, fn attachment, {:ok, summaries} ->
      case attachment_summary(attachment) do
        {:ok, summary} -> {:cont, {:ok, summaries ++ [summary]}}
        error -> {:halt, error}
      end
    end)
  end

  # The person must be able to read everything that leaves, so a file goes out
  # from an agent only when its whole text fits on the approval.
  defp attachment_summary(attachment) do
    if String.valid?(attachment.body) and not String.contains?(attachment.body, <<0>>) and
         String.length(attachment.body) <= @preview_chars do
      {:ok,
       %{
         "filename" => attachment.filename,
         "content_type" => attachment.content_type,
         "byte_size" => byte_size(attachment.body),
         "sha256" => :sha256 |> :crypto.hash(attachment.body) |> Base.encode16(case: :lower),
         "text" => attachment.body
       }}
    else
      {:error,
       "#{attachment.filename} cannot be approved: agents may attach only text files of at most #{@preview_chars} " <>
         "characters, so the person can read all of it. Send other files from the Atlas support inbox."}
    end
  end

  defp reply_attrs(args) do
    with {:ok, attachments} <- decode_attachments(Map.get(args, "attachments", [])) do
      {:ok,
       args
       |> Map.take(["body", "reply_all"])
       |> Map.put("attachments", attachments)}
    end
  end

  defp decode_attachments(attachments) when is_list(attachments) do
    attachments
    |> Enum.reduce_while({:ok, []}, fn attachment, {:ok, decoded} ->
      case decode_attachment(attachment) do
        {:ok, attachment} -> {:cont, {:ok, [attachment | decoded]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, decoded} -> {:ok, Enum.reverse(decoded)}
      error -> error
    end
  end

  defp decode_attachments(_attachments), do: {:error, "attachments must be a list."}

  defp decode_attachment(%{"filename" => filename, "content_base64" => encoded} = attachment)
       when is_binary(filename) and is_binary(encoded) do
    case Base.decode64(encoded, ignore: :whitespace) do
      {:ok, body} ->
        content_type =
          case Map.get(attachment, "content_type") do
            content_type when is_binary(content_type) and content_type != "" -> content_type
            _content_type -> MIME.from_path(filename)
          end

        {:ok,
         %{
           filename: filename,
           content_type: content_type,
           body: body
         }}

      :error ->
        {:error, "attachments must contain valid Base64 file data."}
    end
  end

  defp decode_attachment(_attachment), do: {:error, "attachments require filename and content_base64."}
end
