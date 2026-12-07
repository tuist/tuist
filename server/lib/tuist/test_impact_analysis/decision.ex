defmodule Tuist.TestImpactAnalysis.Decision do
  @moduledoc """
  Decides an impact run from content-addressed evidence
  (`Tuist.TestImpactAnalysis.TestEvidence`): which of the tests the
  baseline's runs executed in the modules left to decide run, and why.

  A changed tracked file decides nothing: every test runs
  (`tracked_path/2`). Otherwise each test is decided by its own evidence,
  wherever it was recorded:

  - **skipped** (`unaffected`) when one of its newest versions matches the
    checkout byte for byte and the newest such confirmation, at a commit
    whose tracked files are the baseline's, passed;
  - **selected** as `failed_last_run` when that confirmation failed.

  A test nothing matches is selected, explained by the version its baseline
  run confirmed: `test_file_changed` with the first changed path that is
  test code in that version's file set (a test file of its suite included),
  else `impacted` with the first changed path, else `failed_last_run` when
  the baseline run failed it, else `no_evidence`.

  A skipped test of a module the client says gained a file (`A` with the
  module in `affected_modules`) keeps that file as its matched path, so the
  module's skip list names its tests rather than the module and a test the
  file adds runs.

  Only the selected tests are stored, on the PostgreSQL run (`encode/1`) and
  in ClickHouse's copy (`store/3`, `test_impact_run_selected`): the skipped
  ones are the baseline runs' other tests in the requested modules, read
  back by `stored/2`.
  """
  import Bitwise

  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.TestImpactAnalysis.TrackedFiles

  @settings [select_sequential_consistency: 1, max_threads: 4]
  @zero_uuid "00000000-0000-0000-0000-000000000000"
  @insert_chunk_size 10_000

  @doc """
  The first changed file, in path order, that is one of the project's
  tracked files (`Tuist.TestImpactAnalysis.TrackedFiles`: its build
  system's defaults plus the configured `patterns`, within the coverage
  `paths`): a change that can affect any test without showing in coverage.
  `%{path, pattern, default}`, or nil when none is.
  """
  def tracked_path(%Project{} = project, changed_files, patterns \\ [], paths \\ []) do
    project |> TrackedFiles.matcher(patterns, paths) |> TrackedFiles.first_match(changed_files)
  end

  @doc """
  Decides the tests the `baseline`'s runs (`Tuist.TestImpactAnalysis.Baseline`)
  executed in `request.requested_modules` against `changed_files`
  (`%{path, status, blob, affected_modules}`, the diff from the baseline's
  commit within the coverage paths). `request` has the checked-out
  `commit_sha`, the whole `diff` the evidence is matched against (the
  request's own, never the stored copy read back), `scheme`, `platform`,
  `requested_modules` and `tracked_files`. Returns each test's `%{test_case_id, module_name,
  suite_name, name, decision, reason, matched_path}` by test case id.
  """
  def decide(_project, %{requested_modules: []}, _baseline, _changed_files), do: %{}

  def decide(%Project{} = project, request, baseline, changed_files) do
    verdicts = TestEvidence.verdicts(project, request, baseline)

    project.id
    |> explained(request, baseline)
    |> Map.new(fn test ->
      {reason, matched_path} =
        case Map.get(verdicts, test.test_case_id) do
          {:passed, _run_id} -> {:unaffected, nil}
          {:failed, _run_id} -> {:failed_last_run, nil}
          nil -> unmatched(test)
        end

      decision = if reason == :unaffected, do: :skipped, else: :selected

      {test.test_case_id,
       %{
         test_case_id: test.test_case_id,
         module_name: test.module_name,
         suite_name: test.suite_name,
         name: test.name,
         decision: decision,
         reason: reason,
         matched_path: matched_path
       }}
    end)
    |> mark_added(changed_files)
  end

  defp unmatched(%{changed_test_path: path}) when path != "", do: {:test_file_changed, path}
  defp unmatched(%{changed_path: path}) when path != "", do: {:impacted, path}
  defp unmatched(%{failed: true}), do: {:failed_last_run, nil}
  defp unmatched(_test), do: {:no_evidence, nil}

  # Each test of the baseline's runs in the requested modules, with whether
  # they failed it, and the first changed paths (test code first) in the file
  # set of the version they confirmed: the diff's paths are what changed
  # since those runs.
  defp explained(project_id, request, baseline) do
    {diff_sql, diff_params} = Storage.strings_param("diff", Enum.map(request.diff, & &1.path))

    """
    WITH #{universe_sql()},
    diff_paths AS (SELECT arrayJoin(#{diff_sql}) AS path),
    base_versions AS (
      SELECT test_case_id, argMax(fileset_id, recorded_at) AS fileset_id FROM test_evidence_confirmations
      WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64} AND test_run_id IN {run_ids:Array(UUID)}
      GROUP BY test_case_id
    ),
    -- Each base file set's first changed path, and first changed test path,
    -- computed once per file set rather than per test.
    fileset_changes AS (
      SELECT fileset_id, arrayFirst(p -> p IN (SELECT path FROM diff_paths), paths) AS changed_path,
        arrayFirst(p -> p IN (SELECT path FROM diff_paths), test_paths) AS changed_test_path
      FROM test_evidence_filesets FINAL
      WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT fileset_id FROM base_versions)
    ),
    changed AS (
      SELECT b.test_case_id AS test_case_id, [c.changed_path] AS paths, [c.changed_test_path] AS test_paths
      FROM base_versions AS b
      INNER JOIN fileset_changes AS c ON c.fileset_id = b.fileset_id
      WHERE c.changed_path != ''
    )
    SELECT toString(u.test_case_id), u.m, u.s, u.n, u.failed, c.paths[1], c.test_paths[1]
    FROM universe AS u
    LEFT JOIN changed AS c ON c.test_case_id = u.test_case_id
    """
    |> query!(
      Map.merge(diff_params, %{
        project_id: project_id,
        run_ids: baseline.test_run_ids,
        modules: request.requested_modules,
        scope: TestEvidence.scope(baseline.scheme, baseline.platform)
      })
    )
    |> Enum.map(fn [id, module_name, suite_name, name, failed, changed_path, changed_test_path] ->
      %{
        test_case_id: id,
        module_name: module_name,
        suite_name: suite_name,
        name: name,
        failed: failed in [true, 1],
        changed_path: changed_path,
        changed_test_path: changed_test_path
      }
    end)
  end

  # `universe`: the tests the runs `{run_ids}` executed in `{modules}`, by
  # test case id, with their names and whether a run failed them.
  defp universe_sql do
    """
    universe AS (
      SELECT assumeNotNull(test_case_id) AS test_case_id, any(module_name) AS m, any(suite_name) AS s, any(name) AS n,
        max(status = 'failure' OR is_flaky) AS failed
      FROM test_case_runs
      WHERE project_id = {project_id:Int64} AND test_run_id IN {run_ids:Array(UUID)} AND test_case_id IS NOT NULL
        AND module_name IN {modules:Array(String)}
      GROUP BY test_case_id
    )
    """
  end

  # A skipped test of a module that gained a file keeps that file as its
  # matched path, so its module's skip list names its tests and never the
  # module: a test the added file defines, which no evidence knows yet, runs.
  defp mark_added(decisions, changed_files) do
    added =
      changed_files
      |> Enum.filter(&(&1.status == "A"))
      |> Enum.sort_by(& &1.path, :desc)
      |> Enum.flat_map(fn file -> Enum.map(Map.get(file, :affected_modules) || [], &{&1, file.path}) end)
      |> Map.new()

    if added == %{} do
      decisions
    else
      Map.new(decisions, fn
        {id, %{decision: :skipped, module_name: module} = test} when is_map_key(added, module) ->
          {id, %{test | matched_path: added[module]}}

        entry ->
          entry
      end)
    end
  end

  @doc """
  The decision as the PostgreSQL run holds it (`RunRecord`): its selected
  tests and the skipped ones with a matched path (`mark_added/2`), grouped
  by reason and matched path, each group the tests' positions in the run's
  universe (every test it decided, ordered by test case id), as
  `%{decision, universe_count, universe_digest}`. Positions take a byte or
  two each where test case ids would take 16, so a decision over 200k tests
  stays tens of kilobytes; the universe's size and digest tell `stored/2`
  whether the universe it reads again is the one decided.
  """
  def encode(decisions) do
    ids = decisions |> Map.keys() |> Enum.sort()
    positions = ids |> Enum.with_index() |> Map.new()

    groups =
      decisions
      |> Map.values()
      |> Enum.filter(&stored?/1)
      |> Enum.group_by(&{to_string(&1.reason), &1.matched_path || ""}, &Map.fetch!(positions, &1.test_case_id))
      |> Enum.sort()
      |> Enum.map(fn {{reason, path}, positions} -> {reason, path, varints(Enum.sort(positions))} end)

    %{
      decision: :erlang.term_to_binary(groups, compressed: 6),
      universe_count: length(ids),
      universe_digest: universe_digest(ids)
    }
  end

  @doc """
  The tests a decision `encode/1` stored, `%{test_case_id => {reason, matched_path}}`,
  given its universe's test case ids: `:error` when they aren't the universe
  it decided, the baseline runs' tests having expired since.
  """
  def decode(%{decision: decision, universe_count: count, universe_digest: digest}, ids) when is_binary(decision) do
    ids = Enum.sort(ids)

    if length(ids) == count and universe_digest(ids) == digest do
      universe = List.to_tuple(ids)

      selected =
        for {reason, path, positions} <- :erlang.binary_to_term(decision, [:safe]),
            position <- positions(positions),
            into: %{},
            do: {elem(universe, position), {String.to_existing_atom(reason), if(path != "", do: path)}}

      {:ok, selected}
    else
      :error
    end
  end

  def decode(_run, _ids), do: :error

  defp stored?(test), do: test.decision == :selected or test.matched_path not in [nil, ""]

  defp universe_digest(ids), do: :sha256 |> :crypto.hash(ids) |> binary_part(0, 16)

  # Sorted positions as the gaps between them, each a little-endian base-128
  # varint: consecutive positions take a byte each.
  defp varints(positions) do
    positions
    |> Enum.map_reduce(-1, fn position, previous -> {varint(position - previous - 1), position} end)
    |> elem(0)
    |> IO.iodata_to_binary()
  end

  defp varint(value) when value < 128, do: <<value>>
  defp varint(value), do: [<<1::1, value &&& 127::7>>, varint(value >>> 7)]

  defp positions(binary), do: positions(binary, -1, 0, 0, [])

  defp positions(<<>>, _previous, _value, _shift, positions), do: Enum.reverse(positions)

  defp positions(<<1::1, bits::7, rest::binary>>, previous, value, shift, positions),
    do: positions(rest, previous, value ||| bits <<< shift, shift + 7, positions)

  defp positions(<<0::1, bits::7, rest::binary>>, previous, value, shift, positions) do
    position = previous + 1 + (value ||| bits <<< shift)
    positions(rest, position, 0, 0, [position | positions])
  end

  @doc """
  Copies the decision's selected tests for the impact run `run_id`, and the
  skipped ones with a matched path (`mark_added/2`), which keep it, to
  ClickHouse (`test_impact_run_selected`), for the selections pages and
  servers on the previous release. Best effort (`Storage.copy/2`).
  """
  def store(project_id, run_id, decisions) do
    Storage.copy(run_id, fn -> store_copy(project_id, run_id, decisions) end)
  end

  defp store_copy(project_id, run_id, decisions) do
    inserted_at = NaiveDateTime.utc_now()

    decisions
    |> Map.values()
    |> Enum.filter(&stored?/1)
    |> Enum.chunk_every(@insert_chunk_size)
    |> Enum.each(fn tests ->
      IngestRepo.query!(
        """
        INSERT INTO test_impact_run_selected
          (project_id, test_impact_run_id, test_case_id, module_name, suite_name, reason, matched_path, inserted_at)
        SELECT {project_id:Int64}, {run_id:UUID}, toUUID(t.1), t.2, t.3, t.4, t.5, {inserted_at:DateTime64(6)}
        FROM (SELECT arrayJoin({tests:Array(Tuple(String, String, String, String, String))}) AS t)
        """,
        %{
          project_id: project_id,
          run_id: run_id,
          inserted_at: inserted_at,
          tests:
            Enum.map(
              tests,
              &{&1.test_case_id, &1.module_name, &1.suite_name, to_string(&1.reason), &1.matched_path || ""}
            )
        },
        settings: [insert_quorum: "auto", insert_quorum_timeout: 10_000]
      )
    end)
  end

  @doc """
  The impact run's stored decision: `%{tests}`, every test the baseline's
  runs executed in its requested modules as `%{test_case_id, module_name,
  suite_name, name, decision, reason, matched_path}` (`matched_path` nil
  when no file decided it); nil when the run didn't select or its decision
  isn't complete.
  """
  def stored(project_id, run_id) do
    case Storage.get_run(project_id, run_id) do
      {:ok, %{outcome: "selected", baseline_run_ids: [_ | _], requested_modules: [_ | _]} = run} ->
        stored_run(project_id, run)

      _ ->
        nil
    end
  end

  defp stored_run(project_id, run) do
    params = %{
      project_id: project_id,
      run_id: run.id,
      run_ids: run.baseline_run_ids,
      modules: run.requested_modules
    }

    with {selected, universe} <- selected(run, params) do
      tests =
        Enum.map(universe, fn [id, module_name, suite_name, name] ->
          {decision, {reason, path}} =
            case Map.get(selected, id) do
              nil -> {:skipped, {:unaffected, nil}}
              {:unaffected, _path} = marked -> {:skipped, marked}
              found -> {:selected, found}
            end

          %{
            test_case_id: id,
            module_name: module_name,
            suite_name: suite_name,
            name: name,
            decision: decision,
            reason: reason,
            matched_path: path
          }
        end)

      %{tests: tests}
    end
  end

  # The run's stored tests and its universe, or nil when the decision isn't
  # whole: a PostgreSQL run's when the universe is no longer the one decided
  # (`decode/2`), a ClickHouse copy's when its storing failed midway.
  defp selected(%Run{stored_in: :postgres} = run, params) do
    universe = universe!(params)

    case decode(run, Enum.map(universe, &hd/1)) do
      {:ok, selected} -> {selected, universe}
      :error -> nil
    end
  end

  defp selected(run, params) do
    selected =
      """
      SELECT toString(test_case_id), reason, matched_path FROM test_impact_run_selected FINAL
      WHERE project_id = {project_id:Int64} AND test_impact_run_id = {run_id:UUID}
      """
      |> query!(params)
      |> Map.new(fn [id, reason, path] -> {id, {String.to_existing_atom(reason), if(path != "", do: path)}} end)

    if Enum.count(selected, fn {_id, {reason, _path}} -> reason != :unaffected end) == run.selected_count,
      do: {selected, universe!(params)}
  end

  defp universe!(params),
    do: query!("WITH #{universe_sql()} SELECT toString(test_case_id), m, s, n FROM universe", params)

  @doc "How many tests the `baseline`'s runs executed in each of `modules`, as `%{module => count}`, 0 for one they didn't."
  def module_counts(_project_id, _baseline, []), do: %{}

  def module_counts(project_id, baseline, modules) do
    counts =
      "WITH #{universe_sql()} SELECT m, count() FROM universe GROUP BY m"
      |> query!(%{project_id: project_id, run_ids: baseline.test_run_ids, modules: modules})
      |> Map.new(fn [module, count] -> {module, count} end)

    Map.new(modules, &{&1, Map.get(counts, &1, 0)})
  end

  @doc "The zero UUID, which tests decided by content-addressed evidence name as no snapshot."
  def zero_uuid, do: @zero_uuid

  defp query!(sql, params), do: IngestRepo.query!(sql, params, settings: @settings).rows
end
