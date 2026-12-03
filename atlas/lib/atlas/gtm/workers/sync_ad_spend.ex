defmodule Atlas.GTM.Workers.SyncAdSpend do
  @moduledoc "Reads the ad platforms' recent daily spend into `ad_spend_days`."

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 1_800]

  alias Atlas.GTM.AdSpend

  @impl Oban.Worker
  def perform(_job) do
    case AdSpend.sync() do
      {:ok, _count} -> :ok
      {:error, :not_configured} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
