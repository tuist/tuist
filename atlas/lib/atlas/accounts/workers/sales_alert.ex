defmodule Atlas.Accounts.Workers.SalesAlert do
  @moduledoc "Tells the operator's Amp thread that a day's sales checks are ready."

  use Oban.Worker,
    queue: :default,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:alert_id]]

  defmodule Config do
    @moduledoc false

    def url, do: System.get_env("ATLAS_SALES_WEBHOOK_URL")
    def secret, do: System.get_env("ATLAS_SALES_WEBHOOK_SECRET")
  end

  @doc "Queues the message for one day's sales checks. The receiver reads them from Atlas by date."
  def enqueue_nudge(date) do
    if Atlas.AmpWebhook.destination(Config) do
      %{date: date, alert_id: Atlas.UUIDv7.generate()} |> new() |> Oban.insert!()
      :queued
    end
  end

  @impl true
  def perform(%Oban.Job{args: %{"date" => date, "alert_id" => alert_id}}) do
    case Atlas.AmpWebhook.destination(Config) do
      {url, secret} -> Atlas.AmpWebhook.deliver(url, secret, alert_id, %{date: date, alert_id: alert_id})
      nil -> {:cancel, :delivery_disabled}
    end
  end
end
