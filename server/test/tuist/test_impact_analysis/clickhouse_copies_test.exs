defmodule Tuist.TestImpactAnalysis.ClickHouseCopiesTest do
  # Creates and drops ClickHouse tables, which the ClickHouse sandbox's
  # transaction can't hold.
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.ClickHouseCopies
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.Workers.ClickHouseCopiesWorker
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @tables ["test_impact_runs", "test_impact_run_selected", "test_impact_diffs"]

  setup do
    repo = Sandbox.start_owner!(Repo, shared: true)
    ingest = Sandbox.start_owner!(IngestRepo, shared: true, sandbox: false)
    create_legacy_tables()

    on_exit(fn ->
      for table <- @tables, do: IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC")
      Sandbox.stop_owner(ingest)
      Sandbox.stop_owner(repo)
    end)

    %{project: ProjectsFixtures.project_fixture()}
  end

  test "copies the runs and diffs only ClickHouse holds, then drops the tables once every row is copied", %{
    project: project
  } do
    fallback = UUIDv7.generate()
    dirty = UUIDv7.generate()
    held = UUIDv7.generate()

    insert_run(project.id, fallback, outcome: "fallback", reason: "no_baseline")
    # A selected run whose selected tests aren't all in ClickHouse is copied without its decision.
    insert_run(project.id, dirty,
      outcome: "selected",
      baseline_run_ids: [UUIDv7.generate()],
      requested_modules: ["AppTests"],
      selected_count: 2,
      dirty: true,
      dirty_files: [{"Sources/A.swift", "M", "b1"}],
      dirty_head_blobs: ["b0"]
    )

    insert_run(project.id, held, outcome: "fallback", reason: "kept")

    Repo.insert!(%RunRecord{
      id: held,
      project_id: project.id,
      head_sha: "h",
      commit_sha: "c",
      build_system: "xcode",
      outcome: "fallback",
      reason: "postgres",
      inserted_at: DateTime.utc_now()
    })

    files = [{"Sources/A.swift", "modified", "b1", ["App"]}]
    inserted_at = ~N[2026-12-01 10:00:00.123456]
    insert_diff(project.id, "c1", "b1", files, inserted_at)

    assert ClickHouseCopies.copy() == %{runs: 2, diffs: 1}

    copied = Repo.get!(RunRecord, dirty)
    assert copied.outcome == "selected" and copied.dirty and copied.selected_count == 2
    assert copied.dirty_paths == ["Sources/A.swift"] and copied.dirty_blobs == ["b1"]
    assert copied.dirty_head_blobs == ["b0"]
    assert is_nil(copied.decision)
    assert Repo.get!(RunRecord, fallback).reason == "no_baseline"
    # A run PostgreSQL already held keeps its own row.
    assert Repo.get!(RunRecord, held).reason == "postgres"

    diff = Repo.one!(from(d in DiffRecord, where: d.project_id == ^project.id))
    assert {diff.commit_sha, diff.baseline_sha, diff.changed_files_count} == {"c1", "b1", 1}
    assert :erlang.binary_to_term(diff.changed_files) == files
    assert diff.inserted_at == DateTime.from_naive!(inserted_at, "Etc/UTC")

    # A second pass copies nothing twice.
    assert ClickHouseCopies.copy() == %{runs: 0, diffs: 0}

    # A run a server on the release before the move wrote after the copy keeps its table.
    insert_run(project.id, UUIDv7.generate(), outcome: "fallback")
    assert ClickHouseCopies.drop_copied() == ["test_impact_diffs"]
    assert ClickHouseCopies.exists?("test_impact_runs")
    refute ClickHouseCopies.exists?("test_impact_diffs")

    # The last pass copies it, then drops the rest.
    assert :ok = ClickHouseCopiesWorker.perform(%Oban.Job{args: %{"pass" => 3}})
    for table <- @tables, do: refute(ClickHouseCopies.exists?(table))
    assert Repo.aggregate(from(r in RunRecord, where: r.project_id == ^project.id), :count) == 4
  end

  test "copies a selected run's decision numbered in its universe", %{project: project} do
    run_id = UUIDv7.generate()
    baseline = UUIDv7.generate()
    [a, b, c] = Enum.sort(for _ <- 1..3, do: UUIDv7.generate())

    for {id, name} <- [{a, "testA()"}, {b, "testB()"}, {c, "testC()"}] do
      IngestRepo.query!(
        """
        INSERT INTO test_case_runs (id, test_run_id, project_id, test_case_id, module_name, suite_name, name, status,
          inserted_at)
        VALUES (generateUUIDv7(), {r:UUID}, {p:Int64}, {t:UUID}, 'AppTests', 'S', {n:String}, 'success', now64(6))
        """,
        %{r: baseline, p: project.id, t: id, n: name}
      )
    end

    insert_run(project.id, run_id,
      outcome: "selected",
      baseline_run_ids: [baseline],
      requested_modules: ["AppTests"],
      selected_count: 2
    )

    for {test, reason, path} <- [{a, "impacted", "Sources/A.swift"}, {c, "failed_last_run", ""}] do
      IngestRepo.query!(
        """
        INSERT INTO test_impact_run_selected (project_id, test_impact_run_id, test_case_id, module_name, suite_name,
          reason, matched_path, inserted_at)
        VALUES ({p:Int64}, {r:UUID}, {t:UUID}, 'AppTests', 'S', {reason:String}, {path:String}, now64(6))
        """,
        %{p: project.id, r: run_id, t: test, reason: reason, path: path}
      )
    end

    assert ClickHouseCopies.copy().runs == 1

    copied = Repo.get!(RunRecord, run_id)
    assert copied.universe_count == 3

    assert Decision.decode(copied, [a, b, c]) ==
             {:ok, %{a => {:impacted, "Sources/A.swift"}, c => {:failed_last_run, nil}}}
  end

  test "does nothing on a server whose tables are already gone" do
    for table <- @tables, do: IngestRepo.query!("DROP TABLE IF EXISTS #{table} SYNC")

    assert ClickHouseCopies.copy() == %{runs: 0, diffs: 0}
    assert ClickHouseCopies.drop_copied() == []
  end

  defp insert_run(project_id, id, attrs) do
    row =
      Map.merge(
        %{
          id: id,
          project_id: project_id,
          inserted_at: NaiveDateTime.utc_now(),
          head_sha: "h",
          commit_sha: "c",
          baseline_sha: nil,
          baseline_run_ids: [],
          build_system: "xcode",
          outcome: "fallback",
          reason: "",
          requested_modules: [],
          rule_trace: [{"tracked_files", 0, 0, "pass"}],
          dirty: false,
          dirty_files: [],
          dirty_head_blobs: [],
          selected_count: 0
        },
        Map.new(attrs)
      )

    IngestRepo.query!(
      """
      INSERT INTO test_impact_runs (id, project_id, inserted_at, head_sha, commit_sha, baseline_sha, baseline_run_ids,
        build_system, outcome, reason, requested_modules, rule_trace, dirty, dirty_files, dirty_head_blobs, selected_count)
      VALUES ({id:UUID}, {project_id:Int64}, {inserted_at:DateTime64(6)}, {head_sha:String}, {commit_sha:String},
        {baseline_sha:Nullable(String)}, {baseline_run_ids:Array(UUID)}, {build_system:String}, {outcome:String},
        {reason:String}, {requested_modules:Array(String)},
        {rule_trace:Array(Tuple(String, UInt32, UInt32, String))}, {dirty:Bool},
        {dirty_files:Array(Tuple(String, String, String))}, {dirty_head_blobs:Array(String)}, {selected_count:UInt32})
      """,
      row
    )
  end

  defp insert_diff(project_id, commit, baseline, files, inserted_at) do
    IngestRepo.query!(
      """
      INSERT INTO test_impact_diffs (project_id, commit_sha, baseline_sha, changed_files, changed_files_count, inserted_at)
      VALUES ({p:Int64}, {c:String}, {b:String}, {f:Array(Tuple(String, String, String, Array(String)))},
        {n:UInt32}, {at:DateTime64(6)})
      """,
      %{p: project_id, c: commit, b: baseline, f: files, n: length(files), at: inserted_at}
    )
  end

  # The tables as the release before the move left them.
  defp create_legacy_tables do
    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS test_impact_runs (
      id UUID, project_id Int64, inserted_at DateTime64(6), head_sha String, commit_sha String,
      baseline_sha Nullable(String), baseline_run_ids Array(UUID) DEFAULT [], git_branch String DEFAULT '',
      dirty Bool DEFAULT false, strategy LowCardinality(String) DEFAULT 'coverage', build_system LowCardinality(String),
      platform LowCardinality(String) DEFAULT '', build_context Map(LowCardinality(String), String),
      requested_modules Array(LowCardinality(String)) DEFAULT [], skipped_modules Map(LowCardinality(String), UInt32),
      outcome LowCardinality(String), reason LowCardinality(String) DEFAULT '', matched_path String DEFAULT '',
      matched_pattern String DEFAULT '', tracked_files Array(String) DEFAULT [], paths Array(String) DEFAULT [],
      rules_version LowCardinality(String) DEFAULT '',
      rule_trace Array(Tuple(LowCardinality(String), UInt32, UInt32, LowCardinality(String))) DEFAULT [],
      dirty_files Array(Tuple(String, LowCardinality(String), String)) DEFAULT [],
      dirty_head_blobs Array(String) DEFAULT [], baseline_dirty Bool DEFAULT false,
      requested_count UInt32 DEFAULT 0, skipped_count UInt32 DEFAULT 0, selected_count UInt32 DEFAULT 0
    ) ENGINE = MergeTree ORDER BY (project_id, id)
    """)

    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS test_impact_run_selected (
      project_id Int64, test_impact_run_id UUID, test_case_id UUID, module_name LowCardinality(String),
      suite_name String, reason LowCardinality(String), matched_path String, inserted_at DateTime64(6)
    ) ENGINE = ReplacingMergeTree(inserted_at) ORDER BY (project_id, test_impact_run_id, test_case_id)
    """)

    IngestRepo.query!("""
    CREATE TABLE IF NOT EXISTS test_impact_diffs (
      project_id Int64, commit_sha String, baseline_sha String,
      changed_files Array(Tuple(String, LowCardinality(String), String, Array(String))) DEFAULT [],
      changed_files_count UInt32 DEFAULT 0, inserted_at DateTime64(6)
    ) ENGINE = MergeTree ORDER BY (project_id, commit_sha, baseline_sha)
    """)
  end
end
