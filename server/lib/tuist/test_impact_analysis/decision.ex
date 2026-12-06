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

  Only the selected tests are stored (`store/3`, `test_impact_run_selected`):
  the skipped ones are the baseline runs' other tests in the requested
  modules, read back by `stored/2`.
  """
  alias Tuist.IngestRepo
  alias Tuist.Projects.Project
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
  commit, stored for the request's commit, or under `diff_sha` when given:
  a dirty checkout's, `Tuist.TestImpactAnalysis.Runs.diff_sha/1`). `request`
  has the checked-out `commit_sha`, `scheme`, `platform`, `requested_modules`
  and `tracked_files`. Returns each test's `%{test_case_id, module_name,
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
    """
    WITH #{universe_sql()},
    diff_paths AS (
      SELECT tupleElement(f, 1) AS path
      FROM (
        SELECT changed_files FROM test_impact_diffs
        WHERE project_id = {project_id:Int64} AND commit_sha = {commit_sha:String} AND baseline_sha = {baseline_sha:String}
        LIMIT 1
      )
      ARRAY JOIN changed_files AS f
    ),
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
    |> query!(%{
      project_id: project_id,
      run_ids: baseline.test_run_ids,
      modules: request.requested_modules,
      commit_sha: Map.get(request, :diff_sha, request.commit_sha),
      baseline_sha: baseline.commit_sha,
      scope: TestEvidence.scope(baseline.scheme, baseline.platform)
    })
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
  Stores the decision's selected tests for the impact run `run_id`, and the
  skipped ones with a matched path (`mark_added/2`), which keep it.
  """
  def store(project_id, run_id, decisions) do
    inserted_at = NaiveDateTime.utc_now()

    decisions
    |> Map.values()
    |> Enum.filter(&(&1.decision == :selected or &1.matched_path not in [nil, ""]))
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

    selected =
      """
      SELECT toString(test_case_id), reason, matched_path FROM test_impact_run_selected FINAL
      WHERE project_id = {project_id:Int64} AND test_impact_run_id = {run_id:UUID}
      """
      |> query!(params)
      |> Map.new(fn [id, reason, path] -> {id, {String.to_existing_atom(reason), if(path != "", do: path)}} end)

    # A decision written only in part, its storing having failed midway,
    # counts as none.
    if Enum.count(selected, fn {_id, {reason, _path}} -> reason != :unaffected end) == run.selected_count do
      tests =
        "WITH #{universe_sql()} SELECT toString(test_case_id), m, s, n FROM universe"
        |> query!(params)
        |> Enum.map(fn [id, module_name, suite_name, name] ->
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
