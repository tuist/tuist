defmodule Tuist.Automations.ProjectSignals do
  @moduledoc "Routes project events to existing subscribers and matching automations."
  use Oban.Worker, queue: :automation_notifications, max_attempts: 5

  import Ecto.Query

  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.MCP.Events.Publisher
  alias Tuist.MCP.Events.Queue
  alias Tuist.Repo
  alias Tuist.Signals
  alias Tuist.Webhooks.Dispatcher

  def dispatch(event, project_id, data) do
    source_id =
      case data do
        %{"build_id" => id, "build_system" => system} -> "#{system}:#{id}"
        %{"test_run_id" => id} -> id
        %{"preview_id" => id} -> id
      end

    if event != "preview.published", do: Publisher.publish(event, data, source_id)
    route(event, project_id, [{data, source_id}])
  end

  def dispatch_batch(_event, _project_id, []), do: :ok

  def dispatch_batch(event, project_id, entries) do
    Publisher.publish_batch(event, entries, %{"project_id" => project_id})
    route(event, project_id, entries)
  end

  defp route(event, project_id, entries) do
    Dispatcher.dispatch_project_events(event, project_id, entries)
    monitor = Signals.project_monitor(event)

    alerts =
      Repo.all(
        from a in Alert,
          where: a.enabled and a.project_id == ^project_id and a.monitor_type == ^monitor,
          select: {a.id, a.baseline_generation}
      )

    alerts
    |> Stream.flat_map(fn {alert_id, generation} ->
      Stream.map(entries, fn {data, source_id} ->
        key = Queue.key(["automation", alert_id, event, source_id])
        {key, new(%{alert_id: alert_id, generation: generation, event: event, source_id: source_id, data: data})}
      end)
    end)
    |> Stream.chunk_every(100)
    |> Enum.each(&Queue.enqueue_fanout/1)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    Repo.transaction(fn ->
      alert =
        Repo.one(
          from a in Alert,
            where:
              a.id == ^args["alert_id"] and a.enabled and
                a.baseline_generation == ^args["generation"] and a.monitor_type == ^Signals.project_monitor(args["event"]),
            lock: "FOR SHARE"
        )

      if alert do
        case deliver(alert, args["data"], :triggered, args["source_id"]) do
          :ok -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end
      end
    end)
  end

  def deliver(alert, data, phase, source_id) do
    actions =
      case phase do
        :triggered -> alert.trigger_actions
        :recovered -> if alert.recovery_enabled, do: alert.recovery_actions, else: []
      end

    entity = %{type: :project, id: alert.project_id, data: data}

    with :ok <- ActionExecutor.execute_actions(actions, alert, entity, phase) do
      publish(alert, phase, source_id, data)
    end
  end

  def publish(alert, phase, source_id, data) do
    target =
      data
      |> Map.take(~w(test_case_id build_id test_run_id preview_id))
      |> Map.merge(%{"project_id" => alert.project_id, "automation_id" => alert.id})

    Publisher.publish(Signals.automation_event(phase), target, "#{alert.id}:#{alert.monitor_type}:#{source_id}")
  end
end
