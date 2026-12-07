defmodule TuistTestSupport.Fixtures.TestSelectionFixtures do
  @moduledoc """
  Fixtures for coverage-based test selection: impact runs with the decision
  they stored, their diffs, the baselines requests resolve
  (`Tuist.TestImpactAnalysis.Baseline`), and the baseline runs whose tests
  a decision, a fallback and the modules hashing skipped are derived from.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Baseline
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.Tests.CoverageRun
  alias Tuist.Tests.TestCase
  alias TuistTestSupport.Fixtures.RunsFixtures

  @doc """
  Inserts an impact run for `project_id` and returns it. `selected` and
  `skipped` are the tests its decision selected and skipped as `unaffected`
  (maps over a test's fields; `name` at least, and `reason` and
  `matched_path` for a selected one): a selected run with a baseline and
  tests stores its selected ones as its decision, against a baseline run
  that executed all of them (`baseline_fixture/1`), whose id it records in
  `baseline_run_ids`, or against the baseline runs already seeded at the
  baseline for its scheme. The selected count is derived from them, unless
  `selected_count` says otherwise (more than stored makes the decision
  incomplete). `skipped_count` defaults to the `unaffected` rule's
  skips in `rule_trace` plus the tests in `skipped_modules` (the modules
  hashing found not changed and their tests).

  The run is inserted as given rather than through `Storage.create_run/1`,
  which stamps it with the current time: callers place runs in periods.
  `stores` says where: PostgreSQL, with the decision read back from
  ClickHouse's copy, and ClickHouse by default; `[:clickhouse]` for a run a
  server on the previous release wrote.
  """
  def run_fixture(attrs \\ []) do
    project_id = Keyword.fetch!(attrs, :project_id)
    id = Keyword.get(attrs, :id, UUIDv7.generate())
    inserted_at = Keyword.get(attrs, :inserted_at, NaiveDateTime.utc_now())
    commit_sha = Keyword.get(attrs, :commit_sha, "a1b2c3d4e5f6")
    baseline_sha = Keyword.get(attrs, :baseline_sha, "0f0f0f0f0f0f")
    outcome = Keyword.get(attrs, :outcome, "selected")
    build_context = Keyword.get(attrs, :build_context, %{"scheme" => "App", "destination" => "iPhone 17 Pro · iOS 26.1"})
    platform = Keyword.get(attrs, :platform, "ios")

    selected =
      attrs
      |> Keyword.get(:selected, [])
      |> Enum.map(&Map.merge(%{reason: "impacted", matched_path: ""}, test_attrs(&1)))

    skipped =
      attrs
      |> Keyword.get(:skipped, [])
      |> Enum.map(&Map.merge(test_attrs(&1), %{reason: "unaffected", matched_path: ""}))

    rule_trace = Keyword.get(attrs, :rule_trace, [])

    unaffected =
      Enum.find_value(rule_trace, 0, fn entry -> if entry.rule == "unaffected", do: entry.skipped end)

    skipped_modules = Keyword.get(attrs, :skipped_modules, %{})
    skipped_count = Keyword.get(attrs, :skipped_count, unaffected + Enum.sum(Map.values(skipped_modules)))

    decided? = outcome == "selected" and baseline_sha not in [nil, ""] and selected ++ skipped != []

    baseline_run_ids =
      Keyword.get_lazy(attrs, :baseline_run_ids, fn ->
        if decided?,
          do: baseline_run_ids(project_id, baseline_sha, Map.get(build_context, "scheme", ""), selected ++ skipped),
          else: []
      end)

    run =
      struct(Run, %{
        id: id,
        project_id: project_id,
        inserted_at: inserted_at,
        head_sha: Keyword.get(attrs, :head_sha, commit_sha),
        commit_sha: commit_sha,
        baseline_sha: baseline_sha,
        baseline_run_ids: baseline_run_ids,
        git_branch: Keyword.get(attrs, :git_branch, "feature/search"),
        dirty: Keyword.get(attrs, :dirty, false),
        dirty_files: attrs |> Keyword.get(:dirty_files, []) |> Enum.map(&{&1.path, &1.status, &1.blob}),
        strategy: "coverage",
        build_system: "xcode",
        platform: platform,
        build_context: build_context,
        requested_modules:
          Keyword.get_lazy(attrs, :requested_modules, fn -> decided_modules(decided?, selected ++ skipped) end),
        outcome: outcome,
        reason: Keyword.get(attrs, :reason, ""),
        matched_path: Keyword.get(attrs, :matched_path, ""),
        matched_pattern: Keyword.get(attrs, :matched_pattern, ""),
        tracked_files: Keyword.get(attrs, :tracked_files, []),
        paths: Keyword.get(attrs, :paths, []),
        rules_version: Keyword.get(attrs, :rules_version, "1"),
        rule_trace: Enum.map(rule_trace, &{&1.rule, &1.selected, &1.skipped, &1.verdict}),
        requested_count:
          Keyword.get(attrs, :requested_count, if(outcome == "fallback", do: 0, else: length(selected) + skipped_count)),
        selected_count: Keyword.get(attrs, :selected_count, if(outcome == "fallback", do: 0, else: length(selected))),
        skipped_count: if(outcome == "fallback", do: Keyword.get(attrs, :skipped_count, 0), else: skipped_count),
        skipped_modules: skipped_modules
      })

    {:ok, _} = IngestRepo.insert(run)

    store(run, decided?, selected, skipped, Keyword.get(attrs, :stores, [:postgres, :clickhouse]))

    {:ok, run} = Storage.get_run(project_id, id)
    run
  end

  # The run's decision in ClickHouse, then its PostgreSQL row when `stores`
  # has it, with the decision read back from ClickHouse.
  defp store(run, decided?, selected, skipped, stores) do
    if decided?, do: store_decided(run.project_id, run.id, selected, skipped, hd(run.baseline_run_ids))
    if :postgres in stores, do: insert_record(run, decided?)
  end

  defp insert_record(run, decided?) do
    decision =
      case decided? && Decision.stored(run.project_id, run.id) do
        %{tests: tests} -> Decision.encode(Map.new(tests, &{&1.test_case_id, &1}))
        _ -> %{}
      end

    Repo.insert!(Storage.record(run, decision))
  end

  # The decided tests' names, the evidence of those with `:files` (as the
  # baseline run `test_run_id` recorded it) and the stored decision.
  defp store_decided(project_id, run_id, selected, skipped, test_run_id) do
    names_fixture(project_id, selected ++ skipped)

    for test <- selected ++ skipped, files = Map.get(test, :files), files != nil do
      evidence_fixture(project_id: project_id, test: test, files: files, test_run_id: test_run_id)
    end

    Decision.store(
      project_id,
      run_id,
      Map.new(selected, fn test ->
        {test.test_case_id, Map.merge(test, %{decision: :selected, matched_path: Map.get(test, :matched_path, "")})}
      end)
    )
  end

  # The baseline's runs of `scheme` at `baseline_sha`, or a new baseline run
  # holding the decided tests when it has none.
  defp baseline_run_ids(project_id, baseline_sha, scheme, tests) do
    existing =
      ClickHouseRepo.all(
        from(r in CoverageRun,
          where: r.project_id == ^project_id and r.git_commit_sha == ^baseline_sha and r.scheme == ^scheme,
          distinct: true,
          select: r.test_run_id
        )
      )

    if existing == [] do
      baseline =
        baseline_fixture(
          project_id: project_id,
          baseline_sha: baseline_sha,
          scheme: scheme,
          tests: Enum.map(tests, &Map.take(&1, [:test_case_id, :module_name, :suite_name, :name]))
        )

      [baseline.id]
    else
      existing
    end
  end

  defp decided_modules(false, _tests), do: []
  defp decided_modules(true, tests), do: tests |> Enum.map(& &1.module_name) |> Enum.uniq()

  defp test_attrs(test) do
    Map.merge(%{test_case_id: UUIDv7.generate(), module_name: "AppTests", suite_name: "AppTests"}, test)
  end

  @doc """
  Inserts a baseline (`Tuist.TestImpactAnalysis.Baseline`) at `commit_sha`
  for the scope (`repository_id`, `scheme`, `platform`) holding the runs
  `test_run_ids`, and returns it.
  """
  def baseline_record_fixture(attrs \\ []) do
    now = DateTime.utc_now()

    Repo.insert!(%Baseline{
      id: UUIDv7.generate(),
      project_id: Keyword.fetch!(attrs, :project_id),
      repository_id: Keyword.get(attrs, :repository_id, 1),
      commit_sha: Keyword.get(attrs, :commit_sha, "0f0f0f0f0f0f"),
      scheme: Keyword.get(attrs, :scheme, "App"),
      platform: Keyword.get(attrs, :platform, "ios"),
      test_run_ids: Keyword.get(attrs, :test_run_ids, []),
      ran_at: Keyword.get(attrs, :ran_at, now),
      expires_at: DateTime.add(now, 31, :day)
    })
  end

  @doc """
  Records the content-addressed evidence of `test` (a map with
  `test_case_id`, `module_name` and `suite_name`): a version over `files`
  (the paths it executed, `Tests/` ones its test code), created `at`, and a
  passing confirmation by the run `test_run_id` at `commit_sha`.
  """
  def evidence_fixture(attrs \\ []) do
    test = Keyword.fetch!(attrs, :test)
    paths = attrs |> Keyword.fetch!(:files) |> Enum.sort()
    at = Keyword.get(attrs, :at, NaiveDateTime.utc_now())

    params = %{
      project_id: Keyword.fetch!(attrs, :project_id),
      test_case_id: test.test_case_id,
      module_name: test.module_name,
      suite_name: test.suite_name,
      fileset_id: :erlang.phash2(paths, 4_294_967_296),
      paths: paths,
      commit_sha: Keyword.get(attrs, :commit_sha, "0f0f0f0f0f0f"),
      test_run_id: Keyword.get_lazy(attrs, :test_run_id, &UUIDv7.generate/0),
      at: at
    }

    for sql <- [
          """
          INSERT INTO test_evidence_filesets (project_id, fileset_id, paths, test_paths, recorded_at)
          SELECT {project_id:Int64}, {fileset_id:UInt64}, {paths:Array(String)},
            arrayFilter(p -> startsWith(p, 'Tests/'), {paths:Array(String)}), {at:DateTime64(6)}
          """,
          """
          INSERT INTO test_evidence_versions
            (project_id, scope, test_case_id, fileset_id, state_digest, module_name, suite_name, created_at, confirmed_at)
          SELECT {project_id:Int64}, 0, toUUID({test_case_id:String}), {fileset_id:UInt64}, 0, {module_name:String},
            {suite_name:String}, {at:DateTime64(6)}, {at:DateTime64(6)}
          """,
          """
          INSERT INTO test_evidence_confirmations
            (project_id, scope, test_case_id, fileset_id, state_digest, commit_sha, status, test_run_id, epoch,
             test_line_set, suite_line_set, recorded_at)
          SELECT {project_id:Int64}, 0, toUUID({test_case_id:String}), {fileset_id:UInt64}, 0, {commit_sha:String},
            'passed', toUUID({test_run_id:String}), toMonday({at:DateTime64(6)}), 0, 0, {at:DateTime64(6)}
          """
        ],
        do: IngestRepo.query!(sql, params)

    :ok
  end

  # Names the tests in `test_cases`, as the pages read them.
  defp names_fixture(project_id, tests) do
    IngestRepo.insert_all(
      TestCase,
      Enum.map(tests, fn test ->
        %{
          id: test.test_case_id,
          project_id: project_id,
          name: test.name,
          module_name: test.module_name,
          suite_name: test.suite_name,
          last_status: "success",
          last_duration: 0,
          last_ran_at: NaiveDateTime.utc_now(),
          state: "enabled",
          inserted_at: NaiveDateTime.utc_now(),
          recent_durations: [],
          avg_duration: 0
        }
      end)
    )
  end

  @doc """
  Stores the diff between `baseline_sha` and the checked-out `commit_sha`
  with the given `changed_files` (maps with `path` at least).
  """
  def diff_fixture(attrs \\ []) do
    changed_files =
      attrs
      |> Keyword.get(:changed_files, [])
      |> Enum.map(&Map.merge(%{status: "M", blob: "", affected_modules: []}, &1))

    :ok =
      Storage.put_diff(%{
        project_id: Keyword.fetch!(attrs, :project_id),
        commit_sha: Keyword.get(attrs, :commit_sha, "a1b2c3d4e5f6"),
        baseline_sha: Keyword.get(attrs, :baseline_sha, "0f0f0f0f0f0f"),
        changed_files: changed_files,
        changed_files_count: Keyword.get(attrs, :changed_files_count)
      })
  end

  @doc """
  Inserts the baseline run of `baseline_sha`: a test run that reported
  coverage for `scheme`, with a test case run per test in `tests` (maps
  with `test_case_id` and `name` at least). Returns the test run.
  """
  def baseline_fixture(attrs \\ []) do
    project_id = Keyword.fetch!(attrs, :project_id)
    baseline_sha = Keyword.get(attrs, :baseline_sha, "0f0f0f0f0f0f")
    scheme = Keyword.get(attrs, :scheme, "App")

    {:ok, test_run} =
      RunsFixtures.test_fixture(
        project_id: project_id,
        git_commit_sha: baseline_sha,
        scheme: scheme,
        git_branch: "main",
        test_modules: []
      )

    for test <- Keyword.get(attrs, :tests, []) do
      RunsFixtures.test_case_run_fixture(
        Keyword.merge(
          [project_id: project_id, test_run_id: test_run.id, git_commit_sha: baseline_sha, scheme: scheme],
          Map.to_list(test)
        )
      )
    end

    IngestRepo.insert_all(CoverageRun, [
      %{
        project_id: project_id,
        test_run_id: test_run.id,
        scheme: scheme,
        git_commit_sha: baseline_sha,
        covered_lines: 1,
        executable_lines: 2,
        version: 1,
        inserted_at: NaiveDateTime.utc_now()
      }
    ])

    test_run
  end
end
