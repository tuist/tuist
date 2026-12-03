defmodule Atlas.GTM.AdSpendDay do
  @moduledoc """
  One ad's delivery and spend on one day, as the ad platform reports it. The
  reporting timezone and UTC period bounds are explicit; spend is in the account's currency.
  """

  use Atlas.Schema

  schema "ad_spend_days" do
    field :platform, :string
    field :account_id, :string
    field :reporting_timezone, :string
    field :period_start, :utc_datetime
    field :period_end, :utc_datetime
    field :source, :string
    field :medium, :string
    field :campaign, :string
    field :content, :string
    field :site, :string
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
