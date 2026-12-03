defmodule Atlas.GTM.AdSpend.Config do
  @moduledoc "Runtime configuration for the ad spend sync, read through a function so tests can stub it."

  @doc "The account-scoped OpenAI Advertiser API key, or nil when the sync is not configured."
  def openai_api_key do
    case Application.get_env(:atlas, :openai_ads, [])[:api_key] do
      key when is_binary(key) and key != "" -> key
      _key -> nil
    end
  end

  # Explicit operator-supplied mapping, not a general campaign-name join. The
  # first campaign's platform IDs are not yet available; names are exact and
  # account-scoped. Prefer campaign_id/ad_id in future mappings once verified.
  def mappings do
    Application.get_env(:atlas, :ad_attribution_mappings, [
      %{
        account_id: "adacct_6b0bd0ae51e48193869ad6ce75cfc18f",
        campaign_name: "runners-2026-12",
        ad_name: "runners-image",
        source: "chatgpt",
        medium: "cpc",
        campaign: "runners-2026-12",
        content: "runners-image",
        site: "tuist.dev"
      }
    ])
  end
end
