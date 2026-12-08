defmodule Tuist.TestImpactAnalysis.TestEvidence do
  @moduledoc """
  Content-addressed per-test evidence for coverage-based test selection:
  a test's evidence is found by the content of the files it executed, not
  by the commit it ran at.

  A **version** is a test's file set (the repository paths it and its
  suite's setup executed, plus the test files its suite's tests executed)
  and `state_digest`, a hash of those paths' Git blobs in path order, in a
  scope (scheme and platform). A **confirmation** is the version's result at
  one commit. Both are in ClickHouse (`test_evidence_*`).

  Written by a commit's fold (`record/2`) from each clean, instrumented run
  whose evidence is whole, selective runs included:

  - a test that passed writes its version (keeping when the scope first saw
    it, which orders a test's versions, and refreshing when it was last
    confirmed, which its retention counts from) and a `passed` confirmation
    at the run's commit;
  - a test that failed or was flaky writes a `failed` confirmation for each
    of its newest #{50} versions in the scope, whatever files the failing run
    executed: a run that stopped early or took an error path has a file set
    of its own, which no version holds, and an older version would
    otherwise still match;
  - a confirmation's status is last-writer-wins by the run's `ran_at`, so a
    failed test runs until a run passes it again;
  - each of the run's tests then keeps only its newest #{50} versions in the
    scope, the ones reads match: older ones are deleted with their
    confirmations, and file sets no kept version uses.

  Read by the decision (`verdicts/3`): a test of the baseline's runs is
  matched against its newest #{50} versions. A version matches when its
  digest over the checkout's blobs (the baseline's runs' blobs with the
  stored diff applied) equals the recorded one, so every file it executed is
  byte-identical, wherever the evidence was recorded. Its confirmations count
  when their commit's tracked files equal the baseline's, which the request's
  own tracked check already compared with the checkout. The newest such
  confirmation decides: `passed` skips the test, `failed` selects it as
  `failed_last_run`.

  A passing confirmation also holds the line sets its test and its suite's
  setup ran (`test_impact_line_sets`), which coverage carry adds for a test
  skipped on it (`Tuist.TestImpactAnalysis.Carry`).
  """
  alias Tuist.GitHistory
  alias Tuist.IngestRepo
  alias Tuist.Leases
  alias Tuist.Projects.Project
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TrackedFiles
  alias Tuist.Tests.Coverage

  require Logger

  # 50 in production; tests compile a lower cap so the prune is reachable in
  # a few runs.
  @versions_per_test Application.compile_env(:tuist, [__MODULE__, :versions_per_test], 50)
  # Each test's newest confirming commits a read returns at a time, and how
  # many distinct ones a decision checks the tracked files of: a test
  # confirmed by every run would otherwise return a row per run. A read goes
  # past refused commits at most @read_rounds times (`confirmed/4`).
  @commits_per_test 3
  @validated_commits 64
  @read_rounds 4
  @match_chunk 20_000
  @retention_days 31
  @settings [insert_quorum: "auto", insert_quorum_timeout: 10_000, select_sequential_consistency: 1, max_threads: 4]
  @write_timeout to_timeout(minute: 5)
  # Inserts of a line numbering a quorum left unconfirmed, at most.
  @quorum_attempts 3
  # Evidence rows a write reads at once. A run's writes go one part of its
  # suites at a time, so a statement's memory stays bounded however many
  # tests the run holds: its file sets grow with the part, about 155 MiB for
  # 400,000 rows. Each part costs a statement per table, so fewer, larger
  # parts write a large run faster.
  @rows_per_part Application.compile_env(:tuist, [__MODULE__, :rows_per_part], 400_000)
  # Past every suite key: the last part's end.
  @last_suite "\u{10FFFF}"

  @doc "How many versions of each test the decision matches, newest first."
  def versions_per_test, do: @versions_per_test

  @doc "The scope key of a scheme and platform, as stored in `scope`."
  def scope(scheme, platform) do
    <<key::unsigned-64, _::binary>> = :crypto.hash(:sha256, "#{scheme || ""}\u001F#{platform || ""}")
    key
  end

  @doc """
  Records the evidence of a commit's runs: maps with `test_run_id`,
  `git_commit_sha`, `scheme`, `platform`, `ran_at` and, for a dirty run,
  `checkout_key` (`Checkout.key/3`), filtered by the caller to
  instrumented, processed runs whose evidence is whole
  (`Tuist.TestImpactAnalysis.Fold`): versions are keyed by the blobs the run
  executed, its working tree's when the checkout had uncommitted changes.
  """
  def record(%Project{} = project, runs) do
    for run <- runs, do: record_run(project, run)

    :ok
  end

  defp record_run(project, run) do
    ran_at = utc(run.ran_at)
    epoch = ran_at |> DateTime.to_date() |> Date.beginning_of_week()

    params = %{
      project_id: project.id,
      run_ids: [run.test_run_id],
      run_id: run.test_run_id,
      scope: scope(run.scheme, run.platform),
      commit_sha: Map.get(run, :checkout_key) || run.git_commit_sha,
      recorded_at: DateTime.to_naive(ran_at),
      epoch: epoch,
      sets_expire_at:
        epoch |> Date.add(7 + @retention_days) |> DateTime.new!(~T[00:00:00], "Etc/UTC") |> DateTime.to_unix()
    }

    write_paths(project.id, params)

    for {low, high} <- parts(params),
        do: record_part(project.id, Map.merge(params, %{part_low: low, part_high: high}))

    prune(params)
  rescue
    error ->
      Logger.warning("Recording the test evidence of run #{run.test_run_id} failed: #{Exception.message(error)}")
      :error
  end

  # The parts of its suites the run's evidence is written in, each a range
  # of suite keys `[low, high)` holding about `@rows_per_part` evidence rows
  # (`suite_part_sql/1`). A range of the evidence's sorting key, unlike a
  # hash of it, reads only its own rows: every part would otherwise read the
  # whole run.
  defp parts(params) do
    %{rows: suites} =
      query!(
        """
        SELECT #{evidence_suite_sql()} AS suite, count() FROM coverage_files
        WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)} AND scope_kind IN ('test', 'suite')
        GROUP BY suite ORDER BY suite
        """,
        params
      )

    {bounds, _rows} =
      Enum.reduce(suites, {[], 0}, fn [suite, rows], {bounds, size} ->
        if size > 0 and size + rows > @rows_per_part, do: {[suite | bounds], rows}, else: {bounds, size + rows}
      end)

    bounds = Enum.reverse(bounds)
    Enum.zip(["" | bounds], bounds ++ [@last_suite])
  end

  # Whether the suite whose module and suite `key` joins falls in the part
  # being written. A test, its suite's setup and its suite's test files all
  # share their suite, so a test's whole file set is in one part: a test's
  # key, its suite's followed by `\x1F` and its name, sorts after its
  # suite's and before the next suite's. On the evidence, `key` is
  # `scope_id`, which its sorting key reads by range.
  defp suite_part_sql(key), do: "#{key} >= {part_low:String} AND #{key} < {part_high:String}"

  # The suite key of an evidence row, `test` (module, suite, name) or
  # `suite` (module, suite).
  defp evidence_suite_sql, do: "arrayStringConcat(arraySlice(splitByChar('\\x1F', scope_id), 1, 2), '\\x1F')"

  defp record_part(project_id, params) do
    write_lines(project_id, params)

    # A failure is written against every version the decision would match,
    # whatever files the failing run executed: one that stopped early or
    # took an error path has a file set of its own, and an older version
    # would otherwise still match and skip it. Before the versions, so it
    # only counts against versions stored before this run. A pass carries
    # the line sets its test and its suite's setup ran, which coverage carry
    # adds for a test skipped on it.
    execute!(
      """
      INSERT INTO test_evidence_confirmations
        (project_id, scope, test_case_id, fileset_id, state_digest, commit_sha, status, test_run_id, epoch,
         test_line_set, suite_line_set, recorded_at)
      WITH #{keyed_sql()},
      #{line_report_sql()},
      #{scope_sets_sql()}
      SELECT {project_id:Int64}, {scope:UInt64}, test_case_id, fileset_id, state_digest, {commit_sha:String}, 'failed',
        {run_id:UUID}, {epoch:Date}, 0, 0, {recorded_at:DateTime64(6)}
      FROM test_evidence_versions FINAL
      WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
        AND test_case_id IN (SELECT test_case_id FROM cases WHERE failed OR flaky)
      ORDER BY created_at DESC, fileset_id, state_digest
      LIMIT {versions:UInt32} BY test_case_id
      UNION ALL
      SELECT {project_id:Int64}, {scope:UInt64}, k.test_case_id, k.fileset_id, k.state_digest, {commit_sha:String},
        k.status, {run_id:UUID}, {epoch:Date}, ts.line_set, ss.line_set, {recorded_at:DateTime64(6)}
      FROM keyed AS k
      LEFT JOIN (SELECT scope_id, line_set FROM scope_sets WHERE scope_kind = 'test') AS ts
        ON ts.scope_id = concat(k.m, '\\x1F', k.s, '\\x1F', k.n)
      LEFT JOIN (SELECT scope_id, line_set FROM scope_sets WHERE scope_kind = 'suite') AS ss
        ON ss.scope_id = concat(k.m, '\\x1F', k.s)
      WHERE k.missing = 0 AND k.status = 'passed'
      """,
      Map.put(params, :versions, @versions_per_test)
    )

    # Every pass writes its version again, keeping when it was first seen,
    # so a version confirmed every day doesn't expire.
    execute!(
      """
      INSERT INTO test_evidence_versions
        (project_id, scope, test_case_id, fileset_id, state_digest, module_name, suite_name, created_at, confirmed_at)
      WITH #{keyed_sql()}
      SELECT {project_id:Int64}, {scope:UInt64}, k.test_case_id, k.fileset_id, k.state_digest, k.m, k.s,
        if(v.created_at = toDateTime64(0, 6), {recorded_at:DateTime64(6)}, least(v.created_at, {recorded_at:DateTime64(6)})),
        {recorded_at:DateTime64(6)}
      FROM keyed AS k
      LEFT JOIN (
        SELECT test_case_id, fileset_id, state_digest, min(created_at) AS created_at FROM test_evidence_versions
        WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
          AND test_case_id IN (SELECT test_case_id FROM keyed)
        GROUP BY test_case_id, fileset_id, state_digest
      ) AS v ON v.test_case_id = k.test_case_id AND v.fileset_id = k.fileset_id AND v.state_digest = k.state_digest
      WHERE k.missing = 0 AND k.status = 'passed'
      SETTINGS join_use_nulls = 0
      """,
      params
    )

    execute!(
      """
      INSERT INTO test_evidence_filesets (project_id, fileset_id, paths, test_paths, recorded_at)
      WITH #{keyed_sql()}
      SELECT {project_id:Int64}, fileset_id, any(paths), any(test_paths), {recorded_at:DateTime64(6)}
      FROM keyed WHERE missing = 0 AND status = 'passed'
      GROUP BY fileset_id
      """,
      params
    )
  end

  # Keeps only the newest versions of the run's tests in its scope, the ones
  # every read matches: an older version is deleted with its confirmations.
  # Deletes only when a test has more, so most runs issue a single read. The
  # evicted keys are read first and deleted by value: replicated tables
  # refuse a delete whose condition is a subquery, which each replica could
  # evaluate differently. File sets aren't deleted: few, shared by many tests
  # and versions, and named by the carry plans commits keep
  # (`Tuist.TestImpactAnalysis.Carry`), they expire on their time-to-live,
  # renewed by every write.
  defp prune(params) do
    %{rows: evicted} =
      IngestRepo.query!(
        """
        SELECT toString(test_case_id), fileset_id, state_digest FROM test_evidence_versions FINAL
        WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
          AND test_case_id IN (
            SELECT test_case_id FROM test_case_runs
            WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)} AND test_case_id IS NOT NULL
          )
        ORDER BY created_at DESC, fileset_id, state_digest
        LIMIT 4294967295 OFFSET {versions:UInt32} BY test_case_id
        """,
        Map.put(params, :versions, @versions_per_test),
        settings: @settings
      )

    if evicted != [] do
      {keys_sql, keys_params} =
        Storage.array_param("evicted", "Array(Tuple(UUID, UInt64, UInt64))", Enum.map(evicted, &List.to_tuple/1))

      for table <- ~w(test_evidence_confirmations test_evidence_versions) do
        execute!(
          """
          DELETE FROM #{table}
          WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
            AND (test_case_id, fileset_id, state_digest) IN #{keys_sql}
          """,
          Map.merge(params, keys_params)
        )
      end
    end
  end

  # The run's line sets, stored by content in its week (`test_impact_line_*`),
  # as `Tuist.TestImpactAnalysis.LineSets` reads them back: the paths the
  # week hasn't numbered, then the lines of the sets it doesn't hold, then the
  # sets. Path and pattern numbers are allocated one writer at a time per
  # project, so the sets written after read every pattern they name.
  defp write_paths(project_id, params) do
    numbering(project_id, params, "test_impact_line_paths", ~w(path path_id), ~w(String UInt32), line_paths_sql())
  end

  defp write_lines(project_id, params) do
    numbering(
      project_id,
      params,
      "test_impact_line_patterns",
      ~w(pattern path_id line_ranges),
      ["UInt32", "UInt32", "Array(UInt32)"],
      line_patterns_sql()
    )

    execute!(line_set_rows_sql(), params)
  end

  # Numbers the rows `select_sql` reads (`columns` of `types`, after the
  # project and epoch) and inserts them, one writer per project at a time.
  # The next writer numbers from what this one inserted, so the insert's
  # quorum is confirmed before the lock is released: an insert whose quorum
  # timed out (UNKNOWN_STATUS_OF_INSERT, 319) is on the replica that took it
  # alone, and a writer reading another replica would number its rows again.
  # It's retried as the same rows, the same block, which a replicated table
  # deduplicates while waiting for the original part's quorum. Running the
  # numbering again instead could find the rows on the replica that took
  # them, insert nothing, and release the lock with the quorum unconfirmed.
  #
  # The writers take turns through the project's lease (`Tuist.Leases`),
  # which holds no transaction or connection over the ClickHouse work and is
  # renewed while the quorum retries run. A writer waits for it as long as
  # one numbering may take, then fails, and its fold is retried.
  defp numbering(project_id, params, table, columns, types, select_sql) do
    result =
      Leases.with_lease(
        "test_impact_line_paths:#{project_id}",
        fn _holder ->
          %{rows: rows} = query!(select_sql, params, timeout: @write_timeout)

          if rows != [] do
            expires_at = DateTime.from_unix!(params.sets_expire_at)

            body =
              rows
              |> Enum.map(&([params.project_id, params.epoch | &1] ++ [expires_at]))
              |> Ch.RowBinary.encode_rows(["Int64", "Date" | types] ++ ["DateTime"])
              |> IO.iodata_to_binary()

            insert_rows!("INSERT INTO #{table} (project_id, epoch, #{Enum.join(columns, ", ")}, expires_at)", body)
          end

          :ok
        end,
        wait: (@quorum_attempts + 1) * @write_timeout
      )

    if result == :busy, do: raise("Timed out waiting for the test evidence line numbering of project #{project_id}")
    :ok
  end

  defp insert_rows!(sql, body, attempt \\ 1) do
    IngestRepo.query!("#{sql} FORMAT RowBinary", body,
      settings: @settings,
      timeout: @write_timeout,
      command: :insert,
      encode: false,
      cast_params: []
    )
  rescue
    error in Ch.Error ->
      if error.code != 319 or attempt >= @quorum_attempts, do: reraise(error, __STACKTRACE__)

      Logger.info(
        "The replicas didn't confirm a test evidence line numbering in time, inserting it again: " <>
          Exception.message(error)
      )

      insert_rows!(sql, body, attempt + 1)
  end

  defp line_paths_sql do
    """
    WITH #{line_report_sql()},
    known AS (
      SELECT path, path_id FROM test_impact_line_paths WHERE project_id = {project_id:Int64} AND epoch = {epoch:Date}
    )
    SELECT path, toUInt32((SELECT max(path_id) FROM known) + row_number() OVER (ORDER BY path))
    FROM line_report WHERE path NOT IN (SELECT path FROM known)
    """
  end

  defp line_patterns_sql do
    """
    WITH #{new_set_lines_sql()},
    fresh AS (
      SELECT DISTINCT n.path_id AS path_id, k.ranges AS ranges
      FROM line_keyed AS k
      INNER JOIN numbers AS n ON n.path = k.path
      WHERE (k.scope_kind, k.scope_id) IN (SELECT scope_kind, scope_id FROM new_sets)
        AND (n.path_id, k.ranges) NOT IN (SELECT path_id, line_ranges FROM known)
    )
    SELECT toUInt32((SELECT max(pattern) FROM known) + row_number() OVER (ORDER BY path_id, ranges)), path_id,
      CAST(ranges, 'Array(UInt32)')
    FROM fresh
    """
  end

  defp line_set_rows_sql do
    """
    INSERT INTO test_impact_line_sets (project_id, epoch, line_set, patterns, expires_at)
    WITH #{new_set_lines_sql()}
    SELECT {project_id:Int64}, {epoch:Date}, s.line_set, arraySort(groupArray(p.pattern)), {sets_expire_at:DateTime}
    FROM line_keyed AS k
    INNER JOIN new_sets AS s ON s.scope_kind = k.scope_kind AND s.scope_id = k.scope_id
    INNER JOIN numbers AS n ON n.path = k.path
    INNER JOIN known AS p ON p.path_id = n.path_id AND p.line_ranges = k.ranges
    GROUP BY s.scope_kind, s.scope_id, s.line_set
    LIMIT 1 BY line_set
    """
  end

  defp new_set_lines_sql do
    """
    #{line_report_sql()},
    #{scope_sets_sql()},
    new_sets AS (
      SELECT scope_kind, scope_id, line_set FROM scope_sets
      WHERE line_set NOT IN (
        SELECT line_set FROM test_impact_line_sets WHERE project_id = {project_id:Int64} AND epoch = {epoch:Date}
      )
    ),
    numbers AS (
      SELECT path, any(path_id) AS path_id FROM test_impact_line_paths
      WHERE project_id = {project_id:Int64} AND epoch = {epoch:Date}
      GROUP BY path
    ),
    known AS (
      SELECT pattern, path_id, line_ranges FROM test_impact_line_patterns
      WHERE project_id = {project_id:Int64} AND epoch = {epoch:Date}
    )
    """
  end

  # Every file the run's pinned reports hold, in the repository or not (a
  # submodule's): lines are carried for all of them, while file sets keep to
  # the repository's, which have blobs.
  defp line_report_sql do
    """
    line_report AS (
      SELECT DISTINCT path FROM coverage_run_files
      WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
        AND (test_run_id, shard_index, inserted_at) IN (#{Coverage.pinned_reports_sql()})
    )
    """
  end

  # `scope_sets` (`scope_kind`, `scope_id`, `line_set`): the line set each
  # test and suite setup of the run executed, identified by its files and
  # their lines as the snapshots' sets were, over `line_keyed`, its lines
  # per file as ranges.
  defp scope_sets_sql do
    """
    line_keyed AS (
      SELECT scope_kind, scope_id, path, #{ranges_sql("lines")} AS ranges FROM (
        SELECT scope_kind, scope_id, path, arraySort(line_numbers) AS lines FROM coverage_files
        WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
          AND scope_kind IN ('test', 'suite') AND #{suite_part_sql("scope_id")}
          AND path IN (SELECT path FROM line_report)
      )
    ),
    scope_sets AS (
      SELECT scope_kind, scope_id, sipHash64(arraySort(groupArray(reinterpretAsUInt128(sipHash128(path, ranges)))))
        AS line_set
      FROM line_keyed
      GROUP BY scope_kind, scope_id
    )
    """
  end

  @doc """
  SQL turning a sorted array of line numbers (`lines`, a column) into ranges
  `[first, last, first, last, …]`: a line starts one when it doesn't follow
  the previous, and ends one when the next doesn't follow it.
  """
  def ranges_sql(lines) do
    steps = "arrayMap(d -> d != 1, arrayDifference(#{lines}))"

    """
    if(empty(#{lines}), [], arrayFlatten(arrayMap((first, last) -> [first, last],
      arrayFilter((x, starts) -> starts, #{lines}, #{steps}),
      arrayFilter((x, ends) -> ends, #{lines}, arrayPushBack(arrayPopFront(#{steps}), 1)))))\
    """
  end

  # The run's repository files with their blobs, and each test with evidence
  # of its own: its status, file set and digest. A file the report holds
  # without a blob leaves the test without a version (`missing`).
  defp keyed_sql do
    """
    #{blobs_sql("report", "run_ids")},
    evidence AS (
      SELECT scope_kind, scope_id, path FROM coverage_files
      WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
        AND scope_kind IN ('test', 'suite') AND path IN (SELECT path FROM report)
        AND #{suite_part_sql("scope_id")}
    ),
    cases AS (
      SELECT assumeNotNull(test_case_id) AS test_case_id, any(module_name) AS m, any(suite_name) AS s, any(name) AS n,
        max(status = 'success') AS passed, max(status = 'failure') AS failed, max(is_flaky) AS flaky,
        max(coverage_evidence = 'own') AS own
      FROM test_case_runs
      WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)} AND test_case_id IS NOT NULL
        AND #{suite_part_sql("concat(module_name, '\\x1F', suite_name)")}
      GROUP BY test_case_id
    ),
    test_own AS (
      SELECT scope_id AS test_key, groupUniqArray(path) AS paths FROM evidence WHERE scope_kind = 'test' GROUP BY scope_id
    ),
    suite_setup AS (
      SELECT scope_id AS suite_key, groupUniqArray(path) AS paths FROM evidence WHERE scope_kind = 'suite' GROUP BY scope_id
    ),
    suite_test_files AS (
      SELECT arrayStringConcat(arraySlice(splitByChar('\\x1F', scope_id), 1, 2), '\\x1F') AS suite_key,
        groupUniqArray(path) AS paths
      FROM evidence
      WHERE scope_kind = 'test' AND path IN (SELECT path FROM report WHERE is_test)
      GROUP BY suite_key
    ),
    sets AS (
      SELECT c.test_case_id AS test_case_id, c.m AS m, c.s AS s, c.n AS n,
        multiIf(c.failed OR c.flaky, 'failed', c.passed, 'passed', 'none') AS status,
        arraySort(arrayDistinct(arrayConcat(o.paths, su.paths, tf.paths))) AS paths
      FROM cases AS c
      INNER JOIN test_own AS o ON o.test_key = concat(c.m, '\\x1F', c.s, '\\x1F', c.n)
      LEFT JOIN suite_setup AS su ON su.suite_key = concat(c.m, '\\x1F', c.s)
      LEFT JOIN suite_test_files AS tf ON tf.suite_key = concat(c.m, '\\x1F', c.s)
      -- Only tests ingestion recorded with evidence of their own: a report
      -- whose evidence insert failed can leave part of its rows behind, and
      -- a test whose files they split would be keyed by some of them.
      WHERE c.own
    ),
    report_maps AS (
      SELECT CAST((groupArray(path), groupArray(blob)), 'Map(String, String)') AS blobs,
        CAST((groupArray(path), groupArray(is_test)), 'Map(String, Bool)') AS tests
      FROM report
    ),
    keyed AS (
      SELECT test_case_id, m, s, n, status, paths, test_paths, cityHash64(paths) AS fileset_id,
        #{array_digest_sql("pairs")} AS state_digest, countEqual(blobs, '') AS missing
      FROM (
        SELECT test_case_id, m, s, n, status, paths,
          arrayMap(p -> (SELECT blobs FROM report_maps)[p], paths) AS blobs,
          arrayFilter(p -> (SELECT tests FROM report_maps)[p], paths) AS test_paths,
          arrayMap((p, b) -> cityHash64(p, b), paths, blobs) AS pairs
        FROM sets WHERE status != 'none'
      )
    )
    """
  end

  # The blob of every repository file the pinned reports of the runs in
  # `{param}` hold, as CTE `name` (`path`, `blob`, `is_test`).
  defp blobs_sql(name, param) do
    pinned = String.replace(Coverage.pinned_reports_sql(), "{run_ids:Array(UUID)}", "{#{param}:Array(UUID)}")

    """
    #{name} AS (
      SELECT f.path AS path, any(l.git_blob_id) AS blob, max(f.is_test) AS is_test
      FROM coverage_run_files AS f
      INNER JOIN (
        SELECT path, layout_id, git_blob_id FROM coverage_file_layouts
        WHERE project_id = {project_id:Int64} AND (epoch, layout_id) IN (
          SELECT epoch, layout_id FROM coverage_run_files
          WHERE project_id = {project_id:Int64} AND test_run_id IN {#{param}:Array(UUID)}
        )
      ) AS l ON l.path = f.path AND l.layout_id = f.layout_id
      WHERE f.project_id = {project_id:Int64} AND f.test_run_id IN {#{param}:Array(UUID)} AND f.in_repository
        AND (f.test_run_id, f.shard_index, f.inserted_at) IN (#{pinned})
      GROUP BY f.path
    )
    """
  end

  # The same expression on both sides: an order-independent hash of the
  # (path, blob) pairs, aggregated without sorting or holding them, since the
  # decision recomputes it for every candidate file set.
  defp digest_sql(path, blob) do
    pair = "cityHash64(#{path}, #{blob})"
    "cityHash64(groupBitXor(#{pair}), sum(#{pair}), count())"
  end

  # `digest_sql/2` over an array of the pairs' hashes, `pairs`: a write
  # digests each test's own file set, which a row per path would carry along
  # whole.
  defp array_digest_sql(pairs),
    do: "cityHash64(arrayReduce('groupBitXor', #{pairs}), arraySum(#{pairs}), toUInt64(length(#{pairs})))"

  @doc """
  Each matched test's verdict, `{:passed | :failed, run_id}`, by test case
  id: the newest confirmation of a version whose files match the checkout,
  at a commit whose tracked files are the baseline's, and the run that
  recorded it.
  """
  def verdicts(project, request, baseline) do
    # The request's own diff, never the copy it stored, which a replica
    # behind the write would read as no change at all.
    {paths_sql, paths_params} = Storage.strings_param("diff_paths", Enum.map(request.diff, & &1.path))
    {statuses_sql, statuses_params} = Storage.strings_param("diff_statuses", Enum.map(request.diff, & &1.status))
    {blobs_sql, blobs_params} = Storage.strings_param("diff_blobs", Enum.map(request.diff, &(Map.get(&1, :blob) || "")))
    diff_sql = "arrayZip(#{paths_sql}, #{statuses_sql}, #{blobs_sql})"
    diff_params = paths_params |> Map.merge(statuses_params) |> Map.merge(blobs_params)

    read = fn ids, refused ->
      {ids_sql, ids_params} = Storage.array_param("ids", "Array(UUID)", if(ids == :all, do: [], else: ids))

      Enum.map(
        Storage.query!(
          """
          WITH #{blobs_sql("base", "base_run_ids")},
          diff AS (
            SELECT tupleElement(f, 1) AS path, tupleElement(f, 2) AS status, tupleElement(f, 3) AS blob
            FROM (SELECT arrayJoin(#{diff_sql}) AS f)
          ),
          candidates AS (
            SELECT test_case_id, fileset_id, state_digest FROM test_evidence_versions FINAL
            WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64} AND module_name IN {modules:Array(String)}
              AND ({all:Bool} OR test_case_id IN (SELECT arrayJoin(#{ids_sql})))
            ORDER BY created_at DESC, fileset_id, state_digest
            LIMIT {versions:UInt32} BY test_case_id
          ),
          digests AS (
            SELECT fileset_id, #{digest_sql("p", "head")} AS digest, countIf(head = '') AS missing
            FROM (
              SELECT f.fileset_id AS fileset_id, f.p AS p,
                if(d.path != '', if(d.status = 'D', '', d.blob), b.blob) AS head
              FROM (
                SELECT fileset_id, arrayJoin(paths) AS p FROM test_evidence_filesets FINAL
                WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT fileset_id FROM candidates)
              ) AS f
              LEFT JOIN diff AS d ON d.path = f.p
              LEFT JOIN base AS b ON b.path = f.p
            )
            GROUP BY fileset_id
          ),
          matched AS (
            SELECT c.test_case_id AS test_case_id, c.fileset_id AS fileset_id, c.state_digest AS state_digest
            FROM candidates AS c
            INNER JOIN digests AS g ON g.fileset_id = c.fileset_id AND g.digest = c.state_digest
            WHERE g.missing = 0
          )
          SELECT toString(test_case_id), commit_sha, toString(last_status), at, toString(run_id) FROM (
            SELECT test_case_id, commit_sha, argMax(status, recorded_at) AS last_status, max(recorded_at) AS at,
              argMax(test_run_id, recorded_at) AS run_id
            FROM test_evidence_confirmations
            WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64} AND commit_sha NOT IN {refused:Array(String)}
              AND (test_case_id, fileset_id, state_digest) IN (SELECT test_case_id, fileset_id, state_digest FROM matched)
            GROUP BY test_case_id, commit_sha
          )
          ORDER BY splitByChar('~', commit_sha)[1] = {baseline_sha:String} DESC, at DESC
          LIMIT {commits:UInt32} BY test_case_id
          """,
          ids_params
          |> Map.merge(diff_params)
          |> Map.merge(%{
            project_id: project.id,
            scope: scope(baseline.scheme, baseline.platform),
            modules: request.requested_modules,
            versions: @versions_per_test,
            commits: @commits_per_test,
            baseline_sha: baseline.commit_sha,
            base_run_ids: baseline.test_run_ids,
            all: ids == :all,
            refused: refused
          }),
          settings: @settings
        ).rows,
        fn [id, sha, status, at, run_id] ->
          %{test_case_id: id, commit_sha: sha, status: status(status), recorded_at: at, test_run_id: run_id}
        end
      )
    end

    # A confirmation sits at a checkout key (`Checkout.key/3`): it counts
    # when its uncommitted tracked files are the baseline's and its commit's
    # tracked files are too.
    digest = Map.get(request, :baseline_tracked_digest, "")

    check = fn keys ->
      split = Map.new(keys, &{&1, Checkout.split(&1)})
      shas = for {_key, {sha, ^digest}} <- split, uniq: true, do: sha
      valid = valid_commits(project, request, baseline, shas)

      Map.new(split, fn {key, {sha, key_digest}} ->
        {key, if(key_digest == digest and MapSet.member?(valid, sha), do: :ok, else: :tracked_file_changed)}
      end)
    end

    {confirmations, _refused} = confirmed(read, check, :all, @validated_commits)

    confirmations
    |> Enum.group_by(& &1.test_case_id)
    |> Map.new(fn {id, found} ->
      newest = Enum.max_by(found, & &1.recorded_at, NaiveDateTime)
      {id, {newest.status, newest.test_run_id}}
    end)
  end

  # The confirmations `read.(ids, refused)` returns (each test's confirmations
  # at its newest #{@commits_per_test} commits outside `refused`) at commits
  # `check.(shas)` accepts (`:ok`, or the reason it refuses one), and the
  # reason each test had a confirmation refused. A test whose every returned
  # commit was refused is read again past them, so confirmations at commits
  # with other tracked files, such as other branches' dependency bumps, don't
  # take the slots of an older valid one. At most `limit` distinct commits are
  # checked, newest first, over at most #{@read_rounds} reads.
  defp confirmed(read, check, ids, limit), do: confirmed(read, check, ids, limit, %{}, [], %{}, @read_rounds)

  defp confirmed(_read, _check, [], _limit, _checked, found, refused, _rounds), do: {found, refused}
  defp confirmed(_read, _check, _ids, _limit, _checked, found, refused, 0), do: {found, refused}

  defp confirmed(read, check, ids, limit, checked, found, refused, rounds) do
    rows = read.(ids, for({sha, verdict} <- checked, verdict != :ok, do: sha))

    fresh =
      rows
      |> Enum.reject(&Map.has_key?(checked, &1.commit_sha))
      |> Enum.group_by(& &1.commit_sha, & &1.recorded_at)
      |> Enum.sort_by(fn {_sha, ats} -> Enum.max(ats, NaiveDateTime) end, {:desc, NaiveDateTime})
      |> Enum.map(&elem(&1, 0))
      |> Enum.take(if(limit == :infinity, do: length(rows), else: max(limit - map_size(checked), 0)))

    checked = if fresh == [], do: checked, else: Map.merge(checked, check.(fresh))
    # A commit past the limit is never checked, so it counts as refused.
    rows = Enum.filter(rows, &Map.has_key?(checked, &1.commit_sha))
    {ok, bad} = Enum.split_with(rows, &(checked[&1.commit_sha] == :ok))
    accepted = MapSet.new(ok, & &1.test_case_id)
    refused = Enum.reduce(bad, refused, &Map.put(&2, &1.test_case_id, checked[&1.commit_sha]))

    retry =
      for {id, count} <- Enum.frequencies_by(rows, & &1.test_case_id),
          count == @commits_per_test and not MapSet.member?(accepted, id),
          do: id

    if fresh == [] do
      {ok ++ found, refused}
    else
      confirmed(read, check, retry, limit, checked, ok ++ found, refused, rounds - 1)
    end
  end

  @doc """
  The evidence of the given tests that holds at a checkout, for coverage
  carry: the confirmations of each test's newest #{50} versions in each of
  `scopes` (`scope/2`) whose files all have the blob `blobs.(paths)` gives them there (a map from
  path to blob; a path it leaves out has none, so its versions don't match).
  Only confirmations at commits `validity.(commit_sha)` accepts (`:ok`, or
  the reason it refuses one) count; a test whose newest confirmations are all
  refused is read again past them. Returns `{versioned, confirmations,
  refused}`: the tests with any version, the accepted confirmations as
  `%{test_case_id, commit_sha, status, recorded_at, test_run_id, epoch, sets,
  fileset_id}`, `sets` holding the line sets of a pass (`{epoch, line_set}`),
  and the reason each test had a confirmation refused.

  `until:` leaves out what was recorded after it, so a commit folded again
  later carries from the evidence its runs had, not from confirmations at
  newer commits, which take the newest slots and are refused once their
  tracked files differ.
  """
  def matches(project_id, test_case_ids, blobs, scopes, validity, opts \\ [])

  def matches(_project_id, [], _blobs, _scopes, _validity, _opts), do: {MapSet.new(), [], %{}}
  def matches(_project_id, _test_case_ids, _blobs, [], _validity, _opts), do: {MapSet.new(), [], %{}}

  def matches(project_id, test_case_ids, blobs, scopes, validity, opts) do
    until = Keyword.get(opts, :until)

    check = fn shas -> Map.new(shas, &{&1, validity.(&1)}) end

    test_case_ids
    |> Enum.uniq()
    |> Enum.chunk_every(@match_chunk)
    |> Enum.reduce({MapSet.new(), [], %{}}, fn ids, {versioned, confirmations, refused} ->
      {chunk_versioned, chunk_confirmations, chunk_refused} = match_chunk(project_id, ids, blobs, scopes, check, until)

      {MapSet.union(versioned, chunk_versioned), chunk_confirmations ++ confirmations, Map.merge(refused, chunk_refused)}
    end)
  end

  defp match_chunk(project_id, ids, blobs, scopes, check, until) do
    params = %{project_id: project_id, versions: @versions_per_test, scopes: scopes}
    {params, until_filter} = if until, do: {Map.put(params, :until, until), true}, else: {params, false}
    {ids_sql, ids_params} = Storage.array_param("ids", "Array(UUID)", ids)

    {tests, paths} =
      """
      WITH #{carry_candidates_sql(ids_sql, until_filter)}
      SELECT 't', toString(test_case_id) FROM (SELECT DISTINCT test_case_id FROM candidates)
      UNION ALL
      SELECT 'p', p FROM (
        SELECT DISTINCT arrayJoin(paths) AS p FROM test_evidence_filesets FINAL
        WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT fileset_id FROM candidates)
      )
      """
      |> Storage.query!(Map.merge(params, ids_params), settings: @settings)
      |> Map.fetch!(:rows)
      |> Enum.split_with(&match?(["t", _], &1))

    versioned = MapSet.new(tests, fn [_kind, id] -> id end)
    head = paths |> Enum.map(fn [_kind, path] -> path end) |> blobs.()

    {head_sql, head_params} = Storage.array_param("head", "Array(Tuple(String, String))", Enum.to_list(head))

    read = fn ids, refused ->
      {ids_sql, ids_params} = Storage.array_param("ids", "Array(UUID)", ids)

      """
      WITH #{carry_candidates_sql(ids_sql, until_filter)},
      head AS (
        SELECT t.1 AS path, t.2 AS blob FROM (SELECT arrayJoin(#{head_sql}) AS t)
      ),
      digests AS (
        SELECT fileset_id, #{digest_sql("p", "blob")} AS digest, countIf(blob = '') AS missing
        FROM (
          SELECT f.fileset_id AS fileset_id, f.p AS p, h.blob AS blob
          FROM (
            SELECT fileset_id, arrayJoin(paths) AS p FROM test_evidence_filesets FINAL
            WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT fileset_id FROM candidates)
          ) AS f
          LEFT JOIN head AS h ON h.path = f.p
        )
        GROUP BY fileset_id
        SETTINGS join_use_nulls = 0
      ),
      matched AS (
        SELECT c.test_case_id AS test_case_id, c.scope AS scope, c.fileset_id AS fileset_id,
          c.state_digest AS state_digest
        FROM candidates AS c
        INNER JOIN digests AS g ON g.fileset_id = c.fileset_id AND g.digest = c.state_digest
        WHERE g.missing = 0
      )
      SELECT toString(test_case_id), commit_sha, toString(last_status), at, toString(run_id), last_epoch,
        last_test_set, last_suite_set, last_fileset
      FROM (
        SELECT test_case_id, commit_sha, argMax(status, recorded_at) AS last_status, max(recorded_at) AS at,
          argMax(test_run_id, recorded_at) AS run_id, argMax(epoch, recorded_at) AS last_epoch,
          argMax(test_line_set, recorded_at) AS last_test_set, argMax(suite_line_set, recorded_at) AS last_suite_set,
          argMax(fileset_id, recorded_at) AS last_fileset
        FROM test_evidence_confirmations
        WHERE project_id = {project_id:Int64} AND test_case_id IN (SELECT arrayJoin(#{ids_sql}))
          AND commit_sha NOT IN {refused:Array(String)}
          AND (test_case_id, scope, fileset_id, state_digest) IN (SELECT * FROM matched)
          #{if until_filter, do: "AND recorded_at <= {until:DateTime64(6)}", else: ""}
        GROUP BY test_case_id, commit_sha
      )
      ORDER BY at DESC
      LIMIT {commits:UInt32} BY test_case_id
      """
      |> Storage.query!(
        params
        |> Map.merge(head_params)
        |> Map.merge(ids_params)
        |> Map.merge(%{refused: refused, commits: @commits_per_test}),
        settings: @settings
      )
      |> Map.fetch!(:rows)
      |> Enum.map(fn [id, sha, status, at, run_id, epoch, test_set, suite_set, fileset_id] ->
        %{
          test_case_id: id,
          commit_sha: sha,
          status: status(status),
          recorded_at: at,
          test_run_id: run_id,
          epoch: epoch,
          sets: for(set <- [test_set, suite_set], set != 0, do: {epoch, set}),
          fileset_id: fileset_id
        }
      end)
    end

    if versioned == MapSet.new() do
      {versioned, [], %{}}
    else
      {confirmations, refused} = confirmed(read, check, ids, :infinity)
      {versioned, confirmations, refused}
    end
  end

  # With `until`, only versions confirmed by then are candidates, so newer
  # ones don't take their slots. Read off the confirmations rather than
  # `created_at`, which can be later than a version's first confirmation.
  defp carry_candidates_sql(ids_sql, until?) do
    confirmed_by =
      if until?,
        do: """
        AND (test_case_id, scope, fileset_id, state_digest) IN (
          SELECT test_case_id, scope, fileset_id, state_digest FROM test_evidence_confirmations
          WHERE project_id = {project_id:Int64} AND test_case_id IN (SELECT arrayJoin(#{ids_sql}))
            AND scope IN {scopes:Array(UInt64)} AND recorded_at <= {until:DateTime64(6)}
        )
        """,
        else: ""

    """
    candidates AS (
      SELECT test_case_id, scope, fileset_id, state_digest FROM test_evidence_versions FINAL
      WHERE project_id = {project_id:Int64} AND test_case_id IN (SELECT arrayJoin(#{ids_sql}))
        AND scope IN {scopes:Array(UInt64)}
        #{confirmed_by}
      ORDER BY created_at DESC, fileset_id, state_digest
      LIMIT {versions:UInt32} BY test_case_id, scope
    )
    """
  end

  @doc """
  The blobs of `paths` in the checkout an impact run decided (`commit_sha`,
  `baseline_sha`, `baseline_run_ids`): its baseline runs' blobs with its
  stored diff applied (`Runs.diff_sha/1`, a dirty checkout's own), as the
  decision compared them. A run that took its diff from Git file state
  (`server_diff`) stored none, so its diff is taken again
  (`Runs.server_diff/1`); when Git no longer knows either commit's files,
  nothing is returned rather than the baseline's blobs for paths the commit
  changed. A path neither holds, or one the diff deletes, is left out.
  """
  def checkout_blobs(_project_id, _run, []), do: %{}

  def checkout_blobs(project_id, %{baseline_run_ids: [_ | _], server_diff: true} = run, paths) do
    case Runs.server_diff(run) do
      %{changed_files: files} ->
        {paths_sql, paths_params} = Storage.strings_param("diff_paths", Enum.map(files, & &1.path))
        {statuses_sql, statuses_params} = Storage.strings_param("diff_statuses", Enum.map(files, & &1.status))
        {blobs_sql, blobs_params} = Storage.strings_param("diff_blobs", Enum.map(files, &(&1.blob || "")))

        diff = """
        SELECT tupleElement(f, 1) AS path, tupleElement(f, 2) AS status, tupleElement(f, 3) AS blob
        FROM (SELECT arrayJoin(arrayZip(#{paths_sql}, #{statuses_sql}, #{blobs_sql})) AS f)
        """

        params = paths_params |> Map.merge(statuses_params) |> Map.merge(blobs_params)
        checkout_blobs(project_id, run, paths, {diff, params})

      nil ->
        %{}
    end
  end

  def checkout_blobs(project_id, %{baseline_run_ids: [_ | _]} = run, paths) do
    diff = """
    SELECT tupleElement(f, 1) AS path, tupleElement(f, 2) AS status, tupleElement(f, 3) AS blob
    FROM (
      SELECT changed_files FROM test_impact_diffs
      WHERE project_id = {project_id:Int64} AND commit_sha = {commit_sha:String} AND baseline_sha = {baseline_sha:String}
      LIMIT 1
    )
    ARRAY JOIN changed_files AS f
    """

    checkout_blobs(project_id, run, paths, {diff, %{commit_sha: Runs.diff_sha(run), baseline_sha: run.baseline_sha}})
  end

  def checkout_blobs(_project_id, _run, _paths), do: %{}

  defp checkout_blobs(project_id, run, paths, {diff_sql, diff_params}) do
    {paths_sql, paths_params} = Storage.array_param("paths", "Array(String)", paths)

    """
    WITH #{blobs_sql("base", "base_run_ids")},
    diff AS (#{diff_sql})
    SELECT p, head FROM (
      SELECT x.p AS p, if(d.path != '', if(d.status = 'D', '', d.blob), b.blob) AS head
      FROM (SELECT arrayJoin(#{paths_sql}) AS p) AS x
      LEFT JOIN diff AS d ON d.path = x.p
      LEFT JOIN base AS b ON b.path = x.p
      SETTINGS join_use_nulls = 0
    )
    WHERE head != ''
    """
    |> Storage.query!(
      paths_params
      |> Map.merge(diff_params)
      |> Map.merge(%{project_id: project_id, base_run_ids: run.baseline_run_ids}),
      settings: @settings
    )
    |> Map.fetch!(:rows)
    |> Map.new(fn [path, blob] -> {path, blob} end)
  end

  # The commits whose tracked files are the baseline's. The request's own
  # check already found the checkout's tracked files equal to the baseline's.
  defp valid_commits(project, request, baseline, shas) do
    matcher = TrackedFiles.matcher(project, Map.get(request, :tracked_files, []), Map.get(request, :paths, []))

    shas
    |> Task.async_stream(
      fn sha -> {sha, valid_commit?(sha, baseline, matcher)} end,
      max_concurrency: 8,
      timeout: to_timeout(second: 30)
    )
    |> Enum.flat_map(fn {:ok, {sha, valid?}} -> if valid?, do: [sha], else: [] end)
    |> MapSet.new()
  end

  defp valid_commit?(sha, baseline, matcher) do
    cond do
      sha == baseline.commit_sha ->
        true

      is_nil(matcher.include_pattern) ->
        true

      true ->
        case GitHistory.changed_files(baseline.repository_id, sha, baseline.commit_sha, match: matcher.include_pattern) do
          files when is_list(files) -> TrackedFiles.reject_excluded(matcher, files) == []
          _unknown -> false
        end
    end
  end

  defp status("passed"), do: :passed
  defp status("failed"), do: :failed

  # Parameters go in the request body (`Storage.query!/3`): the keys a large
  # run's prune deletes outgrow the URL's limit.
  defp execute!(sql, params), do: query!(sql, params, timeout: @write_timeout)
  defp query!(sql, params, opts \\ []), do: Storage.query!(sql, params, [settings: @settings] ++ opts)

  defp utc(%DateTime{} = at), do: at
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
end
