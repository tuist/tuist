defmodule Tuist.RolloutState do
  @moduledoc "Wave transitions shared by Kura deployments and runner image releases."
  import Ecto.Changeset

  def update_changeset(rollout, attrs) do
    rollout
    |> cast(attrs, [:status, :mode, :current_wave, :wave_started_at, :wave_healthy_since, :pause_reason, :completed_at])
    |> validate_required([:status, :mode, :current_wave])
    |> validate_number(:current_wave, greater_than_or_equal_to: 0)
    |> transition(rollout.status)
  end

  # The timestamp identifies the pause a resume was authorized for.
  defp transition(%{changes: %{status: :paused}} = changeset, :running),
    do: put_change(changeset, :paused_at, DateTime.utc_now(:microsecond))

  defp transition(%{changes: %{status: :running}} = changeset, :paused),
    do: change(changeset, paused_at: nil, pause_reason: nil)

  defp transition(%{changes: %{status: :completed}} = changeset, :running), do: changeset

  defp transition(%{changes: %{status: to}} = changeset, from)
       when from in [:running, :paused] and to in [:aborted, :superseded], do: changeset

  defp transition(%{changes: %{status: to}} = changeset, from),
    do: add_error(changeset, :status, "cannot transition from #{from} to #{to}")

  # Ecto omits unchanged fields, including a repeated status.
  defp transition(changeset, _from), do: changeset
end
