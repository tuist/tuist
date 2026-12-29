defmodule Tuist.AppBuilds.Workers.WarmRackWorker do
  @moduledoc """
  Copies one Preview build into an in-rack store
  (`Tuist.AppBuilds.RackStorage.copy/3`). The copy is only a cache, so it
  gives up after three attempts, such as when the bucket is at its quota.
  """
  use Oban.Worker,
    queue: :default,
    priority: 3,
    max_attempts: 3,
    unique: [keys: [:store, :key], states: [:available, :scheduled, :executing, :retryable]]

  alias Tuist.Accounts.Account
  alias Tuist.AppBuilds.RackStorage
  alias Tuist.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"store" => store, "key" => key, "account_id" => account_id}}) do
    case Repo.get(Account, account_id) do
      nil -> :ok
      account -> RackStorage.copy(store, key, account)
    end
  end

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 10)
end
