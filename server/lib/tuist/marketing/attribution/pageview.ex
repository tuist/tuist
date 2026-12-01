defmodule Tuist.Marketing.Attribution.Pageview do
  @moduledoc """
  A page a browser rendered on one of the public sites (tuist.dev or
  struo.run). `entrance` marks the first page of a visit: one reached from
  another site or without a `Referer`. Anonymous: no IP address, user agent
  or identifier.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "marketing_pageviews" do
    field :id, Ch, type: "UUID"
    field :site, Ch, type: "LowCardinality(String)"
    field :path, Ch, type: "String"
    field :locale, Ch, type: "LowCardinality(String)"
    field :entrance, Ch, type: "Bool"
    field :referrer_host, Ch, type: "LowCardinality(String)"
    field :source, Ch, type: "LowCardinality(String)"
    field :medium, Ch, type: "LowCardinality(String)"
    field :campaign, Ch, type: "String"
    field :content, Ch, type: "String"
    field :inserted_at, Ch, type: "DateTime64(6)"
  end
end
