defmodule Tuist.Tests.Coverage.RunInputs do
  @moduledoc """
  What a commit's fold (`Tuist.Tests.Coverage.Commits.recompute/3`) reads of
  its runs besides their coverage, and the gate that holds the fold until
  every replica has it.

  The fold finds a run through its coverage totals, which
  `Tuist.Tests.Coverage.Workers.TotalsWorker` inserts only once every replica
  holds the run's coverage. The rest of what it reads of the run reaches
  ClickHouse on its own path and replicates on its own time: the run's
  `test_runs` row, its `test_case_runs` (by which test selection knows the
  run was processed), its `test_module_runs` (the targets it executed, which
  the reported figure's carry reads) and the `xcode_targets` its command
  event reported
  (what selective testing skipped, what came from the binary cache). The
  totals themselves can lag behind the run's row, and a fold that ran in
  between would take the run for one that measured nothing and publish only
  what it carried. A fold
  reading a replica that lacks some of them still counts the run, and what
  it derives from half the run stays: a snapshot that left out the run's
  tests while the run became a carry source is never rewritten, since a
  snapshot is identified by its runs.

  So each writer records what it inserted in a receipt
  (`Tuist.Tests.Coverage.Receipts`, PostgreSQL `coverage_receipts`) under
  the run's commit, with how many rows to find: the run's report opens its
  receipt before it publishes its coverage (`declare/3`) and adds its rows
  once written (`written/4`), and its command event, which usually lands
  after the run, records its own (`event_written/3`), under the commit once
  the fold derives anything from its targets. The commit's fold first counts
  every receipt of the commit not seen replicated yet on every replica
  (`status/2`), and waits while one is still open or a replica lacks its
  rows. An insert recorded more than ten minutes ago is
  no longer waited for, since its writer failed or a replica is stuck: the
  fold goes ahead without it, publishes the commit's figure as a lower bound
  (`run_data_unavailable`) and writes nothing derived from the run's tests,
  and the commit is folded once more ten minutes later in case it arrived.
  """
  alias Tuist.ClickHouse.Inserts
  alias Tuist.IngestRepo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Receipts
  alias Tuist.Tests.CoverageReceipt
  alias Tuist.Tests.Test

  require Logger

  @give_up_seconds 600
  @clock_margin_seconds 30
  @poll_ms 500

  @doc """
  Declares the `test_runs`, `test_module_runs` and `test_case_runs` rows a
  run's report is about to write for its shard, when the run reported coverage for a commit, so no
  fold counts the run before they are on every replica. Returns what
  `written/4` takes, nil for a run no fold waits for.
  """
  def declare(%Test{git_commit_sha: sha} = test, shard_index, coverage) do
    if not is_nil(coverage) and is_binary(sha) and sha != "" and test.submission_auth != "network_trusted" and
         test.reporting_version != 1 and Coverage.enabled_for_project?(test.project_id) do
      with %{} = receipt <- Receipts.open_report(test, shard_index, sha) do
        Receipts.attach_events(test.project_id, test.id, sha)
        receipt
      end
    end
  end

  @doc """
  Holds the commit's fold for a report accepted to be written later
  (`Tuist.Tests.Workers.IngestTestReportWorker`), whose run doesn't exist yet
  to `declare/3` its rows. Recorded under the report's id when the report
  carries coverage for a commit, and cleared with
  `report_written/3` once the job wrote the run, which declared its rows
  before. Returns the commit the fold waits under, nil when none does.
  """
  def declare_report(project_id, sha, report_id, coverage, submission_auth) do
    if not is_nil(coverage) and is_binary(sha) and sha != "" and submission_auth != "network_trusted" and
         Coverage.enabled_for_project?(project_id) do
      if Receipts.open_accepted(project_id, nil, report_id, sha), do: sha
    end
  end

  @doc "Clears what `declare_report/5` declared: there is nothing left to find under it."
  def report_written(_project_id, nil, _report_id), do: :ok

  def report_written(project_id, sha, report_id), do: Receipts.close_accepted(project_id, report_id, sha)

  @doc """
  Records that the declared rows of `table` were written: `rows` of them,
  with `inserted_at` at or after `inserted_at` (`test_runs`: that version, or
  a later shard's). The report's receipt closes once it holds `test_runs` and
  `test_case_runs`, so `test_module_runs` is recorded before the latter: the
  release before recorded no module rows, and a receipt waiting for them
  would never close.
  """
  def written(nil, _table, _inserted_at, _rows), do: :ok

  def written(receipt, table, inserted_at, rows) do
    Receipts.put(receipt, table, inserted_at, rows, closes_with: ["test_runs", "test_case_runs"])
    :ok
  end

  @doc """
  Records the command event of a run and the targets its graph stored
  (`Tuist.Xcode.create_xcode_graph/1`), when the fold of the run's commit
  derives something from them: the targets selective testing skipped or the
  binary cache provided (`hit?`, a run that skipped every target included),
  or any target of a run that reported coverage, whose test map records the
  hash each target ran under. Any other event's run has measured nothing so
  far, as one not set up to collect coverage never does, so a fold reads
  none of its targets but hits and may never run for its commit to count
  them: its receipt is recorded under the run and no commit, and joins the
  commit once a report of the run declares its rows (`declare/3`), which a
  later shard or the processing of an uploaded bundle can do after the
  event landed. Each side writes before it reads the other's rows, so
  whichever comes second finds the first.
  """
  def event_written(
        %{test_run_id: run_id, git_commit_sha: sha} = event,
        %{targets: targets, inserted_at: inserted_at},
        hit?
      )
      when is_binary(run_id) and run_id != "" and is_binary(sha) and sha != "" do
    if Coverage.enabled_for_project?(event.project_id) do
      commit = if hit?, do: sha

      Receipts.event(event, %{targets: targets, inserted_at: inserted_at}, run_id, commit)

      if is_nil(commit) and Receipts.report_opened?(event.project_id, sha, run_id),
        do: Receipts.attach_events(event.project_id, run_id, sha)
    end

    :ok
  end

  def event_written(_event, _graph, _hit?), do: :ok

  @doc """
  Whether the commit's fold can read every run input recorded for it:
  `:ready` once each is on every replica (its receipt marked replicated
  then), `:wait` while one is still being written or a replica lacks its rows, and
  `{:incomplete, missing}` once only inputs recorded too long ago to wait
  for are missing. A fold then reads part of a run, so its figure is only a
  lower bound (`Tuist.Tests.Coverage.Commits.recompute/3`'s `incomplete:`).
  A report's coverage counts as an input until its run's totals cover it
  (`coverage_reports`).
  Receipts whose inputs were all found are marked replicated either way, and missing ones are counted
  again by every later fold until they're found or pruned.
  """
  def status(project_id, sha), do: check(project_id, Receipts.pending(project_id, sha), "commit #{sha}")

  @doc """
  `status/2` for what the receipts of one test run recorded, under its
  commit or none: its report's `test_runs`, `test_module_runs` and
  `test_case_runs`, and its
  command event's `xcode_targets`, what `Tuist.Tests.RunSelections` counts.
  A run without receipts (one that stored no coverage) is `:ready`.
  """
  def run_status(project_id, test_run_id),
    do: check(project_id, Receipts.pending_for_run(project_id, test_run_id), "test run #{test_run_id}")

  defp check(project_id, pending, subject) do
    receipts = Enum.map(pending, &{&1, as_inserts(&1)})
    inserts = Enum.flat_map(receipts, &elem(&1, 1))

    # Recorded without rows: still being written. Recorded with none: nothing to find.
    {writing, recorded} = Enum.split_with(inserts, &is_nil(&1.rows))
    {empty, counted} = Enum.split_with(recorded, &(&1.rows == 0))
    {totals, stored} = Enum.split_with(counted, &(&1.table == "coverage_reports"))
    found = empty ++ totalled(project_id, totals) ++ found(project_id, subject, stored)
    missing = Enum.reject(inserts, &(&1 in found))

    receipts
    |> Enum.filter(fn {_receipt, inserts} -> Enum.all?(inserts, &(&1 in found)) end)
    |> Enum.map(&elem(&1, 0))
    |> Receipts.mark_replicated()

    cond do
      missing == [] ->
        :ready

      Enum.all?(missing, &expired?/1) ->
        for insert <- missing do
          Logger.warning(
            "Reading #{subject} of project #{project_id} as incomplete: not every replica holds " <>
              "#{insert.table} #{insert.key}" <> if(insert in writing, do: ", never written", else: "")
          )
        end

        {:incomplete, missing}

      true ->
        :wait
    end
  end

  @doc """
  When to fold the commit once more after a fold that went ahead without
  `missing` (`status/2`), in seconds: once, while they're younger than twice
  the wait, so the fold reads them if they arrived late; nil after that.
  """
  def follow_up_in(missing) do
    if Enum.all?(missing, &(age(&1) < 2 * @give_up_seconds)), do: @give_up_seconds
  end

  @doc """
  Waits up to `timeout_ms` for `status/2` to stop being `:wait`, for a fold
  that runs where it was asked for rather than in a job, and returns it.
  """
  def await(project_id, sha, timeout_ms) do
    case status(project_id, sha) do
      :wait when timeout_ms > 0 ->
        Process.sleep(@poll_ms)
        await(project_id, sha, timeout_ms - @poll_ms)

      status ->
        status
    end
  end

  @doc """
  The time to pass `declared_since?/3` for a gate about to be checked: now,
  less a margin for the clocks of the nodes that record the inputs.
  """
  def gated_at, do: DateTime.add(DateTime.utc_now(), -@clock_margin_seconds, :second)

  @doc """
  Whether a run input of the commit was recorded at or after `since` and no
  gate has seen it on every replica: a run's report declared after the gate
  was checked, which the fold may have read part of.
  """
  def declared_since?(project_id, sha, since), do: Receipts.opened_since?(project_id, sha, since)

  # The tables the gate counts, as `count_query/2` reaches them.
  @gated_tables ~w(test_runs test_module_runs test_case_runs command_events xcode_targets)

  # A receipt as the inserts the gate counts (`table`, `key`, the rows'
  # `inserted_at` as `at`, how many `rows`, and the receipt's `inserted_at`,
  # which the wait is timed from): one still being written while it is
  # open, none to find when it records none of the gated tables.
  defp as_inserts(%CoverageReceipt{} = receipt) do
    insert = %{key: receipt.key, inserted_at: receipt.inserted_at, at: receipt.inserted_at, rows: nil}
    tables = Map.take(receipt.receipts, @gated_tables)

    cond do
      is_nil(receipt.written_at) ->
        [Map.put(insert, :table, "receipt:" <> receipt.kind)]

      tables == %{} ->
        [Map.merge(insert, %{table: "receipt:" <> receipt.kind, rows: 0})]

      true ->
        totals(receipt, insert) ++
          for {table, %{"at" => at, "rows" => rows}} <- tables do
            Map.merge(insert, %{table: table, at: DateTime.from_unix!(at, :microsecond), rows: rows})
          end
    end
  end

  # The totals the report's coverage still has to be in. A report that stored
  # no file has nothing to total.
  defp totals(%{receipts: %{"coverage_run_files" => %{"at" => at} = files}}, insert) do
    if files["rows"] == 0,
      do: [],
      else: [Map.merge(insert, %{table: "coverage_reports", at: DateTime.from_unix!(at, :microsecond), rows: 1})]
  end

  defp totals(_receipt, _insert), do: []

  # The reports the ledger's totals cover: this one or a newer one of its shard.
  defp totalled(_project_id, []), do: []

  defp totalled(project_id, inserts) do
    reports = Coverage.reports(project_id, inserts |> Enum.map(&run_id(&1.key)) |> Enum.uniq())

    Enum.filter(inserts, fn %{key: key, at: at} ->
      [run_id, shard] = String.split(key, "/")
      report = Map.get(reports, run_id, %{report_shards: [], report_inserted_at: []})

      report.report_shards
      |> Enum.zip(report.report_inserted_at)
      |> Enum.any?(fn {covered, covered_at} ->
        covered == String.to_integer(shard) and DateTime.compare(covered_at, at) != :lt
      end)
    end)
  end

  defp expired?(insert), do: age(insert) > @give_up_seconds
  defp age(insert), do: DateTime.diff(DateTime.utc_now(), insert.inserted_at)

  # The inserts every replica holds the rows of.
  defp found(_project_id, _subject, []), do: []

  defp found(project_id, subject, inserts) do
    {sql, params} = count_query(project_id, inserts)
    %{rows: rows} = IngestRepo.query!(Inserts.on_every_replica(sql), params)

    by_replica =
      rows
      |> Enum.group_by(&hd/1, fn [_replica, kind, id, part, n] -> {{kind, id, part}, n} end)
      |> Enum.map(fn {_replica, counts} -> Map.new(counts) end)

    Enum.filter(inserts, fn insert ->
      found = expected(insert)
      Enum.all?(by_replica, &(Map.get(&1, found, 0) >= at_least(insert)))
    end)
  rescue
    # A replica that can't be reached can't be counted on either.
    error in [Ch.Error, DBConnection.ConnectionError, Mint.TransportError, Mint.HTTPError] ->
      Logger.warning("Counting the run inputs of #{subject} failed: #{Exception.message(error)}")
      []
  end

  # What the count query must find for the insert on each replica: its rows,
  # or, for a run's row, its version or a newer one. Every shard rewrites the
  # run's one `test_runs` row, and a merge keeps only the newest version, so
  # an earlier shard's version can be gone once a later one is stored.
  defp at_least(%{table: "test_runs"} = insert), do: micro(insert.at)
  defp at_least(%{rows: rows}), do: rows

  # Where each insert's rows are counted, as the count query groups them.
  defp expected(%{table: "test_runs", key: key}), do: {"test_runs", run_id(key), 0}

  defp expected(%{table: table, key: key}) when table in ["test_case_runs", "test_module_runs"] do
    [run_id, shard] = String.split(key, "/")
    {table, run_id, String.to_integer(shard)}
  end

  defp expected(%{table: "command_events", key: key}), do: {"command_events", key, 0}

  defp expected(%{table: "xcode_targets", key: key} = insert), do: {"xcode_targets", key, DateTime.to_unix(insert.at)}

  # One count per table, over the keys its sorting key or projection reaches:
  # a run's newest `test_runs` version by id, its test case and module runs by
  # run and shard (by distinct id, since a run's flaky flag rewrites some), a command event
  # by id, and its targets by event and the `inserted_at` they share.
  defp count_query(project_id, inserts) do
    db = Inserts.database()
    by_table = Enum.group_by(inserts, & &1.table)

    branches = [
      {"test_runs",
       fn ->
         """
         SELECT 'test_runs', toString(id), toInt64(0), toUInt64(max(toUnixTimestamp64Micro(inserted_at))) FROM #{db}.test_runs
         WHERE project_id = {project_id:Int64} AND id IN {test_runs:Array(UUID)}
           AND inserted_at >= {test_runs_since:DateTime64(6)}
         GROUP BY id
         """
       end},
      {"test_case_runs",
       fn ->
         """
         SELECT 'test_case_runs', toString(test_run_id), toInt64(ifNull(shard_index, 0)) AS shard, uniqExact(id)
         FROM #{db}.test_case_runs
         WHERE project_id = {project_id:Int64} AND test_run_id IN {test_case_runs:Array(UUID)}
           AND inserted_at >= {test_case_runs_since:DateTime64(6)}
           AND inserted_at >= arrayElement({test_case_runs_report_since:Array(DateTime64(6))},
             indexOf({test_case_runs_reports:Array(String)}, concat(toString(test_run_id), '/', toString(ifNull(shard_index, 0)))))
         GROUP BY test_run_id, shard
         """
       end},
      {"test_module_runs",
       fn ->
         """
         SELECT 'test_module_runs', toString(test_run_id), toInt64(ifNull(shard_index, 0)) AS shard, uniqExact(id)
         FROM #{db}.test_module_runs
         WHERE project_id = {project_id:Int64} AND test_run_id IN {test_module_runs:Array(UUID)}
           AND inserted_at >= {test_module_runs_since:DateTime64(6)}
           AND inserted_at >= arrayElement({test_module_runs_report_since:Array(DateTime64(6))},
             indexOf({test_module_runs_reports:Array(String)}, concat(toString(test_run_id), '/', toString(ifNull(shard_index, 0)))))
         GROUP BY test_run_id, shard
         """
       end},
      {"command_events",
       fn ->
         """
         SELECT 'command_events', toString(id), toInt64(0), count() FROM #{db}.command_events
         WHERE project_id = {project_id:Int64} AND id IN {command_events:Array(UUID)}
         GROUP BY id
         """
       end},
      {"xcode_targets",
       fn ->
         """
         SELECT 'xcode_targets', toString(command_event_id), toInt64(toUnixTimestamp(inserted_at)), count()
         FROM #{db}.xcode_targets
         WHERE inserted_at >= {xcode_targets_since:DateTime64(6)} AND inserted_at <= {xcode_targets_until:DateTime64(6)}
           AND command_event_id IN {xcode_targets:Array(UUID)}
         GROUP BY command_event_id, inserted_at
         """
       end}
    ]

    # Every replica answers this row, so one holding none of the rows is
    # still counted, as missing them.
    replica = "SELECT 'replica' AS kind, '' AS id, toInt64(0) AS part, toUInt64(0) AS n"

    sql =
      Enum.join(
        [replica | for({table, branch} <- branches, Map.has_key?(by_table, table), do: branch.())],
        "\nUNION ALL\n"
      )

    params =
      Enum.reduce(by_table, %{"project_id" => project_id}, fn {table, inserts}, params ->
        ats = Enum.map(inserts, &DateTime.to_naive(&1.at))

        Map.merge(params, %{
          table => inserts |> Enum.map(&run_id(&1.key)) |> Enum.uniq(),
          "#{table}_since" => Enum.min(ats, NaiveDateTime),
          "#{table}_until" => Enum.max(ats, NaiveDateTime)
        })
      end)

    # A shard's own report only: rows from before it was declared are an
    # earlier attempt of the shard, which a retry replaces.
    params =
      by_table
      |> Map.take(["test_case_runs", "test_module_runs"])
      |> Enum.reduce(params, fn {table, reports}, params ->
        Map.merge(params, %{
          "#{table}_reports" => Enum.map(reports, & &1.key),
          "#{table}_report_since" => Enum.map(reports, &DateTime.to_naive(&1.at))
        })
      end)

    {sql, params}
  end

  defp run_id(key), do: key |> String.split("/") |> hd()

  defp micro(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
end
