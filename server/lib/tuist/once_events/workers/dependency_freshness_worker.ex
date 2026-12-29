defmodule Tuist.OnceEvents.Workers.DependencyFreshnessWorker do
  @moduledoc "Fills build-time release comparisons independently of advisory refreshes."
  use Oban.Worker,
    queue: :release_index,
    max_attempts: 1,
    unique: [period: :infinity, states: [:available, :executing, :scheduled]]

  import Ecto.Query

  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.Dependency
  alias Tuist.OnceEvents.DependencyFreshness
  alias Tuist.OnceEvents.DependencyScope
  alias Tuist.OnceEvents.Run
  alias Tuist.ReleaseIndex
  alias Tuist.Repo

  @batch_size 128

  @impl Oban.Worker
  def perform(_job), do: drain(8, System.monotonic_time(:second) + 45)

  defp drain(remaining, deadline) do
    now = DateTime.utc_now(:second)

    pending =
      Repo.all(
        from d in Dependency,
          join: s in DependencyScope,
          on: d.scope_record_id == s.id,
          join: r in Run,
          on: r.id == s.once_run_id,
          where: not is_nil(r.started_at) and (is_nil(d.update_kind) or d.freshness_retry_at <= ^now),
          order_by: [asc: fragment("coalesce(?, ?)", d.freshness_retry_at, r.started_at), asc: d.id],
          limit: @batch_size,
          select: {d, r.started_at, r.project_id, r.run_id}
      )

    # One lookup per package avoids contending for the same lease within a batch.
    # The history must cover the newest build, but each comparison has its own cutoff.
    groups = Enum.group_by(pending, fn {d, _, _, _} -> DependencyFreshness.package_key(d) end)

    histories = histories(groups)

    changes =
      for {key, builds} <- groups, {d, started, _, _} <- builds do
        change(d, started, key, Map.fetch!(histories, key), now)
      end

    store(changes)

    pending
    |> Enum.map(fn {_, _, project_id, run_id} -> {project_id, run_id} end)
    |> Enum.uniq()
    |> Enum.each(fn {project_id, run_id} -> OnceEvents.notify_inventory_updated(project_id, run_id) end)

    if length(pending) == @batch_size and remaining > 1 and System.monotonic_time(:second) < deadline,
      do: drain(remaining - 1, deadline),
      else: :ok
  end

  defp change(d, started, key, {status, versions}, now) do
    retry_at = retry_at(status, now)
    {version, kind} = DependencyFreshness.compare(d.version, versions, started, key && elem(key, 0))
    keep = retry_at && is_nil(version) && d.latest_version

    %{
      id: d.id,
      latest_version: if(keep, do: d.latest_version, else: version),
      update_kind: if(keep, do: d.update_kind, else: kind),
      freshness_retry_at: retry_at
    }
  end

  defp histories(groups) do
    requests =
      for {{system, name}, builds} <- groups, into: %{} do
        {{system, name}, builds |> Enum.map(&elem(&1, 1)) |> Enum.max(DateTime)}
      end

    by_system = Enum.group_by(requests, fn {{system, _}, _} -> system end, fn {{_, name}, started} -> {name, started} end)

    cached =
      for {system, packages} <- by_system,
          {name, result} <- ReleaseIndex.local(system, Map.new(packages)),
          into: %{nil => {:ok, %{}}},
          do: {{system, name}, result}

    misses = Map.drop(requests, Map.keys(cached))

    misses
    |> Task.async_stream(fn {{system, name}, started} -> ReleaseIndex.refresh_missing(system, name, started) end,
      max_concurrency: 8,
      timeout: 12_000,
      on_timeout: :kill_task
    )
    |> Stream.zip(misses)
    |> Enum.reduce(cached, fn
      {{:ok, result}, {key, _}}, acc -> Map.put(acc, key, result)
      {{:exit, _}, {key, _}}, acc -> Map.put(acc, key, {:stale, %{}})
    end)
  end

  defp store([]), do: :ok

  defp store(changes) do
    types = %{id: Ecto.UUID, latest_version: :string, update_kind: :string, freshness_retry_at: :utc_datetime}

    query =
      from d in Dependency,
        join: v in values(changes, types),
        on: d.id == v.id,
        update: [
          set: [latest_version: v.latest_version, update_kind: v.update_kind, freshness_retry_at: v.freshness_retry_at]
        ]

    Repo.update_all(query, [])
  end

  defp retry_at(:ok, _now), do: nil
  defp retry_at(:stale, now), do: DateTime.add(now, 60 + :rand.uniform(120))
  defp retry_at({:retry_at, at}, _now), do: at
end
