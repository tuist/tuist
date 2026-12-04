defmodule Tuist.IngestRepo.Migrations.FinishTestEvidenceSwitch do
  @moduledoc """
  The second half of the switch from test maps to content-addressed
  evidence. The previous release created the evidence tables, filled them
  from the live test maps
  (`20261130130000_backfill_test_evidence_from_snapshots`) and switched the
  code, but its old pods kept folding while it rolled out, writing
  checkpoints, overlays and decisions the backfill had already passed.

  This migration writes what they left, then drops the maps:

  - the live checkpoints missing from `test_impact_baselines` become
    baselines, under the checkpoint's id;
  - each live snapshot missing from `test_evidence_backfills` writes its
    evidence, as the backfill did;
  - each impact run whose decision is only in `test_impact_run_decisions`
    gets it copied into `test_impact_run_selected`;
  - `test_impact_snapshot_tests`, `test_impact_snapshot_files`,
    `test_impact_snapshot_lines`, `test_impact_run_decisions` and
    `test_evidence_backfills` (with the backfill's scratch table) are dropped here, and PostgreSQL's
    `test_impact_snapshots` with them, since the catch-up reads it and
    PostgreSQL migrations run before ClickHouse's.

  No pod of the previous release reads or writes any of them, so dropping
  them while it serves is safe. The SQL is the backfill's, pinned to the
  tables as they are now, since a migration that already ran isn't loaded.
  """
  use Ecto.Migration

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.IngestRepo.Migration
  alias Tuist.Repo

  require Logger

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The checkpoint's id stays the baseline's, as in
  # `20261130110000_create_test_impact_baselines`.
  @catch_up_baselines_sql """
  INSERT INTO test_impact_baselines
    (id, project_id, repository_id, commit_sha, scheme, platform, git_branch, test_run_ids, ran_at, expires_at,
     inserted_at)
  SELECT id, project_id, repository_id, commit_sha, scheme, platform, git_branch, test_run_ids, ran_at, expires_at,
    inserted_at
  FROM test_impact_snapshots
  WHERE kind = 'checkpoint' AND expires_at > now()
  ON CONFLICT (id) DO NOTHING
  """

  @zero_uuid "00000000-0000-0000-0000-000000000000"
  @settings [
    insert_quorum: "auto",
    insert_quorum_timeout: 10_000,
    select_sequential_consistency: 1,
    max_threads: 4
  ]
  @timeout to_timeout(minute: 10)
  # Evicted versions per delete, bounding its parameter.
  @evicted_chunk 1_000
  # Impact runs per decision copy: a run selects at most a few thousand tests.
  @decision_runs_chunk 50

  def up do
    if table_exists?("test_impact_snapshot_tests") do
      # Each snapshot's keyed tests, computed once and read by its three
      # inserts; dropped at the end.
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      IngestRepo.query!(
        """
        CREATE TABLE IF NOT EXISTS test_evidence_backfill_keyed
        (
          `snapshot_id` UUID,
          `test_case_id` UUID,
          `m` String,
          `s` String,
          `status` String,
          `run_id` UUID,
          `paths` Array(String),
          `test_paths` Array(String),
          `fileset_id` UInt64,
          `state_digest` UInt64,
          `missing` UInt64,
          `test_line_set` UInt64,
          `suite_line_set` UInt64,
          `epoch` Date
        )
        ENGINE = #{Migration.engine("MergeTree")}
        ORDER BY (snapshot_id, test_case_id)
        """,
        []
      )

      # The PostgreSQL repo isn't started during ClickHouse migrations.
      {:ok, _, _} =
        Ecto.Migrator.with_repo(Repo, fn _repo ->
          catch_up_baselines()
          backfill()
        end)

      prune()

      copy_decisions()
    end

    # `SYNC` because on a `Replicated` database a plain DROP is queued.
    for table <-
          ~w(test_impact_snapshot_tests test_impact_snapshot_files test_impact_snapshot_lines test_impact_run_decisions
             test_evidence_backfills test_evidence_backfill_keyed) do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      # excellent_migrations:safety-assured-for-next-line table_dropped
      IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC", [], timeout: :infinity)
    end

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Repo, fn _repo ->
        # excellent_migrations:safety-assured-for-next-line raw_sql_executed
        # excellent_migrations:safety-assured-for-next-line table_dropped
        # excellent_migrations:safety-assured-for-next-line operation_query
        Repo.query!("DROP TABLE IF EXISTS test_impact_snapshots")
      end)
  end

  def down, do: :ok

  defp table_exists?(table) do
    "EXISTS TABLE #{table}"
    |> IngestRepo.query!([])
    |> Map.fetch!(:rows)
    |> Kernel.==([[1]])
  end

  defp catch_up_baselines do
    # excellent_migrations:safety-assured-for-next-line operation_query
    %{num_rows: count} = Repo.query!(@catch_up_baselines_sql)
    Logger.info("Caught up #{count} baselines from checkpoints")
  end

  defp backfill do
    done =
      "SELECT toString(snapshot_id) FROM test_evidence_backfills"
      |> IngestRepo.query!([], settings: [select_sequential_consistency: 1])
      |> Map.fetch!(:rows)
      |> MapSet.new(&hd/1)

    snapshots =
      from(s in "test_impact_snapshots",
        where: s.expires_at > ^DateTime.utc_now(),
        order_by: [asc: s.ran_at, asc: s.inserted_at],
        select: %{
          id: type(s.id, Ecto.UUID),
          project_id: s.project_id,
          kind: s.kind,
          checkpoint_id: type(s.checkpoint_id, Ecto.UUID),
          commit_sha: s.commit_sha,
          scheme: s.scheme,
          platform: s.platform,
          test_run_ids: type(s.test_run_ids, {:array, Ecto.UUID}),
          ran_at: s.ran_at
        }
      )
      # excellent_migrations:safety-assured-for-next-line operation_all
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(done, &1.id))

    # A snapshot whose tests have no evidence writes nothing.
    with_evidence =
      """
      SELECT DISTINCT toString(snapshot_id) FROM test_impact_snapshot_tests
      WHERE status IN ('passed', 'failed', 'flaky')
      """
      |> query!(%{})
      |> Map.fetch!(:rows)
      |> MapSet.new(&hd/1)

    {snapshots, empty} = Enum.split_with(snapshots, &MapSet.member?(with_evidence, &1.id))
    empty |> Enum.chunk_every(1_000) |> Enum.each(&mark_done/1)

    Logger.info(
      "Backfilling test evidence from #{length(snapshots)} snapshots (#{length(empty)} without evidence)"
    )

    # Oldest first: a version keeps the creation time of the oldest snapshot
    # that recorded it. One at a time, since a migration's pool is small.
    started = System.monotonic_time(:millisecond)

    snapshots
    |> Enum.with_index(1)
    |> Enum.each(fn {snapshot, i} ->
      write(snapshot)

      if rem(i, 100) == 0 or i == length(snapshots) do
        ms = System.monotonic_time(:millisecond) - started
        Logger.info("Test evidence of #{i}/#{length(snapshots)} snapshots written in #{ms} ms")
      end
    end)
  end

  defp mark_done(snapshots) do
    query!(
      """
      INSERT INTO test_evidence_backfills (project_id, snapshot_id, inserted_at)
      SELECT t.1, toUUID(t.2), now64(6) FROM (SELECT arrayJoin({done:Array(Tuple(Int64, String))}) AS t)
      """,
      %{done: Enum.map(snapshots, &{&1.project_id, &1.id})}
    )
  end

  defp write(snapshot) do
    ran_at = snapshot.ran_at

    params = %{
      project_id: snapshot.project_id,
      snapshot_id: snapshot.id,
      checkpoint_id:
        if(snapshot.kind == "overlay", do: snapshot.checkpoint_id || @zero_uuid, else: @zero_uuid),
      run_ids: snapshot.test_run_ids,
      scope: scope(snapshot.scheme, snapshot.platform),
      commit_sha: snapshot.commit_sha,
      recorded_at: DateTime.to_naive(ran_at),
      week: ran_at |> DateTime.to_date() |> Date.beginning_of_week()
    }

    if snapshot.test_run_ids != [] do
      query!(
        """
        INSERT INTO test_evidence_backfill_keyed
          (snapshot_id, test_case_id, m, s, status, run_id, paths, test_paths, fileset_id, state_digest, missing,
           test_line_set, suite_line_set, epoch)
        WITH #{keyed_sql()}
        SELECT {snapshot_id:UUID}, test_case_id, m, s, status, run_id, paths, test_paths, fileset_id, state_digest,
          missing, test_line_set, suite_line_set, epoch
        FROM keyed
        """,
        params
      )

      query!(
        """
        INSERT INTO test_evidence_confirmations
          (project_id, scope, test_case_id, fileset_id, state_digest, commit_sha, status, test_run_id, epoch,
           test_line_set, suite_line_set, recorded_at)
        WITH #{stored_keyed_sql()}
        SELECT {project_id:Int64}, {scope:UInt64}, test_case_id, fileset_id, state_digest, {commit_sha:String}, status,
          run_id, epoch, if(status = 'passed', test_line_set, 0), if(status = 'passed', suite_line_set, 0),
          {recorded_at:DateTime64(6)}
        FROM keyed
        WHERE missing = 0 AND status = 'passed'
        """,
        params
      )

      # A failure stands against the test's newest 50 versions, whatever
      # files the failing run executed, as `TestEvidence.record/2` writes it.
      query!(
        """
        INSERT INTO test_evidence_confirmations
          (project_id, scope, test_case_id, fileset_id, state_digest, commit_sha, status, test_run_id, epoch,
           test_line_set, suite_line_set, recorded_at)
        WITH #{stored_keyed_sql()}
        SELECT {project_id:Int64}, {scope:UInt64}, v.test_case_id, v.fileset_id, v.state_digest, {commit_sha:String},
          'failed', f.run_id, f.epoch, 0, 0, {recorded_at:DateTime64(6)}
        FROM (
          SELECT test_case_id, fileset_id, state_digest FROM test_evidence_versions FINAL
          WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
            AND test_case_id IN (SELECT test_case_id FROM keyed WHERE status = 'failed')
          ORDER BY created_at DESC, fileset_id, state_digest
          LIMIT 50 BY test_case_id
        ) AS v
        INNER JOIN (SELECT test_case_id, run_id, epoch FROM keyed WHERE status = 'failed') AS f
          ON f.test_case_id = v.test_case_id
        """,
        params
      )

      query!(
        """
        INSERT INTO test_evidence_versions
          (project_id, scope, test_case_id, fileset_id, state_digest, module_name, suite_name, created_at, confirmed_at)
        WITH #{stored_keyed_sql()}
        SELECT {project_id:Int64}, {scope:UInt64}, k.test_case_id, k.fileset_id, k.state_digest, k.m, k.s,
          if(v.created_at = toDateTime64(0, 6), {recorded_at:DateTime64(6)}, least(v.created_at, {recorded_at:DateTime64(6)})),
          greatest(v.confirmed_at, {recorded_at:DateTime64(6)})
        FROM keyed AS k
        LEFT JOIN (
          SELECT test_case_id, fileset_id, state_digest, min(created_at) AS created_at, max(confirmed_at) AS confirmed_at
          FROM test_evidence_versions
          WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64}
            AND test_case_id IN (SELECT test_case_id FROM keyed)
          GROUP BY test_case_id, fileset_id, state_digest
        ) AS v ON v.test_case_id = k.test_case_id AND v.fileset_id = k.fileset_id AND v.state_digest = k.state_digest
        WHERE k.missing = 0 AND k.status = 'passed'
        SETTINGS join_use_nulls = 0
        """,
        params
      )

      query!(
        """
        INSERT INTO test_evidence_filesets (project_id, fileset_id, paths, test_paths, recorded_at)
        WITH #{stored_keyed_sql()}
        SELECT {project_id:Int64}, fileset_id, any(paths), any(test_paths), {recorded_at:DateTime64(6)}
        FROM keyed WHERE missing = 0 AND status = 'passed'
        GROUP BY fileset_id
        """,
        params
      )
    end

    mark_done([snapshot])
  end

  defp copy_decisions do
    runs =
      """
      SELECT DISTINCT toString(test_impact_run_id) FROM test_impact_run_decisions
      WHERE test_impact_run_id NOT IN (SELECT DISTINCT test_impact_run_id FROM test_impact_run_selected)
      """
      |> query!(%{})
      |> Map.fetch!(:rows)
      |> Enum.map(&hd/1)

    Logger.info("Copying the stored decisions of #{length(runs)} impact runs")

    runs
    |> Enum.chunk_every(@decision_runs_chunk)
    |> Enum.each(fn run_ids ->
      query!(
        """
        INSERT INTO test_impact_run_selected
          (project_id, test_impact_run_id, test_case_id, module_name, suite_name, reason, matched_path, inserted_at)
        SELECT d.project_id, d.test_impact_run_id, t.test_case_id, t.module_name, t.suite_name,
          if(d.decision = 'selected', d.reason, 'unaffected'), d.matched_path, d.inserted_at
        FROM (
          SELECT project_id, test_impact_run_id, snapshot_id, decision, reason, matched_path, inserted_at,
            arrayJoin(bitmapToArray(tests)) AS idx
          FROM test_impact_run_decisions FINAL
          WHERE test_impact_run_id IN {run_ids:Array(UUID)} AND (decision = 'selected' OR matched_path != '')
        ) AS d
        INNER JOIN (
          SELECT project_id, snapshot_id, test_idx, any(test_case_id) AS test_case_id, any(module_name) AS module_name,
            any(suite_name) AS suite_name
          FROM test_impact_snapshot_tests
          WHERE (project_id, snapshot_id) IN (
            SELECT project_id, snapshot_id FROM test_impact_run_decisions WHERE test_impact_run_id IN {run_ids:Array(UUID)}
          )
          GROUP BY project_id, snapshot_id, test_idx
        ) AS t ON t.project_id = d.project_id AND t.snapshot_id = d.snapshot_id AND t.test_idx = d.idx
        """,
        %{run_ids: run_ids}
      )
    end)
  end

  # The snapshot's keyed tests as stored once (a retried insert repeats them).
  defp stored_keyed_sql do
    """
    keyed AS (
      SELECT * FROM test_evidence_backfill_keyed WHERE snapshot_id = {snapshot_id:UUID} LIMIT 1 BY test_case_id
    )
    """
  end

  # Each test the snapshot holds a result for that its runs executed, with
  # its file set, digest and line sets, as a fold keys it.
  defp keyed_sql do
    """
    pinned AS (
      SELECT test_run_id, tupleElement(pin, 1) AS shard_index, tupleElement(pin, 2) AS report_inserted_at
      FROM (
        SELECT test_run_id, arrayJoin(arrayZip(argMax(report_shards, version), argMax(report_inserted_at, version))) AS pin
        FROM coverage_runs
        WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
        GROUP BY test_run_id
      )
    ),
    report AS (
      SELECT f.path AS path, any(l.git_blob_id) AS blob, max(f.is_test) AS is_test
      FROM coverage_run_files AS f
      INNER JOIN (
        SELECT path, layout_id, git_blob_id FROM coverage_file_layouts
        WHERE project_id = {project_id:Int64} AND (epoch, layout_id) IN (
          SELECT epoch, layout_id FROM coverage_run_files
          WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
        )
      ) AS l ON l.path = f.path AND l.layout_id = f.layout_id
      WHERE f.project_id = {project_id:Int64} AND f.test_run_id IN {run_ids:Array(UUID)} AND f.in_repository
        AND (f.test_run_id, f.shard_index, f.inserted_at) IN (SELECT * FROM pinned)
      GROUP BY f.path
    ),
    executed AS (
      SELECT assumeNotNull(test_case_id) AS test_case_id, argMax(test_run_id, ran_at) AS run_id
      FROM test_case_runs
      WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)} AND test_case_id IS NOT NULL
      GROUP BY test_case_id
    ),
    tests AS (
      SELECT test_idx, any(test_case_id) AS test_case_id, any(module_name) AS m, any(suite_name) AS s,
        if(any(status) = 'passed', 'passed', 'failed') AS result
      FROM test_impact_snapshot_tests FINAL
      WHERE project_id = {project_id:Int64} AND snapshot_id = {snapshot_id:UUID}
        AND status IN ('passed', 'failed', 'flaky')
      GROUP BY test_idx
    ),
    pairs AS (
      SELECT path, arrayJoin(bitmapToArray(bitmapOr(tests, suite_tests))) AS idx
      FROM test_impact_snapshot_files FINAL
      WHERE project_id = {project_id:Int64} AND snapshot_id = {snapshot_id:UUID}
        AND path IN (SELECT path FROM report)
    ),
    numbering AS (
      SELECT test_idx, any(module_name) AS module_name, any(suite_name) AS suite_name FROM test_impact_snapshot_tests
      WHERE project_id = {project_id:Int64} AND snapshot_id IN ({snapshot_id:UUID}, {checkpoint_id:UUID})
      GROUP BY test_idx
    ),
    suite_keys AS (
      SELECT module_name, suite_name, min(test_idx) AS test_idx FROM numbering WHERE suite_name != ''
      GROUP BY module_name, suite_name
    ),
    line_rows AS (
      SELECT toString(scope) AS scope_kind, test_idx, any(epoch) AS set_epoch, any(line_set) AS set_id
      FROM test_impact_snapshot_lines
      WHERE project_id = {project_id:Int64} AND snapshot_id = {snapshot_id:UUID} AND scope IN ('test', 'suite')
      GROUP BY scope_kind, test_idx
    ),
    week AS (SELECT if(count() = 0, {week:Date}, any(set_epoch)) AS epoch FROM line_rows),
    sets AS (
      SELECT t.test_case_id AS test_case_id, any(t.m) AS m, any(t.s) AS s, any(t.result) AS status,
        any(e.run_id) AS run_id, any(t.test_idx) AS test_idx, arraySort(groupUniqArray(p.path)) AS paths
      FROM tests AS t
      INNER JOIN executed AS e ON e.test_case_id = t.test_case_id
      INNER JOIN pairs AS p ON p.idx = t.test_idx
      GROUP BY t.test_case_id
    ),
    keyed AS (
      SELECT k.*, ifNull(tl.line_set, 0) AS test_line_set, ifNull(sl.line_set, 0) AS suite_line_set,
        (SELECT epoch FROM week) AS epoch
      FROM (
        SELECT x.test_case_id AS test_case_id, any(x.m) AS m, any(x.s) AS s, any(x.status) AS status,
          any(x.run_id) AS run_id, any(x.test_idx) AS test_idx, any(x.paths) AS paths,
          arraySort(groupArrayIf(x.p, r.is_test)) AS test_paths, cityHash64(any(x.paths)) AS fileset_id,
          cityHash64(groupBitXor(cityHash64(x.p, r.blob)), sum(cityHash64(x.p, r.blob)), count()) AS state_digest,
          countIf(r.blob = '') AS missing
        FROM (SELECT test_case_id, m, s, status, run_id, test_idx, paths, arrayJoin(paths) AS p FROM sets) AS x
        LEFT JOIN report AS r ON r.path = x.p
        GROUP BY x.test_case_id
      ) AS k
      LEFT JOIN (SELECT test_idx, set_id AS line_set FROM line_rows WHERE scope_kind = 'test') AS tl ON tl.test_idx = k.test_idx
      LEFT JOIN suite_keys AS sk ON sk.module_name = k.m AND sk.suite_name = k.s
      LEFT JOIN (SELECT test_idx, set_id AS line_set FROM line_rows WHERE scope_kind = 'suite') AS sl ON sl.test_idx = sk.test_idx
      SETTINGS join_use_nulls = 1
    )
    """
  end

  # As `Tuist.TestImpactAnalysis.TestEvidence.scope/2` keys a scheme and platform.
  defp scope(scheme, platform) do
    <<key::unsigned-64, _::binary>> =
      :crypto.hash(:sha256, "#{scheme || ""}\u001F#{platform || ""}")

    key
  end

  # Keeps each test's newest 50 versions per scope, the ones every read
  # matches, as a fold does after each run: older ones are deleted with
  # their confirmations. File sets stay until they expire. One project at a
  # time, to bound each statement's sets.
  defp prune do
    projects =
      "SELECT DISTINCT project_id FROM test_evidence_versions"
      |> query!(%{})
      |> Map.fetch!(:rows)
      |> Enum.map(&hd/1)

    # The evicted keys are read first and deleted by value: replicated
    # tables refuse a delete whose condition is a subquery.
    for project_id <- projects do
      """
      SELECT scope, toString(test_case_id), fileset_id, state_digest FROM test_evidence_versions FINAL
      WHERE project_id = {project_id:Int64}
      ORDER BY created_at DESC, fileset_id, state_digest
      LIMIT 4294967295 OFFSET 50 BY scope, test_case_id
      """
      |> query!(%{project_id: project_id})
      |> Map.fetch!(:rows)
      |> Enum.map(&List.to_tuple/1)
      |> Enum.chunk_every(@evicted_chunk)
      |> Enum.each(fn keys ->
        for table <- ~w(test_evidence_confirmations test_evidence_versions) do
          # excellent_migrations:safety-assured-for-next-line raw_sql_executed
          query!(
            """
            DELETE FROM #{table} WHERE project_id = {project_id:Int64}
              AND (scope, test_case_id, fileset_id, state_digest) IN {keys:Array(Tuple(UInt64, UUID, UInt64, UInt64))}
            """,
            %{project_id: project_id, keys: keys}
          )
        end
      end)
    end
  end

  defp query!(sql, params),
    do: IngestRepo.query!(sql, params, settings: @settings, timeout: @timeout)
end
