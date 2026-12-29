defmodule TuistOps.SlackText do
  @moduledoc """
  Makes requester-written text safe to place on one line of an approval
  card's mrkdwn, so it reads as text and cannot pose as part of the card.
  """

  @doc """
  Escapes `<` and `>` so the text cannot open a mention, channel ping or
  disguised `<url|label>` link, and escapes every `&` that does not already
  start `&amp;`, `&lt;` or `&gt;`: slash-command text arrives with Slack's
  escaping applied, while form text arrives raw. Line breaks become spaces so
  the text cannot start a line that looks like another field, such as
  "*Approver:*". Pair it with `verbatim: true` on the text object so Slack
  does not turn a plain "@here" into a mention.
  https://docs.slack.dev/messaging/formatting-message-text#escaping
  """
  def inline(text) when is_binary(text) do
    text
    |> String.replace(~r/&(?!(?:amp|lt|gt);)/, "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace(~r/\s*\R\s*/u, " ")
  end
end
