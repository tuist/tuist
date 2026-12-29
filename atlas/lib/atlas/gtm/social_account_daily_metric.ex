defmodule Atlas.GTM.SocialAccountDailyMetric do
  @moduledoc """
  One day's totals across all posts of a personal LinkedIn account, as
  LinkedIn's member post analytics reports them. LinkedIn does not let Atlas
  list a member's posts, so these accounts have no `social_posts` rows.
  """

  use Atlas.Schema

  alias Atlas.GTM.SocialAccount

  @metrics [:impressions, :reactions, :comments, :reposts]

  def metrics, do: @metrics

  schema "social_account_daily_metrics" do
    field :day, :date
    field :impressions, :integer, default: 0
    field :reactions, :integer, default: 0
    field :comments, :integer, default: 0
    field :reposts, :integer, default: 0

    belongs_to :social_account, SocialAccount

    timestamps(type: :utc_datetime)
  end
end
