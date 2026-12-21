defmodule Tuist.Automations.Workers.AlertEvaluationBatchWorker do
  @moduledoc false
  use Oban.Worker,
    queue: :alert_evaluation_batches,
    max_attempts: 5,
    unique: [
      period: :infinity,
      keys: [:alert_id, :baseline_generation, :batch_id],
      states: [:available, :scheduled, :retryable]
    ]

  alias Tuist.Automations
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Workers.AlertEvaluationWorker

  @batch_size 200

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 4)

  def enqueue(alert, triggered_ids, scope, active_events) do
    active_events = active_events || Automations.list_active_alert_events(alert, scope)
    active_ids = MapSet.new(active_events, & &1.test_case_id)
    active_ids = if scope, do: MapSet.intersection(active_ids, MapSet.new(scope)), else: active_ids
    triggered_ids = MapSet.new(triggered_ids)

    # Include active tests whose condition may have cleared. Capture identifiers,
    # not decisions: queued batches re-read measurements and history when run.
    triggered_ids
    |> MapSet.symmetric_difference(active_ids)
    |> Enum.sort()
    |> Enum.chunk_every(@batch_size)
    |> Enum.each(fn ids ->
      # The ids travel in `meta`, which has no index: `args`' GIN index records
      # every value of every row. `batch_id` keeps a waiting batch with the
      # same ids unique, as the whole `args` did.
      %{alert_id: alert.id, baseline_generation: alert.baseline_generation, batch_id: batch_id(ids)}
      |> new(meta: %{test_case_ids: ids})
      |> Oban.insert!()
    end)

    :ok
  end

  defp batch_id(ids), do: ids |> Enum.join(":") |> then(&:crypto.hash(:sha256, &1)) |> Base.encode16(case: :lower)

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, args: args, meta: meta}) do
    # Jobs enqueued before the ids moved to `meta` carry them in `args`.
    ids = Map.get(meta || %{}, "test_case_ids") || Map.fetch!(args, "test_case_ids")
    evaluate(args, ids, job_id)
  end

  defp evaluate(%{"alert_id" => id, "baseline_generation" => generation}, ids, job_id) when length(ids) <= @batch_size do
    case Automations.get_alert(id) do
      {:ok, %Alert{enabled: true, baseline_generation: ^generation, baseline_established_at: at} = alert}
      when not is_nil(at) ->
        if Alert.recovery_ledger?(alert) and Alert.trigger_window_supported?(alert) do
          AlertEvaluationWorker.evaluate_batch(alert, ids, job_id)
        else
          :ok
        end

      _ ->
        :ok
    end
  end
end
