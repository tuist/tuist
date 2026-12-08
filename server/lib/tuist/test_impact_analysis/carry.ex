defmodule Tuist.TestImpactAnalysis.Carry do
  @moduledoc """
  Coverage carry from content-addressed evidence
  (`Tuist.TestImpactAnalysis.TestEvidence`): where each test a commit's runs
  skipped carries its coverage from, and the lines it carries.
  `Tuist.Tests.Coverage.Reported` decides which tests were skipped and
  applies the result; this module is where the evidence comes from, and
  says which tests an impact run skipped (`skipped_tests/2`). Lines come from
  the line sets a passing confirmation holds (`test_impact_line_*`), never
  from the runs' `test` and `suite` evidence in `coverage_files`, which
  expires long before confirmations do.

  A skipped test, whether coverage-based test selection, selective testing
  or a filter skipped it, carries from the newest confirmation of one of its newest
  #{50} versions whose files all have the same blob at the commit, at a
  commit whose tracked files are the commit's (`context.validity`): the same
  match selection makes. A failed one makes the test a gap.

  All keep `Reported`'s guard that the evidence holds lines for every file
  that counts.
  """
  alias Tuist.IngestRepo
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.Tests.Coverage.ExcludedPaths

  @settings [select_sequential_consistency: 1]
  # Line sets per query branch, so a large carry stays within a request's size.
  @sets_chunk 5_000
  # Line sets per branch of the lines read, each sent as one string.
  @lines_chunk 50_000

  @doc """
  The carried units of the skipped tests, as `Reported` uses them (`kind`,
  `key`, `module`, `tests`, `run_id`, `source`, and the `sets` and
  `filesets` their lines are read from), and why each of the others isn't
  carried, by test case id. A test without any evidence
  gets no reason, so `Reported` explains it by what its ancestors collected.

  `context` holds `project`, `repository_id`, `sha`, `baseline` (the baseline's runs, with `git_commit_sha`, `ran_at` and
  `depth`), `excluded` (a compiled `Tuist.Tests.Coverage.ExcludedPaths`
  pattern), `blobs` (the blob of every file the commit's runs reported),
  `blobs_now`, a function from paths to their blobs at the commit,
  `impact_runs` (the commit's impact runs, whose decided checkout is the
  commit's tree), `scopes` (the evidence scopes, `TestEvidence.scope/2`, of
  the commit's runs and its baseline's, whose versions count),
  `validity`, a function from a commit to `:ok` or why its evidence doesn't
  hold here, and `evidence_until`, when the commit's newest run ran: only
  evidence recorded by then counts, so a later fold carries from what the
  first one had.
  """
  def units(%{repository_id: repository_id}, _skipped) when repository_id in [nil, 0], do: {[], %{}}

  def units(context, skipped), do: test_units(skipped, context)

  @doc """
  The tests the impact run `run_id`'s stored decision skipped
  (`Tuist.TestImpactAnalysis.Decision.stored/2`), with `test_case_id`,
  `module_name`, `suite_name` and `name`; nil when the run has no complete
  stored decision.
  """
  def skipped_tests(project_id, run_id) do
    case Decision.stored(project_id, run_id) do
      %{tests: tests} ->
        for %{decision: :skipped} = test <- tests, do: Map.take(test, [:test_case_id, :module_name, :suite_name, :name])

      nil ->
        nil
    end
  end

  @doc """
  Where the units' lines are read from: one group per source run, nearest
  first, with the line sets of its units (`{epoch, line_set}`) and the file
  sets whose test code is left out. It names sets, not tests, so a commit's
  reported coverage keeps it and reads one file's carried lines from it later
  (`lines_sql/3`).
  """
  def plan(units) do
    units
    |> Enum.group_by(&{&1.source.sha, &1.source.run_id})
    |> Enum.sort_by(fn {_source, [unit | _]} -> source_rank(unit.source) end)
    |> Enum.map(fn {_source, [unit | _] = group} ->
      %{
        sets: group |> Enum.flat_map(& &1.sets) |> Enum.uniq() |> Enum.sort(),
        filesets: group |> Enum.flat_map(& &1.filesets) |> Enum.uniq() |> Enum.sort(),
        source: unit.source
      }
    end)
  end

  @doc """
  SQL selecting the lines a plan (`plan/1`) carries, and its parameters: a
  row per file and group, `path`, `lines` (sorted), `rank` (the group's
  position in the plan, nearest first) and `source_run` (the run the
  group's lines come from), for the files that count: not test code in the
  group's file sets, and not matching `excluded:` (a
  `Tuist.Tests.Coverage.ExcludedPaths` pattern). `paths:` narrows it to those
  files. A file can have several rows per group, one per week its sets are
  in. The lines are merged and expanded in ClickHouse, so a caller joins them
  with the runs' rows there instead of reading every file's lines.
  """
  def lines_sql(project_id, plan, opts \\ []) do
    paths = Keyword.get(opts, :paths)
    ranked = Enum.with_index(plan)

    # Branches follow chunks of line sets, not sources: each set names its
    # group's rank, so a plan of many sources stays one branch per 50,000
    # sets. A group split across chunks gives a file several rows, as weeks do.
    sets = for {group, rank} <- ranked, {epoch, set} <- group.sets, do: {epoch, set, rank}

    {filesets_sql, filesets_params} =
      Storage.joined_param("filesets", for({group, rank} <- ranked, fileset <- group.filesets, do: "#{rank}:#{fileset}"))

    params =
      Map.merge(filesets_params, %{
        project_id: project_id,
        ranks: Enum.map(ranked, &elem(&1, 1)),
        source_runs: Enum.map(ranked, fn {group, _rank} -> group.source.run_id || "" end)
      })

    {branches, params} =
      sets
      |> Enum.chunk_every(@lines_chunk)
      |> Enum.with_index()
      |> Enum.map_reduce(params, fn {chunk, i}, params ->
        {sets_array, sets_params} =
          Storage.joined_param("sets_#{i}", Enum.map(chunk, fn {epoch, set, rank} -> "#{epoch}:#{set}:#{rank}" end))

        params =
          params
          |> Map.merge(sets_params)
          |> Map.put("epochs_#{i}", chunk |> Enum.map(&elem(&1, 0)) |> Enum.uniq())

        {lines_branch_sql(i, sets_array, not is_nil(paths)), params}
      end)

    params = if paths, do: Map.put(params, :paths, paths), else: params

    {filter, params} =
      case Keyword.get(opts, :excluded) do
        nil -> {"", params}
        excluded -> {"AND NOT match(path, {excluded:String})", Map.put(params, :excluded, excluded)}
      end

    union =
      case branches do
        [] -> "SELECT '' AS path, CAST([] AS Array(UInt32)) AS lines, toUInt32(0) AS rank WHERE 0"
        _ -> Enum.map_join(branches, "\nUNION ALL\n", &"SELECT path, lines, rank FROM (#{&1})")
      end

    # The plan-wide parameters are named once, outside the branches:
    # ClickHouse substitutes a parameter into the query wherever it appears.
    # Only the plan's file sets are read, not the project's.
    sql = """
    WITH plan_filesets AS (
      SELECT toUInt32(splitByChar(':', x)[1]) AS rank, toUInt64(splitByChar(':', x)[2]) AS fileset_id
      FROM (SELECT arrayJoin(#{filesets_sql}) AS x)
    )
    SELECT path, lines, rank, transform(rank, {ranks:Array(UInt32)}, {source_runs:Array(String)}, '') AS source_run
    FROM (#{union})
    WHERE (rank, path) NOT IN (
        SELECT r.rank, arrayJoin(fs.test_paths)
        FROM plan_filesets AS r
        INNER JOIN (
          SELECT fileset_id, test_paths FROM test_evidence_filesets FINAL
          WHERE project_id = {project_id:Int64} AND notEmpty(test_paths)
            AND fileset_id IN (SELECT fileset_id FROM plan_filesets)
        ) AS fs ON fs.fileset_id = r.fileset_id
      )
      #{filter}
    """

    {sql, params}
  end

  # A chunk's sets, sent as `epoch:line_set:rank` strings
  # (`Storage.joined_param/2`): ClickHouse holds an array parameter's every
  # element as a literal (about 2 KB each while analysing), which a plan of
  # 200,000 tests' sets outgrows.
  defp sets_sql(array_sql) do
    """
    SELECT toDate(splitByChar(':', x)[1]) AS epoch, toUInt64(splitByChar(':', x)[2]) AS line_set,
      toUInt32(splitByChar(':', x)[3]) AS rank
    FROM (SELECT arrayJoin(#{array_sql}) AS x)
    """
  end

  # One chunk of sets: each group's patterns' lines, merged per file.
  defp lines_branch_sql(key, array_sql, paths?) do
    paths_filter = if paths?, do: "AND path IN {paths:Array(String)}", else: ""

    """
    SELECT p.line_path AS path, l.lines AS lines, l.rank AS rank
    FROM (
      -- The sets share most patterns, so each group reads a pattern once,
      -- and a file's are merged by expanding their ranges.
      SELECT rank, epoch, path_id, CAST(arraySort(arrayDistinct(arrayFlatten(arrayMap((first, last) -> range(first, last + 1),
        arrayFilter((x, i) -> i % 2 = 1, ranges, arrayEnumerate(ranges)),
        arrayFilter((x, i) -> i % 2 = 0, ranges, arrayEnumerate(ranges)))))) AS Array(UInt32)) AS lines
      FROM (
        SELECT g.rank AS rank, pt.epoch AS epoch, pt.path_id AS path_id, groupArrayArray(pt.line_ranges) AS ranges
        FROM (
          SELECT DISTINCT s.rank AS rank, ls.epoch AS epoch, ls.pattern AS pattern
          FROM (#{sets_sql(array_sql)}) AS s
          INNER JOIN (
            SELECT epoch, line_set, arrayJoin(patterns) AS pattern FROM test_impact_line_sets
            WHERE project_id = {project_id:Int64} AND epoch IN {epochs_#{key}:Array(Date)}
              AND (epoch, line_set) IN (SELECT epoch, line_set FROM (#{sets_sql(array_sql)}))
          ) AS ls ON ls.epoch = s.epoch AND ls.line_set = s.line_set
        ) AS g
        INNER JOIN (
          SELECT epoch, pattern, path_id, line_ranges FROM test_impact_line_patterns
          WHERE project_id = {project_id:Int64} AND epoch IN {epochs_#{key}:Array(Date)}
            #{if paths?, do: "AND (epoch, path_id) IN (SELECT epoch, path_id FROM test_impact_line_paths WHERE project_id = {project_id:Int64} AND epoch IN {epochs_#{key}:Array(Date)} #{paths_filter})", else: ""}
        ) AS pt ON pt.epoch = g.epoch AND pt.pattern = g.pattern
        GROUP BY g.rank, pt.epoch, pt.path_id
      )
    ) AS l
    INNER JOIN (
      SELECT epoch, path_id, any(path) AS line_path FROM test_impact_line_paths
      WHERE project_id = {project_id:Int64} AND epoch IN {epochs_#{key}:Array(Date)} #{paths_filter}
      GROUP BY epoch, path_id
    ) AS p ON p.epoch = l.epoch AND p.path_id = l.path_id
    """
  end

  # Tests

  defp test_units([], _context), do: {[], %{}}

  defp test_units(tests, context) do
    {versioned, valid, invalid} =
      TestEvidence.matches(
        context.project.id,
        Enum.map(tests, & &1.test_case_id),
        &head_blobs(context, &1),
        context.scopes,
        context.validity,
        until: Map.get(context, :evidence_until)
      )

    baseline_failed = baseline_failures(context, tests)
    valid = Enum.group_by(valid, & &1.test_case_id)

    {units, reasons} =
      Enum.reduce(tests, {[], %{}}, fn test, {units, reasons} ->
        id = test.test_case_id

        case Map.get(valid, id) do
          nil ->
            cond do
              Map.has_key?(invalid, id) -> {units, Map.put(reasons, id, invalid[id])}
              MapSet.member?(versioned, id) -> {units, Map.put(reasons, id, :executed_file_changed)}
              # A failure under a version no run passed records nothing.
              MapSet.member?(baseline_failed, id) -> {units, Map.put(reasons, id, :test_failed)}
              true -> {units, reasons}
            end

          found ->
            case Enum.max_by(found, & &1.recorded_at, NaiveDateTime) do
              %{status: :failed} -> {units, Map.put(reasons, id, :test_failed)}
              confirmation -> {[test_unit(context, test, confirmation) | units], reasons}
            end
        end
      end)

    {kept, guard_reasons} = guard(units, context)
    {kept, Map.merge(reasons, guard_reasons)}
  end

  # The tests the baseline's runs failed or found flaky.
  defp baseline_failures(%{baseline: []}, _tests), do: MapSet.new()

  defp baseline_failures(context, tests) do
    """
    SELECT DISTINCT toString(assumeNotNull(test_case_id)) FROM test_case_runs
    WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)}
      AND module_name IN {modules:Array(String)} AND test_case_id IS NOT NULL AND (status = 'failure' OR is_flaky)
    """
    |> IngestRepo.query!(
      %{
        project_id: context.project.id,
        run_ids: Enum.map(context.baseline, & &1.test_run_id),
        modules: tests |> Enum.map(& &1.module_name) |> Enum.uniq()
      },
      settings: @settings
    )
    |> Map.fetch!(:rows)
    |> MapSet.new(&hd/1)
  end

  # The blobs of the paths at the commit: those its runs reported, then
  # those of the checkout its impact runs decided (the commit's tree, as the
  # decision read it), and the rest from its listing. A path the commit
  # doesn't have is left out.
  defp head_blobs(context, paths) do
    reported = Map.take(context.blobs, paths)

    decided =
      Enum.reduce(context.impact_runs, reported, fn run, found ->
        missing = Enum.reject(paths, &Map.has_key?(found, &1))
        Map.merge(TestEvidence.checkout_blobs(context.project.id, run, missing), found)
      end)

    missing = Enum.reject(paths, &Map.has_key?(decided, &1))
    Map.merge(context.blobs_now.(missing), decided)
  end

  defp test_unit(context, test, confirmation) do
    # A confirmation sits at a checkout key (`Checkout.key/3`): its commit,
    # plus the digest of a dirty checkout's uncommitted tracked files.
    {confirmation_sha, _digest} = Checkout.split(confirmation.commit_sha)

    %{
      kind: :test,
      key: test.test_case_id,
      module: test.module_name,
      tests: [test],
      sets: confirmation.sets,
      filesets: [confirmation.fileset_id],
      run_id: confirmation.test_run_id,
      source: %{
        sha: confirmation_sha,
        depth: Enum.find_value(context.baseline, &(&1.git_commit_sha == confirmation_sha && &1.depth)),
        ran_at: confirmation.recorded_at,
        run_id: confirmation.test_run_id
      }
    }
  end

  # The units whose evidence holds lines for every file that counts: a set
  # naming a file without its lines (a pattern with no ranges) that isn't
  # test code of the unit's file sets, excluded, or without executable lines
  # (`lineless/2`) leaves the unit out.
  defp guard([], _context), do: {[], %{}}

  defp guard(units, context) do
    unlined = unlined_paths(context.project.id, units |> Enum.flat_map(& &1.sets) |> Enum.uniq())

    if unlined == %{} do
      {units, %{}}
    else
      test_paths = test_paths(context.project.id, units |> Enum.flat_map(& &1.filesets) |> Enum.uniq())
      lineless = lineless(context, unlined |> Map.values() |> List.flatten() |> Enum.uniq())

      Enum.reduce(units, {[], %{}}, fn unit, {kept, reasons} ->
        own_tests = unit.filesets |> Enum.flat_map(&Map.get(test_paths, &1, [])) |> MapSet.new()

        lacking? =
          Enum.any?(unit.sets, fn set ->
            unlined
            |> Map.get(set, [])
            |> Enum.any?(
              &(not MapSet.member?(own_tests, &1) and not MapSet.member?(lineless, &1) and
                  not ExcludedPaths.excluded?(context.excluded, &1))
            )
          end)

        if lacking?, do: {kept, Map.put(reasons, unit.key, :evidence_without_lines)}, else: {[unit | kept], reasons}
      end)
    end
  end

  # The paths that count toward no figure at the commit: every coverage
  # layout stored for the path at the commit's blob holds no executable
  # lines, such as a gettext catalog or a page `cover` attributes to a module
  # (test code is stored without lines too, and counts toward none either).
  # A path without a blob at the commit or without a layout at it is unknown,
  # and counts.
  defp lineless(_context, []), do: MapSet.new()

  defp lineless(context, paths) do
    pairs = context |> head_blobs(paths) |> Enum.reject(fn {_path, blob} -> blob == "" end)

    if pairs == [] do
      MapSet.new()
    else
      {pairs_sql, pairs_params} = Storage.array_param("pairs", "Array(Tuple(String, String))", pairs)

      """
      SELECT path FROM coverage_file_layouts
      WHERE project_id = {project_id:Int64}
        AND (path, git_blob_id) IN (SELECT t.1, t.2 FROM (SELECT arrayJoin(#{pairs_sql}) AS t))
      GROUP BY path
      HAVING countIf(notEmpty(line_numbers)) = 0
      """
      |> Storage.query!(Map.put(pairs_params, :project_id, context.project.id), settings: @settings)
      |> Map.fetch!(:rows)
      |> MapSet.new(&hd/1)
    end
  end

  # The paths each set names without lines, by `{epoch, line_set}`.
  defp unlined_paths(project_id, sets) do
    sets
    |> Enum.chunk_every(@sets_chunk)
    |> Enum.flat_map(fn chunk ->
      {sets_array, sets_params} = Storage.joined_param("sets", Enum.map(chunk, fn {epoch, set} -> "#{epoch}:#{set}" end))

      """
      SELECT s.epoch, s.line_set, p.path FROM (
        SELECT epoch, line_set, arrayJoin(patterns) AS pattern FROM test_impact_line_sets
        WHERE project_id = {project_id:Int64} AND epoch IN {epochs:Array(Date)}
          AND (epoch, line_set) IN (
            SELECT toDate(splitByChar(':', x)[1]), toUInt64(splitByChar(':', x)[2]) FROM (SELECT arrayJoin(#{sets_array}) AS x)
          )
      ) AS s
      INNER JOIN (
        SELECT epoch, pattern, path_id FROM test_impact_line_patterns
        WHERE project_id = {project_id:Int64} AND epoch IN {epochs:Array(Date)} AND empty(line_ranges)
      ) AS u ON u.epoch = s.epoch AND u.pattern = s.pattern
      INNER JOIN (
        SELECT epoch, path_id, any(path) AS path FROM test_impact_line_paths
        WHERE project_id = {project_id:Int64} AND epoch IN {epochs:Array(Date)}
        GROUP BY epoch, path_id
      ) AS p ON p.epoch = u.epoch AND p.path_id = u.path_id
      """
      |> Storage.query!(
        Map.merge(sets_params, %{project_id: project_id, epochs: chunk |> Enum.map(&elem(&1, 0)) |> Enum.uniq()}),
        settings: @settings
      )
      |> Map.fetch!(:rows)
    end)
    |> Enum.group_by(fn [epoch, set, _path] -> {epoch, set} end, fn [_epoch, _set, path] -> path end)
  end

  defp test_paths(project_id, fileset_ids) do
    {ids_array, ids_params} = Storage.array_param("ids", "Array(UInt64)", fileset_ids)

    """
    SELECT fileset_id, any(test_paths) FROM test_evidence_filesets FINAL
    WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT arrayJoin(#{ids_array}))
    GROUP BY fileset_id
    """
    |> Storage.query!(Map.put(ids_params, :project_id, project_id), settings: @settings)
    |> Map.fetch!(:rows)
    |> Map.new(fn [id, paths] -> {id, paths} end)
  end

  # Nearest first; a source that isn't a baseline commit, such as a
  # branch's own earlier run, has no depth and comes last, newest first, as `Reported` ranks its sources.
  defp source_rank(%{depth: depth, ran_at: ran_at}), do: {depth, -DateTime.to_unix(utc(ran_at), :microsecond)}

  defp utc(%DateTime{} = at), do: at
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
end
