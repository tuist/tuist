defmodule Tuist.Ops.KuraRollouts do
  @moduledoc """
  View of a Kura fleet rollout for Atlas, the counterpart of the
  `/ops/kura/rollouts/:id` page: the rollout's state and pause reason, its
  per-wave progress, the servers still holding a wave open, and its
  recent audit trail. The only write is resuming a paused rollout.
  """

  alias Tuist.Kura.Rollout
  alias Tuist.Kura.Rollouts

  @server_limit 50
  @event_limit 20

  @doc """
  Reads the rollout with `id`, or without one the active (running or
  paused) rollout, falling back to the latest.
  """
  def get(id) do
    case fetch(id) do
      %Rollout{} = rollout -> {:ok, snapshot(rollout)}
      nil -> {:error, :resource_not_found}
    end
  end

  @resume_fields ~w(expected_paused_at reason actor interface)

  @doc """
  Resumes the paused rollout `id` for Atlas, exactly as the ops page's
  resume does, provided it is still the pause the caller read
  (`expected_paused_at`). Returns the rollout as `get/1` shows it.
  """
  def resume(id, params) do
    with {:ok, expected_paused_at, actor, reason} <- validate_resume(params),
         %Rollout{} = rollout <- Rollouts.get_rollout(id) || {:error, :resource_not_found},
         {:ok, _rollout} <- Rollouts.resume(rollout, actor, reason, expected_paused_at: expected_paused_at) do
      get(id)
    else
      {:error, {:not_resumable, _status}} -> {:error, :not_resumable}
      {:error, _reason} = error -> error
    end
  end

  defp validate_resume(params) when is_map(params) do
    with true <- Enum.all?(Map.keys(params), &(&1 in @resume_fields)),
         true <- params["interface"] in ~w(mcp worker api),
         reason when is_binary(reason) and byte_size(reason) in 1..1000 <- params["reason"],
         true <- String.trim(reason) != "",
         %{"id" => id, "email" => email} = actor when map_size(actor) == 2 <- params["actor"],
         {:ok, _} <- Ecto.UUID.cast(id),
         true <- is_binary(email) and byte_size(email) in 1..320,
         paused_at when is_binary(paused_at) <- params["expected_paused_at"],
         {:ok, paused_at, _offset} <- DateTime.from_iso8601(paused_at) do
      {:ok, Ecto.Type.cast!(:utc_datetime_usec, paused_at), email, reason}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp validate_resume(_params), do: {:error, :invalid_request}

  defp fetch(nil), do: Rollouts.active_rollout() || Rollouts.latest_rollout()
  defp fetch(id), do: Rollouts.get_rollout(id)

  defp snapshot(rollout) do
    {servers, total} = Rollouts.unconverged_servers(rollout, @server_limit)

    %{
      rollout:
        Map.take(rollout, [
          :id,
          :image_tag,
          :baseline_image_tag,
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
      waves: Rollouts.wave_summary(rollout),
      unconverged_servers: servers,
      unconverged_server_count: total,
      events:
        rollout
        |> Rollouts.list_events(@event_limit)
        |> Enum.map(&Map.take(&1, [:inserted_at, :action, :actor, :reason, :metadata]))
    }
  end
end
