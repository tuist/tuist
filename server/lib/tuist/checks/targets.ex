defmodule Tuist.Checks.Targets do
  @moduledoc """
  The graph of targets each check job runs, from the events Struo streams to
  `Tuist.OnceEvents.RunEventService` while it runs.

  A job's runner gets an account token minted for that job alone
  (`Tuist.Checks.put_acquisition/2`), so the credential of a stream says which
  job it reports for, and a client can't claim another. A job whose repository
  has no connected Tuist project gets no token and reports no targets.
  """

  import Ecto.Query

  alias Once.Events.V1.ActionAttemptStarted
  alias Once.Events.V1.GraphPlanned
  alias Once.Events.V1.RunEvent
  alias Once.Events.V1.TargetCompleted
  alias Once.Events.V1.TargetQueued
  alias Once.Events.V1.TargetResult
  alias Once.Events.V1.TargetStarted
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Checks.Target
  alias Tuist.Repo

  # Struo sends the targets nearest the requested ones first, so these are the
  # ones worth keeping of a larger graph.
  @max_targets 2_000
  @max_id_bytes 512
  @insert_batch 500

  def max_targets, do: @max_targets

  @doc """
  The check job a stream's credential was minted for, or nil, also once the
  account lost access to checks.
  """
  def reporter(%AuthenticatedAccount{token_id: token_id, account: account}) when is_binary(token_id) do
    reporter =
      Repo.one(
        from(j in Job,
          join: r in Run,
          on: r.id == j.run_id,
          where: j.token_id == ^token_id,
          select: %{job_id: j.id, run_id: r.id, account_id: r.account_id, token_id: j.token_id}
        )
      )

    if reporter && Checks.available?(account), do: reporter
  end

  def reporter(_subject), do: nil

  @doc "Records what a batch of events says about the job's targets and tells open pages."
  def ingest(nil, _events), do: :ok

  def ingest(%{job_id: job_id} = reporter, events) do
    changes = events |> Enum.flat_map(&changes/1) |> Enum.reduce(%{}, &merge/2) |> within_limit(job_id)

    if changes != %{} do
      # Sorted, so streams of one job lock shared rows in the same order.
      changes
      |> Enum.sort()
      |> Enum.map(fn {id, change} -> Map.merge(change, %{job_id: job_id, target_id: id}) end)
      |> Enum.chunk_every(@insert_batch)
      |> Enum.each(&upsert/1)

      Checks.broadcast_targets(reporter)
    end

    :ok
  end

  @doc "Which of the jobs have reported targets."
  def reported(job_ids) do
    from(j in Job,
      as: :job,
      where: j.id in ^job_ids and exists(from(t in Target, where: t.job_id == parent_as(:job).id)),
      select: j.id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "A job's targets, by ID."
  def list(job_id), do: Repo.all(from(t in Target, where: t.job_id == ^job_id, order_by: t.target_id))

  @doc "Forgets a job's targets, for a runner that starts it again."
  def delete(job_id), do: Repo.delete_all(from(t in Target, where: t.job_id == ^job_id))

  defp changes(%RunEvent{payload: {:graph_planned, %GraphPlanned{targets: targets}}}) do
    for target <- targets, id?(target.target_execution_id) do
      deps = target.dep_target_executions |> Enum.filter(&id?/1) |> Enum.uniq()
      owner = target.generated_by
      generated_by = if is_binary(owner) and id?(owner), do: owner
      {target.target_execution_id, %{status: :queued, kind: text(target.kind), deps: deps, generated_by: generated_by}}
    end
  end

  defp changes(%RunEvent{payload: {:target_queued, %TargetQueued{target_execution_id: id}}}),
    do: change(id, %{status: :queued})

  # It has what it depends on, and can still wait for a free CPU.
  defp changes(%RunEvent{payload: {:target_started, %TargetStarted{target_execution_id: id}}}),
    do: change(id, %{status: :queued})

  defp changes(%RunEvent{
         payload: {:action_attempt_started, %ActionAttemptStarted{target_execution_id: id}},
         epoch_ms: at
       }), do: change(id, %{status: :running, started_at: datetime(at)})

  defp changes(%RunEvent{payload: {:target_completed, %TargetCompleted{} = completed}, epoch_ms: at}),
    do: change(completed.target_execution_id, %{status: status(completed), finished_at: datetime(at)})

  defp changes(_event), do: []

  defp change(id, change), do: if(id?(id), do: [{id, change}], else: [])

  defp status(%{result: result, was_cached: cached}) do
    case if(is_integer(result), do: TargetResult.key(result), else: result) do
      :TARGET_RESULT_SUCCEEDED -> if cached, do: :cached, else: :passed
      # It started, and no result says it did what it should.
      result when result in [:TARGET_RESULT_SKIPPED, :TARGET_RESULT_CANCELLED] -> :running
      _ -> :failed
    end
  end

  defp merge({id, change}, changes), do: Map.update(changes, id, change, &merge_target(&1, change))

  # The same rules as the upsert's.
  defp merge_target(old, new) do
    highest = Enum.max_by([old, new], &rank(&1.status))
    merged = old |> Map.merge(new) |> Map.merge(Map.take(highest, [:status, :finished_at]))

    case for(%{started_at: %DateTime{} = at} <- [old, new], do: at) do
      [] -> merged
      started -> Map.put(merged, :started_at, Enum.min(started, DateTime))
    end
  end

  defp rank(status), do: Enum.find_index(Target.statuses(), &(&1 == status))

  defp within_limit(changes, _job_id) when changes == %{}, do: changes

  defp within_limit(changes, job_id) do
    count = Repo.aggregate(from(t in Target, where: t.job_id == ^job_id), :count)

    if count + map_size(changes) <= @max_targets do
      changes
    else
      known = MapSet.new(Repo.all(from(t in Target, where: t.job_id == ^job_id, select: t.target_id)))
      {updates, additions} = Enum.split_with(changes, fn {id, _change} -> id in known end)
      Map.new(updates ++ Enum.take(additions, max(@max_targets - count, 0)))
    end
  end

  defp upsert(rows) do
    defaults = %{kind: nil, deps: [], generated_by: nil, started_at: nil, finished_at: nil}

    Repo.insert_all(Target, Enum.map(rows, &Map.merge(defaults, &1)),
      conflict_target: [:job_id, :target_id],
      on_conflict:
        from(t in Target,
          update: [
            set: [
              # Only a plan has a kind, and only a plan knows the rest of these.
              kind: fragment("COALESCE(EXCLUDED.kind, ?)", t.kind),
              deps: fragment("CASE WHEN EXCLUDED.kind IS NULL THEN ? ELSE EXCLUDED.deps END", t.deps),
              generated_by:
                fragment("CASE WHEN EXCLUDED.kind IS NULL THEN ? ELSE EXCLUDED.generated_by END", t.generated_by),
              status: fragment("GREATEST(EXCLUDED.status, ?)", t.status),
              started_at: fragment("LEAST(EXCLUDED.started_at, ?)", t.started_at),
              finished_at:
                fragment(
                  "CASE WHEN EXCLUDED.status > ? THEN EXCLUDED.finished_at ELSE ? END",
                  t.status,
                  t.finished_at
                )
            ]
          ]
        )
    )
  end

  # Clients choose the IDs, so only what the column's index can hold counts.
  defp id?(id), do: id != "" and byte_size(id) <= @max_id_bytes and storable?(id)
  defp text(value), do: if(storable?(value), do: String.slice(value, 0, 255), else: "")
  defp storable?(value), do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp datetime(ms) when is_integer(ms) and ms > 0 do
    case DateTime.from_unix(ms * 1_000, :microsecond) do
      {:ok, at} -> at
      _ -> nil
    end
  end

  defp datetime(_ms), do: nil
end
