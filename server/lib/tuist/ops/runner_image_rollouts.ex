defmodule Tuist.Ops.RunnerImageRollouts do
  @moduledoc """
  Read-only view of a runner image rollout (`Tuist.Runners.ImageRollouts`)
  for Atlas: its state and pause reason, each line's probe, candidate pool
  and promotion with the gate's verdict, how many accounts each wave holds,
  and its newest audit events. It reads only the database, so it outlives
  the server logs of the replicas that ran the rollout.
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.ImageRolloutWaveAssignment

  @event_limit 50

  @doc """
  Reads the rollout with `id`, or without one the platform's active (running
  or paused) rollout, falling back to its latest.
  """
  def get(id, platform \\ :macos) do
    case fetch(id, platform) do
      %ImageRollout{} = rollout -> {:ok, snapshot(rollout)}
      nil -> {:error, :resource_not_found}
    end
  end

  defp fetch(nil, platform), do: ImageRollouts.active_rollout(platform) || latest(platform)
  defp fetch(id, _platform), do: ImageRollouts.get_rollout(id)

  defp latest(platform) do
    ImageRollout
    |> where([r], r.platform == ^platform)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
  end

  defp snapshot(rollout) do
    promotions = promotions(rollout)

    %{
      rollout:
        Map.take(rollout, [
          :id,
          :release,
          :platform,
          :status,
          :mode,
          :current_wave,
          :wave_started_at,
          :wave_healthy_since,
          :paused_at,
          :pause_reason,
          :completed_at,
          :inserted_at
        ]),
      lines:
        rollout
        |> ImageRollouts.lines()
        |> Enum.map(fn line ->
          line
          |> Map.take([
            :line,
            :candidate_pool,
            :baseline_image,
            :target_image,
            :staged_at,
            :probe_status,
            :probe_url,
            :probed_at,
            :skipped_reason,
            :candidate_opened_at,
            :candidate_closed_at,
            :promoted_at,
            :watch_status,
            :watch_checked_at,
            :watch_ended_at
          ])
          |> Map.put(:promotion, Map.get(promotions, line.line))
        end),
      waves: waves(rollout),
      events:
        ImageRolloutEvent
        |> where([e], e.runner_image_rollout_id == ^rollout.id)
        |> order_by([e], desc: e.inserted_at, desc: e.id)
        |> limit(@event_limit)
        |> Repo.all()
        |> Enum.map(&Map.take(&1, [:inserted_at, :action, :actor, :reason, :metadata]))
    }
  end

  # Each line's `line_promoted` evidence: the gate (`judged` or `soak_only`)
  # and the candidate and control outcomes it saw.
  defp promotions(rollout) do
    ImageRolloutEvent
    |> where([e], e.runner_image_rollout_id == ^rollout.id and e.action == "line_promoted")
    |> order_by([e], asc: e.inserted_at, asc: e.id)
    |> Repo.all()
    |> Map.new(fn event -> {event.metadata["line"], Map.put(event.metadata, "promoted_at", event.inserted_at)} end)
  end

  defp waves(rollout) do
    ImageRolloutWaveAssignment
    |> where([a], a.runner_image_rollout_id == ^rollout.id)
    |> group_by([a], a.wave)
    |> order_by([a], asc: a.wave)
    |> select([a], %{wave: a.wave, accounts: count()})
    |> Repo.all()
  end
end
