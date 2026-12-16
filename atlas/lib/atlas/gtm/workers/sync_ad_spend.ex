defmodule Atlas.GTM.Workers.SyncAdSpend do
  @moduledoc "Reads the ad platforms' recent daily spend into `ad_spend_days`."

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 1_800]

  alias Atlas.GTM.AdSpend

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"start_date" => first, "end_date" => last}}) do
    with {:ok, first} <- Date.from_iso8601(first),
         {:ok, last} <- Date.from_iso8601(last) do
      result(AdSpend.sync_range({first, last}))
    end
  end

  def perform(_job), do: result(AdSpend.sync())

  defp result(outcome) do
    case outcome do
      {:ok, _count} -> :ok
      {:error, :not_configured} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
