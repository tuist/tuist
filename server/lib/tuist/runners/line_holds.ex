defmodule Tuist.Runners.LineHolds do
  @moduledoc """
  Operator holds on runner image lines, and the rollback that places one
  (`rollback_line/5`).

  A held line runs the hold's image until an operator lifts the hold
  (`lift/3`). No release moves it meanwhile: the release workflow leaves it
  out of its announcement and rollout (it reads the
  `tuist.dev/runner-image-held-lines` annotation this module keeps on
  `tuist-upcoming-runner-images`, next to `.github/runner-image-held-lines.json`),
  `ImageReleases` drops it from a reported release, and placing the hold
  takes the line out of its platform's active rollout and ends any watch on
  it (`ImageRollouts.exclude_line/2`), so neither a promotion nor the
  watch's revert moves it.

  Rolling back is a hold on an image the line ran before, by rollout
  history, and does not run now. It goes the way a release does, so no job
  waits on a pull: the image becomes the line's upcoming image, which
  tart-kubelet stages in the background in its budget's priority order
  while the pools keep serving the current one. tart-kubelet reads it from
  the hold annotation, which no release run writes, so a run checked out
  before the hold cannot make hosts drop it; see `publish/1` for hosts that
  read only the data key. Once three quarters of
  the line's hosts hold it (`ImageStaging.holding/2`, the rule
  `revert_line` uses) the line switches: `LineImages.promote/2` records the
  image in `tuist-runner-line-images` and moves every shape's pool, and idle
  Pods still on the image it replaced stop at their next poll
  (`withdrawn_image?/1`). Sandbox warm pools stay on their image, since
  their VMs boot only the hosts' prepared templates. On 2026-12-17
  bundle-26 was put back on 0.90.0 by hand, two releases back, which no
  host still held: every new runner waited on a pull of over 100 GB and
  Zocdoc had no runner for 50 minutes.

  `now: true` switches at once, for an image worse than the wait: jobs then
  wait on the pull, so Pods on the replaced image drain at the controller's
  pace rather than at once. A Linux line always switches at once, since its
  hosts pull an image in well under a minute.

  `sync/0` advances the holds every minute (`ImageRollouts.sync/0`).
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Runners.ImageLineHold
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.ImageStaging
  alias Tuist.Runners.LineImages

  require Logger

  @stall_seconds 2 * 60 * 60

  @doc "The holds in force, by line."
  def in_force do
    ImageLineHold
    |> where([h], is_nil(h.lifted_at))
    |> order_by([h], asc: h.line)
    |> Repo.all()
  end

  @doc "Whether an operator holds `line`."
  def held?(line) when is_binary(line) do
    ImageLineHold
    |> where([h], h.line == ^line and is_nil(h.lifted_at))
    |> Repo.exists?()
  end

  @doc """
  Rolls `line` back to `image` and holds it there. `image` has to be one the
  line ran before: a rollout promoted it, or the line ran it when a release
  was reported. Holding a line on the image it runs now places the hold
  alone. Returns `{:ok, hold}`; `{:error, :invalid_line}`,
  `{:error, :unknown_line}` (no image is recorded for it),
  `{:error, :not_in_history}`, `{:error, :already_held}` (lift it first),
  or a cluster error reading the line.
  """
  def rollback_line(line, image, actor, reason, opts \\ [])
      when is_binary(line) and is_binary(image) and is_binary(actor) and is_binary(reason) do
    with true <- LineImages.line?(line) || {:error, :invalid_line},
         {:ok, current} when is_binary(current) <- LineImages.image(line),
         :ok <- ran_before(line, image, current) do
      %{
        line: line,
        image: image,
        previous_image: current,
        immediate: Keyword.get(opts, :now, false),
        reason: reason,
        held_by: actor
      }
      |> ImageLineHold.create_changeset()
      |> Repo.insert()
      |> case do
        {:ok, hold} ->
          Logger.info("[Runners.LineHolds] #{actor} holds #{line} on #{image} (was #{current}): #{reason}")
          ImageRollouts.exclude_line(line, "held by #{actor}: #{reason}")
          publish()
          {:ok, advance(hold)}

        {:error, %Ecto.Changeset{errors: errors} = changeset} ->
          if Keyword.has_key?(errors, :line), do: {:error, :already_held}, else: {:error, changeset}
      end
    else
      {:ok, nil} -> {:error, :unknown_line}
      {:error, _} = error -> error
    end
  end

  defp ran_before(_line, image, image), do: :ok

  defp ran_before(line, image, _current) do
    ran? =
      ImageRolloutLine
      |> where([l], l.line == ^line)
      |> where([l], (l.target_image == ^image and not is_nil(l.promoted_at)) or l.baseline_image == ^image)
      |> Repo.exists?()

    if ran?, do: :ok, else: {:error, :not_in_history}
  end

  @doc """
  Lifts the hold on `line`, so the next release moves it again. A rollback
  lifted before it switched stops staging its image: the line's upcoming
  image goes back to the one it runs.
  """
  def lift(line, actor, reason) when is_binary(line) and is_binary(actor) and is_binary(reason) do
    case ImageLineHold |> where([h], h.line == ^line and is_nil(h.lifted_at)) |> Repo.one() do
      nil ->
        {:error, :not_held}

      hold ->
        hold =
          hold
          |> ImageLineHold.update_changeset(%{lifted_at: now(), lifted_by: actor, lift_reason: reason})
          |> Repo.update!()

        Logger.info("[Runners.LineHolds] #{actor} lifted the hold on #{line}: #{reason}")
        publish(restore(hold))
        {:ok, hold}
    end
  end

  defp restore(%ImageLineHold{switched_at: nil, line: "linux." <> _}), do: %{}

  defp restore(%ImageLineHold{switched_at: nil, line: line, image: image}) do
    case LineImages.image(line) do
      {:ok, current} when is_binary(current) -> %{line => {image, current}}
      _ -> %{}
    end
  end

  defp restore(_hold), do: %{}

  @doc "Stages each rollback's image and switches the lines whose hosts hold it."
  def sync do
    publish()
    for %ImageLineHold{switched_at: nil} = hold <- in_force(), do: advance(hold)
    :ok
  end

  # Publishes every held line and its image in the upcoming ConfigMap's
  # `tuist.dev/runner-image-held-lines` annotation, which tart-kubelet
  # stages from over the data key and no release run writes. For hosts
  # still on a tart-kubelet that reads only data keys, a staging rollback's
  # image is also written as its data key, but only once: a release run
  # checked out before the holds existed rewrites the key on every pass
  # (0.91.4's did at 16:27 UTC on 2026-12-17), and writing it back each
  # minute would make hosts drop and pull the image over and over. The hold
  # records the loss instead (`upcoming_lost_at`), and the attention alert
  # asks an operator to stop that run. A failed write is retried next tick.
  defp publish(restore \\ %{}) do
    case write_upcoming(restore) do
      :ok -> :ok
      {:error, reason} -> Logger.warning("[Runners.LineHolds] could not publish the held lines: #{inspect(reason)}")
    end
  end

  defp write_upcoming(restore) do
    with {:ok, config_map} <- LineImages.upcoming() do
      data = (config_map || %{})["data"] || %{}
      holds = Enum.map(in_force(), &notice_lost(&1, data))
      staged = for hold <- holds, writes_upcoming?(hold, data), into: %{}, do: {hold.line, hold.image}
      restored = for {line, {from, to}} <- restore, data[line] == from, into: %{}, do: {line, to}
      held = Map.new(holds, &{&1.line, %{"image" => &1.image, "reason" => &1.reason}})

      with :ok <- LineImages.sync_upcoming(config_map, Map.merge(restored, staged), held) do
        for hold <- holds,
            is_nil(hold.upcoming_written_at),
            Map.has_key?(staged, hold.line) or data[hold.line] == hold.image do
          hold |> ImageLineHold.update_changeset(%{upcoming_written_at: now()}) |> Repo.update!()
        end

        :ok
      end
    end
  end

  defp notice_lost(%ImageLineHold{upcoming_written_at: %DateTime{}, upcoming_lost_at: nil, switched_at: nil} = hold, data) do
    if stages?(hold) and data[hold.line] != hold.image do
      Logger.warning(
        "[Runners.LineHolds] a release wrote #{inspect(data[hold.line])} over #{hold.line}'s staged #{hold.image}; not writing it back"
      )

      hold |> ImageLineHold.update_changeset(%{upcoming_lost_at: now()}) |> Repo.update!()
    else
      hold
    end
  end

  defp notice_lost(hold, _data), do: hold

  defp writes_upcoming?(hold, data) do
    stages?(hold) and is_nil(hold.switched_at) and is_nil(hold.upcoming_written_at) and data[hold.line] != hold.image
  end

  defp stages?(%ImageLineHold{immediate: true}), do: false
  defp stages?(%ImageLineHold{line: "linux." <> _}), do: false
  defp stages?(%ImageLineHold{}), do: true

  defp advance(%ImageLineHold{switched_at: nil} = hold) do
    if stages?(hold), do: advance_staged(hold), else: switch(hold)
  end

  defp advance(hold), do: hold

  defp advance_staged(hold) do
    case LineImages.image(hold.line) do
      {:ok, image} when image == hold.image or is_nil(image) ->
        switch(hold)

      {:ok, current} ->
        advance_staged(hold, current)

      {:error, reason} ->
        Logger.warning("[Runners.LineHolds] could not read #{hold.line}'s image: #{inspect(reason)}")
        hold
    end
  end

  defp advance_staged(hold, current) do
    case ImageStaging.holding(hold.image, current) do
      {:ok, {holding, serving}} ->
        hold =
          hold
          |> ImageLineHold.update_changeset(%{hosts_holding: holding, hosts_serving: serving})
          |> Repo.update!()

        if serving == 0 or (holding > 0 and holding * 4 >= serving * 3), do: switch(hold), else: hold

      {:error, reason} ->
        Logger.warning("[Runners.LineHolds] could not read #{hold.line}'s hosts: #{inspect(reason)}")
        hold
    end
  end

  defp switch(hold) do
    case LineImages.promote(hold.line, hold.image) do
      :ok ->
        Logger.info("[Runners.LineHolds] switched #{hold.line} to #{hold.image}")
        hold |> ImageLineHold.update_changeset(%{switched_at: now()}) |> Repo.update!()

      {:error, reason} ->
        Logger.warning("[Runners.LineHolds] could not switch #{hold.line}: #{inspect(reason)}")
        hold
    end
  end

  @doc """
  Whether a rollback replaced `image` on its line once the hosts had staged
  the image it went back to, so idle Pods still on it can stop at once.
  """
  def withdrawn_image?(image) when is_binary(image) do
    ImageLineHold
    |> where([h], h.previous_image == ^image and h.image != ^image)
    |> where([h], not h.immediate and not is_nil(h.switched_at))
    |> Repo.exists?()
  end

  @doc """
  Rollbacks of the platform's lines whose hosts have not staged their image
  within two hours, or whose upcoming image a release run overwrote.
  """
  def stalled(platform) when platform in [:macos, :linux] do
    since = DateTime.add(now(), -@stall_seconds, :second)

    ImageLineHold
    |> where([h], is_nil(h.lifted_at) and is_nil(h.switched_at))
    |> where([h], h.inserted_at < ^since or not is_nil(h.upcoming_lost_at))
    |> Repo.all()
    |> Enum.count(&(String.starts_with?(&1.line, "linux.") == (platform == :linux)))
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
