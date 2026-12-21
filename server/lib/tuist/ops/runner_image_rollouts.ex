defmodule Tuist.Ops.RunnerImageRollouts do
  @moduledoc """
  A runner image rollout (`Tuist.Runners.ImageRollouts`) for Atlas: its
  state and pause reason, each line's probe, candidate pool and promotion
  with the gate's verdict, how many accounts each wave holds, its newest
  audit events and the line holds in force. It reads only the database, so
  it outlives the server logs of the replicas that ran the rollout. Its
  writes are a line's rollback and lifting a hold (`LineHolds`).
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.ImageRolloutWaveAssignment
  alias Tuist.Runners.LineHolds

  @event_limit 50
  @rollback_fields ~w(image now reason actor interface)
  @lift_fields ~w(reason actor interface)

  @doc """
  Reads the rollout with `id`, or without one the platform's active (running
  or paused) rollout, falling back to its latest, with the platform's line
  holds in force (`LineHolds`).
  """
  def get(id, platform \\ :macos) do
    case fetch(id, platform) do
      %ImageRollout{} = rollout -> {:ok, rollout |> snapshot() |> Map.put(:holds, holds(platform))}
      nil -> {:error, :resource_not_found}
    end
  end

  @doc """
  Rolls `line` back to `image` and holds it there (`LineHolds.rollback_line/5`)
  with the Atlas caller's email as actor. `now: true` switches without
  waiting for the hosts to stage the image. Returns the line's hold.
  """
  def rollback(line, params) do
    with {:ok, actor, reason} <- validate(params, @rollback_fields),
         image when is_binary(image) <- params["image"] || {:error, :invalid_request},
         now when is_boolean(now) <- Map.get(params, "now", false) || false,
         {:ok, hold} <- LineHolds.rollback_line(line, image, actor, reason, now: now) do
      {:ok, hold_view(hold)}
    else
      {:error, %Ecto.Changeset{}} -> {:error, :invalid_request}
      {:error, _reason} = error -> error
      _ -> {:error, :invalid_request}
    end
  end

  @doc "Lifts the hold on `line` (`LineHolds.lift/3`), so the next release moves it again."
  def lift(line, params) do
    with {:ok, actor, reason} <- validate(params, @lift_fields),
         {:ok, hold} <- LineHolds.lift(line, actor, reason) do
      {:ok, hold_view(hold)}
    end
  end

  defp validate(params, fields) when is_map(params) do
    with true <- Enum.all?(Map.keys(params), &(&1 in fields)),
         true <- params["interface"] in ~w(mcp worker api),
         reason when is_binary(reason) and byte_size(reason) in 1..1000 <- params["reason"],
         true <- String.trim(reason) != "",
         %{"id" => id, "email" => email} = actor when map_size(actor) == 2 <- params["actor"],
         {:ok, _} <- Ecto.UUID.cast(id),
         true <- is_binary(email) and byte_size(email) in 1..320 do
      {:ok, email, reason}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp validate(_params, _fields), do: {:error, :invalid_request}

  defp holds(platform) do
    for hold <- LineHolds.in_force(), String.starts_with?(hold.line, "linux.") == (platform == :linux) do
      hold_view(hold)
    end
  end

  # `status`: `staging` while the hosts pull a rollback's image
  # (`hosts_holding` of `hosts_serving`), `blocked` once a release run wrote
  # another image over the line's upcoming key (stop that run), `held` once
  # the line runs it, and `lifted` once an operator let releases move it
  # again.
  defp hold_view(hold) do
    status =
      cond do
        hold.lifted_at -> "lifted"
        hold.switched_at -> "held"
        hold.upcoming_lost_at -> "blocked"
        true -> "staging"
      end

    hold
    |> Map.take([
      :line,
      :image,
      :previous_image,
      :immediate,
      :reason,
      :held_by,
      :hosts_holding,
      :hosts_serving,
      :upcoming_lost_at,
      :switched_at,
      :lifted_at,
      :lifted_by,
      :inserted_at
    ])
    |> Map.put(:status, status)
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
