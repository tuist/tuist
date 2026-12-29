defmodule Tuist.Marketing.Attribution.AgentRead do
  @moduledoc """
  A page of a public site that a Cloudflare-verified bot or agent fetched,
  with Cloudflare's category for it (such as "AI Assistant") and the bot's
  product name read off its user agent (such as "ChatGPT-User"). These
  fetches run no JavaScript, so the pageview beacon never counts them. No IP
  address, full user agent or identifier is stored.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "marketing_agent_reads" do
    field :id, Ch, type: "UUID"
    field :site, Ch, type: "LowCardinality(String)"
    field :path, Ch, type: "String"
    field :locale, Ch, type: "LowCardinality(String)"
    field :category, Ch, type: "LowCardinality(String)"
    field :agent, Ch, type: "LowCardinality(String)"
    field :inserted_at, Ch, type: "DateTime64(6)"
  end
end
