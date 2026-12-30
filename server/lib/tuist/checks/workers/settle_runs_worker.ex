defmodule Tuist.Checks.Workers.SettleRunsWorker do
  @moduledoc """
  Catches up check runs that stopped moving (`Tuist.Checks.settle_stale_runs/0`).
  """
  use Oban.Worker, queue: :checks, max_attempts: 1

  alias Tuist.Checks
  alias Tuist.Telemetry

  @impl Oban.Worker
  def perform(_job) do
    :telemetry.execute(Telemetry.event_name_check_runs_settled(), %{count: Checks.settle_stale_runs()}, %{})
  end
end
