defmodule Atlas.GTM.Workers.SyncPaidAcquisition do
  @moduledoc "Refreshes complete invoice history for acquisition-linked Stripe customers without changing billing."
  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 1_800]

  alias Atlas.GTM.PaidHistory
  alias Atlas.TuistAcquisition
  alias Atlas.TuistServer

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"customer_id" => customer}}) do
    case PaidHistory.sync(customer) do
      {:error, :not_configured} -> :ok
      result -> result
    end
  end

  def perform(_job) do
    if TuistServer.configured?() do
      with {:ok, rows} <- TuistAcquisition.paid_candidates() do
        customers = rows |> Enum.map(& &1["customer_id"]) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
        PaidHistory.retain_customers(customers)

        customers
        |> Enum.map(&new(%{"customer_id" => &1}))
        |> Oban.insert_all()

        :ok
      end
    else
      :ok
    end
  end
end
