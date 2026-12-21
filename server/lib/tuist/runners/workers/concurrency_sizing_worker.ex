defmodule Tuist.Runners.Workers.ConcurrencySizingWorker do
  @moduledoc """
  Grows paid accounts' runner concurrency from recurring usage and recent
  queue pressure. Sizing failures retry through Oban; no claim bypass exists.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [fields: [:worker, :args], period: :infinity, states: :incomplete]

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Runners.ConcurrencySizing

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"mode" => "daily"}}), do: ConcurrencySizing.sweep(:daily)

  # One account/platform whose claim admission refused (`ConcurrencySizing.request/2`).
  def perform(%Oban.Job{args: %{"account_id" => account_id, "platform" => platform}})
      when platform in ["linux", "macos"] do
    case Repo.get(Account, account_id) do
      nil -> :ok
      account -> with({:ok, _} <- ConcurrencySizing.grow(account, String.to_existing_atom(platform), :queue), do: :ok)
    end
  end

  def perform(%Oban.Job{}), do: ConcurrencySizing.sweep(:queue)
end
