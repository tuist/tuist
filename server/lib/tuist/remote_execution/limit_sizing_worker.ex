defmodule Tuist.RemoteExecution.LimitSizingWorker do
  @moduledoc """
  Grows one account's remote execution limits after its scheduler held
  actions back for them (`Tuist.RemoteExecution.Limits.request/2`).
  """
  use Oban.Worker,
    queue: :remote_execution_maintenance,
    max_attempts: 3,
    unique: [fields: [:worker, :args], keys: [:account_id], period: :infinity, states: :incomplete]

  alias Tuist.RemoteExecution.Limits

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id, "vcpus" => vcpus, "memory_gb" => memory_gb}}) do
    with {:ok, _} <- Limits.grow(account_id, %{vcpus: vcpus, memory_gb: memory_gb}), do: :ok
  end
end
