defmodule Tuist.Marketing.Attribution.Conversion do
  @moduledoc """
  A count of one step toward becoming a user, by the page of a public site
  that led to it: a browser sign-up (`kind` "signup", `path` the marketing or
  documentation page the visitor was on before the sign-up form) or a click
  on a "Talk to us" booking link (`kind` "talk_to_us", `path` the page it was
  clicked on).

  It holds no visitor hash, IP address, user agent or account identifier, and
  only the week (`week`, its Monday) rather than the time, so a row cannot be
  matched to a sign-up by when it happened.
  """
  use Ecto.Schema
  use Tuist.Ingestion.Bufferable

  @primary_key false
  schema "marketing_conversions" do
    field :id, Ch, type: "UUID"
    field :site, Ch, type: "LowCardinality(String)"
    field :kind, Ch, type: "LowCardinality(String)"
    field :path, Ch, type: "String"
    field :week, Ch, type: "Date"
  end
end
