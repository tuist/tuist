defmodule Atlas.GTM.AdSpendDay do
  @moduledoc """
  One ad's delivery and spend on one day, as the ad platform reports it. The
  day is in the ad account's time zone, and spend in its currency.
  """

  use Atlas.Schema

  schema "ad_spend_days" do
    field :platform, :string
    field :ad_id, :string
    field :day, :date
    field :campaign_id, :string
    field :campaign_name, :string
    field :ad_name, :string
    field :impressions, :integer, default: 0
    field :clicks, :integer, default: 0
    field :spend, :decimal, default: Decimal.new(0)
    field :currency, :string

    timestamps(type: :utc_datetime)
  end
end
