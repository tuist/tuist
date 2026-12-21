defmodule Tuist.Kura.Workers.ComputePlacementWorker do
  @moduledoc """
  Places one account's cache beside the Linux compute when it starts using
  remote execution (`Tuist.RemoteExecution.place_near_compute/1`), instead of
  after the hourly sweep sees its first remote actions. Its first builds would
  otherwise read their cache from another region.

  Applies the proposal only within the automatic budget for its kind that
  `Tuist.Kura.Workers.PlacementWorker` spends, so a budget of zero still stops
  it, and leaves it open for an operator or the next sweep otherwise.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [fields: [:worker, :args], keys: [:account_id], period: 3600]

  alias Tuist.Kura
  alias Tuist.Kura.PlacementProposals
  alias Tuist.Kura.Regions

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id}}) do
    with %{to_region: to_region, kind: kind} = proposal <- PlacementProposals.sweep_compute_account(account_id),
         true <- to_region == Regions.linux_compute_region(),
         true <- within_budget?(kind) do
      Kura.apply_placement_proposal(proposal, "automatic")
    end

    :ok
  end

  defp within_budget?(kind) do
    spent =
      DateTime.utc_now()
      |> DateTime.add(-86_400, :second)
      |> PlacementProposals.automatic_applies_since()

    case Map.fetch!(PlacementProposals.automatic_apply_budgets(), kind) do
      :unlimited -> true
      allowed -> allowed > Map.fetch!(spent, kind)
    end
  end
end
