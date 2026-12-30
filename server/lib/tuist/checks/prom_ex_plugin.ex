defmodule Tuist.Checks.PromExPlugin do
  @moduledoc """
  Counts the check runs that finished, by status and event, and those
  `Tuist.Checks.settle_stale_runs/0` had to catch up.
  """
  use PromEx.Plugin

  alias Tuist.Telemetry

  @impl true
  def event_metrics(_opts) do
    Event.build(
      :tuist_checks_event_metrics,
      [
        sum(
          [:tuist, :checks, :runs, :finished, :total],
          event_name: Telemetry.event_name_check_run_finished(),
          measurement: :count,
          description: "Check runs that finished.",
          tags: [:status, :event]
        ),
        sum(
          [:tuist, :checks, :runs, :settled, :total],
          event_name: Telemetry.event_name_check_runs_settled(),
          measurement: :count,
          description: "Check runs that stopped moving and had to be caught up."
        )
      ]
    )
  end
end
