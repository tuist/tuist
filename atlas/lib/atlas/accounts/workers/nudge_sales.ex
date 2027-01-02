defmodule Atlas.Accounts.Workers.NudgeSales do
  @moduledoc "Sends one Amp message each weekday when sales checks need attention."
  use Oban.Worker, queue: :default, max_attempts: 3

  alias Atlas.Accounts.ShadowObligation

  @impl true
  def perform(_job) do
    {:ok, _} = ShadowObligation.nudge(Date.utc_today())
    :ok
  end
end
