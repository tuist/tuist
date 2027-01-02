defmodule Atlas.Accounts.Workers.SalesAlert do
  @moduledoc "Delivers an opaque sales attention signal to the operator's Amp thread."

  use Oban.Worker,
    queue: :default,
    max_attempts: 10,
    unique: [period: :infinity, keys: [:alert_id]]

  defmodule Config do
    @moduledoc false

    def url, do: System.get_env("ATLAS_SALES_WEBHOOK_URL")
    def secret, do: System.get_env("ATLAS_SALES_WEBHOOK_SECRET")
  end

  def enqueue(account_id, alert_id) do
    if Atlas.AmpWebhook.destination(Config) do
      %{account_id: Ecto.UUID.cast!(account_id), alert_id: Ecto.UUID.cast!(alert_id)}
      |> new()
      |> Oban.insert!()
    end

    :ok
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

  def perform(%Oban.Job{args: %{"account_id" => account_id, "alert_id" => alert_id}}) do
    with {url, secret} <- Atlas.AmpWebhook.destination(Config),
         {:ok, account_id} <- Ecto.UUID.cast(account_id),
         {:ok, alert_id} <- Ecto.UUID.cast(alert_id) do
      Atlas.AmpWebhook.deliver(url, secret, alert_id, %{account_id: account_id, alert_id: alert_id})
    else
      nil -> {:cancel, :delivery_disabled}
      :error -> {:cancel, :invalid_ids}
    end
  end
end
