defmodule Tuist.Automations.Workers.AutomationScheduler do
  @moduledoc false
  # Only waiting ticks are unique, so cron never stacks them. A running tick is
  # kept from overlapping by the lease instead: a node shutdown kills a tick
  # longer than Oban's grace period and leaves its row `executing` until
  # Lifeline's 30-minute rescue, which with `executing` in the unique states
  # blocked every tick, and so every scheduled automation, for that long. The
  # lease is released when the tick dies and expires with a lost node.
  use Oban.Worker,
    max_attempts: 1,
    queue: :default,
    unique: [fields: [:worker], period: :infinity, states: [:available, :scheduled]]

  import Ecto.Query

  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Workers.AlertEvaluationWorker
  alias Tuist.Leases
  alias Tuist.Repo

  @lease_key "automation_scheduler"
  @lease_ttl_ms 30_000

  @impl Oban.Worker
  def perform(_job) do
    case Leases.with_lease(@lease_key, fn _holder -> schedule() end, ttl: @lease_ttl_ms) do
      :busy -> :ok
      :ok -> :ok
    end
  end

  defp schedule do
    alerts = Repo.all(from(a in Alert, where: a.enabled == true))

    Enum.each(alerts, fn alert ->
      if scheduled_alert?(alert) do
        # The scheduler itself runs on a fixed cron (~1 minute). Without
        # including `:completed` in the uniqueness state set, a fast-running
        # evaluation job would move to :completed within seconds, and the next
        # scheduler tick would queue another one — collapsing the effective
        # cadence to the scheduler's interval. Checking `:completed` + the
        # per-alert `period` guarantees we wait at least `cadence` seconds
        # before re-scheduling, regardless of how quickly the previous run
        # finished.
        {:ok, _job} =
          %{alert_id: alert.id}
          |> AlertEvaluationWorker.new(
            unique: [
              keys: [:alert_id],
              period: Alert.cadence_seconds(alert.cadence),
              states: [:available, :scheduled, :executing, :completed]
            ]
          )
          |> Oban.insert()
      end
    end)

    :ok
  end

  defp scheduled_alert?(alert) do
    cond do
      Alert.event_driven?(alert) -> false
      Alert.scoped_evaluation?(alert) -> false
      true -> true
    end
  end
end
