defmodule Atlas.Accounts.Workers.SuperviseObligations do
  @moduledoc "Checks local sources independently of inference. Never dispatches proposed actions."
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable]]

  alias Atlas.Accounts.SalesReview
  alias Atlas.Accounts.ShadowObligation

  @impl true
  def perform(%Oban.Job{args: %{"root" => root, "members" => ids}}) do
    case ShadowObligation.check(root, ids) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def perform(%Oban.Job{args: args}) when map_size(args) == 0 do
    for {root, members} <- SalesReview.groups() do
      Oban.insert!(new(%{root: root, members: Enum.map(members, & &1.id)}))
    end

    :ok
  end
end
