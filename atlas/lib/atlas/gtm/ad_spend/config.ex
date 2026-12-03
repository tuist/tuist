defmodule Atlas.GTM.AdSpend.Config do
  @moduledoc "Runtime configuration for the ad spend sync, read through a function so tests can stub it."

  @doc "The account-scoped OpenAI Advertiser API key, or nil when the sync is not configured."
  def openai_api_key do
    case Application.get_env(:atlas, :openai_ads, [])[:api_key] do
      key when is_binary(key) and key != "" -> key
      _key -> nil
    end
  end
end
