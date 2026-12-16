defmodule TuistOps.Paging.SlackClient do
  @moduledoc """
  Posts as the customer-facing "Tuist On-call" Slack app, whose bot
  token is separate from Tuist Ops' (`TuistOps.JIT.SlackClient`).
  """

  alias TuistOps.Environment

  @chat_post_message_url "https://slack.com/api/chat.postMessage"

  @doc "Posts plain `text` as a reply in the thread of `thread_ts`."
  def reply(channel_id, thread_ts, text) do
    @chat_post_message_url
    |> Req.post(
      headers: [{"authorization", "Bearer #{Environment.oncall_slack_bot_token()}"}],
      json: %{channel: channel_id, thread_ts: thread_ts, text: text, unfurl_links: false}
    )
    |> case do
      {:ok, %Req.Response{status: status, body: %{"ok" => true}}} when status in 200..299 ->
        :ok

      {:ok, %Req.Response{body: %{"ok" => false, "error" => error}}} ->
        {:error, {:slack_error, error}}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_status, status, body}}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  end
end
