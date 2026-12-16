defmodule Tuist.Tests.Coverage.Workers.TotalsWorker do
  @moduledoc """
  Records a shard report's totals in the PostgreSQL ledger,
  `coverage_reports` (`Tuist.Tests.Coverage.record_reports/1`), once every
  ClickHouse replica holds the rows they cover: the `coverage_run_files` of every shard report
  the row pins (`report_shards`, `report_inserted_at`: this report and the
  other shards' it merged) and, when it stored any, this report's evidence in
  `coverage_files`, recorded in the report's receipt
  (`Tuist.Tests.Coverage.Receipts.put_report/6`). Readers take each shard's
  rows at the pinned `inserted_at`.

  Shards reporting at the same time can each miss the other's run files when
  they read them back (`Tuist.Tests.Coverage.publish/4`), as can a shard
  reading a replica that lacks them, and totals covering one shard would
  then rank as high as totals covering the other. Every shard records its
  run files in its receipt (PostgreSQL) before its totals are checked, so the
  check of the later one finds the earlier one's there: when the run's
  receipts name a shard report the row doesn't pin (`Receipts.run_reports/2`),
  the job waits for that report on every replica too and recomputes the
  totals over every shard (`Tuist.Tests.Coverage.retotal/6`) before it
  records them.

  Every reader finds a run's coverage through the ledger, so a run shows up
  there only with all of its rows on every replica, whichever one a reader
  hits. The totals are not written to ClickHouse: its `coverage_runs` held a
  copy until this release (`Workers.ReportsBackfillWorker` copies what it
  still gets into the ledger; a later release drops it), and a
  server of the release before it, running beside this one during a rollout,
  still inserts there.

  `publish/4` checks at once, which on a single server always succeeds, and
  otherwise leaves the check to this job, which snoozes until the replicas
  caught up. Past ten minutes it records the totals in the ledger anyway,
  and logs that a replica lagged. A report replaced by a newer
  report of the same shard publishes nothing: the newer one's totals rank
  above it.
  """
  # Its own queue: servers still on the release before it don't run the
  # queue, so they never claim a job they have no worker for.
  use Oban.Worker, queue: :coverage_totals, max_attempts: 5

  alias Tuist.ClickHouse.Inserts
  alias Tuist.IngestRepo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Receipts
  alias Tuist.Tests.CoverageReport

  require Logger

  @snooze_seconds 5
  @give_up_seconds 600
  @fields CoverageReport.__schema__(:fields)

  @doc """
  Records `run`, a ledger row, once every replica holds the report's rows: now when they already do, otherwise from a job. `reported_at` is the
  `inserted_at` of the report's `coverage_run_files` rows, and `files` how
  many it wrote. `expected_shards:` and `partial:` are how many shards the
  run's plan has and whether the report itself was partial, for totals that
  have to be recomputed over more shards. The caller schedules the commit's
  fold as before; a job that records later schedules another.
  """
  def publish(run, shard_index, reported_at, files, opts \\ []) do
    args = %{
      run:
        run
        |> Map.take(@fields)
        |> Map.update!(:report_inserted_at, &Enum.map(&1, fn at -> NaiveDateTime.to_iso8601(at) end)),
      shard_index: shard_index,
      reported_at: NaiveDateTime.to_iso8601(reported_at),
      files: files,
      expected_shards: Keyword.get(opts, :expected_shards),
      partial: Keyword.get(opts, :partial, false)
    }

    published =
      try do
        (args |> JSON.encode!() |> JSON.decode!() |> sync(nil)) in [:published, :ok]
      rescue
        error ->
          Logger.warning("Deferring the coverage totals of test run #{run.test_run_id}: #{Exception.message(error)}")
          false
      end

    if not published, do: args |> new(schedule_in: @snooze_seconds) |> Oban.insert!()
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: args, inserted_at: enqueued_at}) do
    case sync(args, enqueued_at) do
      :published ->
        run = run(args)
        Commits.enqueue_recompute(run.project_id, run.git_commit_sha)
        :ok

      other ->
        other
    end
  end

  defp sync(%{"shard_index" => shard_index} = args, enqueued_at) do
    run = run(args)
    reported_at = NaiveDateTime.from_iso8601!(args["reported_at"])
    {stored, legacy} = stored(run, shard_index)
    files = Map.get(stored, "coverage_run_files")
    evidence = Map.get(stored, "coverage_files")
    pinned = Enum.zip(run.report_shards, run.report_inserted_at)
    pins = repin(pinned, shard_index, Receipts.run_reports(run.project_id, run.test_run_id))

    # The rows to find on every replica: each report the totals cover and
    # the evidence the shard's request stored.
    awaited =
      Enum.map(pins, fn {shard, at} -> {"files", shard, micro(at)} end) ++
        if(evidence, do: [{"evidence", shard_index, micro(evidence)}], else: [])

    cond do
      files && micro(files) != micro(reported_at) ->
        :ok

      synced?(run, shard_index, awaited) ->
        run |> covering(pinned, pins, args) |> publish_synced(legacy)

      enqueued_at && DateTime.diff(DateTime.utc_now(), enqueued_at) > @give_up_seconds ->
        Logger.warning(
          "Publishing the coverage totals of test run #{run.test_run_id} (shard #{shard_index}) " <>
            "before every replica holds its rows"
        )

        Coverage.record_reports([run])
        :published

      true ->
        {:snooze, @snooze_seconds}
    end
  end

  defp publish_synced(run, legacy) do
    Coverage.record_reports([run])
    Inserts.mark_synced(legacy)
    :published
  end

  # The totals over `pins`: recomputed when they cover more than `pinned`.
  defp covering(run, pinned, pins, args) do
    if keys(pins) == keys(pinned) do
      run
    else
      reported_at = NaiveDateTime.from_iso8601!(args["reported_at"])
      Coverage.retotal(run, pins, args["shard_index"], reported_at, args["expected_shards"], args["partial"] || false)
    end
  end

  # The reports the totals cover: those they pin, and the newer report of
  # another shard the run's receipts name, which the totals left out.
  defp repin(pinned, shard_index, reported) do
    reported
    |> Enum.reject(fn {shard, _at} -> shard == shard_index end)
    |> Enum.reduce(Map.new(pinned), fn {shard, at}, pins ->
      Map.update(pins, shard, at, &Enum.max([&1, at], NaiveDateTime))
    end)
    |> Enum.sort()
  end

  defp keys(pins), do: pins |> Enum.map(fn {shard, at} -> {shard, micro(at)} end) |> Enum.sort()

  # When the report stored its run files and evidence, from its receipt. A
  # server of the release before receipts took them over recorded them in
  # `clickhouse_inserts` instead, and while both releases run, one report's
  # request and job can land on either, so a table the receipt lacks is looked
  # up there (the second element: what to mark synced), until a later release
  # drops it.
  defp stored(run, shard_index) do
    stored = Receipts.report_tables(run.project_id, run.test_run_id, shard_index)

    case ["coverage_files", "coverage_run_files"] -- Map.keys(stored) do
      [] ->
        {stored, []}

      missing ->
        legacy = Inserts.by_table(Coverage.report_key(run.test_run_id, shard_index), missing)

        {Map.merge(stored, Map.new(legacy, fn {table, insert} -> {table, insert.rows_inserted_at} end)),
         Map.values(legacy)}
    end
  end

  # Every replica holds each awaited insert's rows (a shard's rows at one
  # `inserted_at`), and as many of them as the others: an insert is
  # acknowledged once the replica that took it has all of it, so replicas
  # that agree all have it, even when a large insert landed as several parts.
  defp synced?(_run, _shard_index, []), do: true

  defp synced?(run, shard_index, awaited) do
    replicas_hold?(run, shard_index, awaited)
  rescue
    # A replica that can't be reached can't be counted on either.
    error in [Ch.Error, DBConnection.ConnectionError, Mint.TransportError, Mint.HTTPError] ->
      Logger.warning("Counting the coverage rows of test run #{run.test_run_id} failed: #{Exception.message(error)}")
      false
  end

  defp replicas_hold?(run, shard_index, awaited) do
    db = Inserts.database()

    sql = """
    SELECT 'replica' AS kind, toUInt32(0) AS shard, toInt64(0) AS at, toUInt64(0) AS n
    UNION ALL
    SELECT 'files', shard_index, toUnixTimestamp64Micro(inserted_at), count() FROM #{db}.coverage_run_files
    WHERE project_id = {project_id:Int64} AND test_run_id = {test_run_id:UUID}
    GROUP BY shard_index, inserted_at
    UNION ALL
    SELECT 'evidence', shard_index, toUnixTimestamp64Micro(inserted_at), count() FROM #{db}.coverage_files
    WHERE project_id = {project_id:Int64} AND test_run_id = {test_run_id:UUID}
      AND shard_index = {shard_index:UInt32} AND scope_kind != 'run'
    GROUP BY shard_index, inserted_at
    """

    %{rows: rows} =
      IngestRepo.query!(
        Inserts.on_every_replica(sql),
        %{project_id: run.project_id, test_run_id: run.test_run_id, shard_index: shard_index}
      )

    by_replica =
      rows
      |> Enum.group_by(&hd/1, fn [_, kind, shard, at, n] -> {{kind, shard, at}, n} end)
      |> Enum.map(fn {_replica, counts} -> Map.new(counts) end)

    Enum.all?(awaited, fn insert ->
      counts = Enum.map(by_replica, &Map.get(&1, insert, 0))
      Enum.all?(counts, &(&1 > 0)) and length(Enum.uniq(counts)) == 1
    end)
  end

  defp run(%{"run" => run}) do
    run = Map.new(@fields, &{&1, Map.get(run, Atom.to_string(&1))})

    %{
      run
      | inserted_at: NaiveDateTime.from_iso8601!(run.inserted_at),
        paths: run.paths || [],
        report_shards: run.report_shards || [],
        report_inserted_at: Enum.map(run.report_inserted_at || [], &NaiveDateTime.from_iso8601!/1),
        ran_at: run.ran_at && NaiveDateTime.from_iso8601!(run.ran_at)
    }
  end

  defp micro(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> micro()
  defp micro(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
end
