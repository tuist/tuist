defmodule Tuist.TestImpactAnalysis.StorageTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Shards.TestReport
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Test
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures

  setup do
    %{project: ProjectsFixtures.project_fixture()}
  end

  describe "diffs" do
    test "reads back the changed files it stored", %{project: project} do
      :ok =
        Storage.put_diff(%{
          project_id: project.id,
          commit_sha: "merge",
          baseline_sha: "base",
          changed_files: [
            %{path: "App/Cart.swift", status: "M", blob: "b1", affected_modules: ["AppTests"]},
            %{path: "README.md", status: "D"}
          ],
          changed_files_count: 2
        })

      assert {:ok, diff} = Storage.get_diff(project.id, "merge", "base")
      assert diff.changed_files_count == 2

      assert diff.changed_files == [
               %{path: "App/Cart.swift", status: "M", blob: "b1", affected_modules: ["AppTests"]},
               %{path: "README.md", status: "D", blob: "", affected_modules: []}
             ]

      assert Storage.get_diff(project.id, "merge", "other") == {:error, :not_found}
    end

    test "keeps every file and the diff's total size", %{project: project} do
      files = for index <- 1..5_001, do: %{path: "File#{index}.swift", status: "A", blob: "b#{index}"}

      :ok =
        Storage.put_diff(%{
          project_id: project.id,
          commit_sha: "head",
          baseline_sha: "base",
          changed_files: files,
          changed_files_count: 7_000
        })

      assert {:ok, diff} = Storage.get_diff(project.id, "head", "base")
      assert length(diff.changed_files) == 5_001
      assert diff.changed_files_count == 7_000
    end

    test "a diff stored again under the same key replaces the first", %{project: project} do
      put = fn files ->
        :ok = Storage.put_diff(%{project_id: project.id, commit_sha: "head", baseline_sha: "base", changed_files: files})
      end

      put.([%{path: "A.swift", status: "M", blob: "a1"}])
      put.([%{path: "B.swift", status: "A", blob: "b1"}, %{path: "C.swift", status: "D"}])

      assert {:ok, %{changed_files: [%{path: "B.swift"}, %{path: "C.swift"}], changed_files_count: 2}} =
               Storage.get_diff(project.id, "head", "base")

      assert [%{commit_sha: "head", baseline_sha: "base"}] = Storage.list_diffs(project.id, ["head", "other"])
    end

    test "prune drops the diffs past the files' retention", %{project: project} do
      for sha <- ["old", "new"],
          do: :ok = Storage.put_diff(%{project_id: project.id, commit_sha: sha, baseline_sha: "base", changed_files: []})

      Repo.update_all(from(d in DiffRecord, where: d.commit_sha == "old"),
        set: [inserted_at: DateTime.add(DateTime.utc_now(), -32, :day)]
      )

      assert Storage.prune_diffs(%{files: 31, runs: 365}) == 1
      assert Storage.get_diff(project.id, "old", "base") == {:error, :not_found}
      assert {:ok, _diff} = Storage.get_diff(project.id, "new", "base")
    end
  end

  describe "runs" do
    test "reads back a selected run", %{project: project} do
      {:ok, run} =
        Storage.create_run(%{
          project_id: project.id,
          head_sha: "head",
          commit_sha: "merge",
          baseline_sha: "base",
          git_branch: "feature",
          build_system: "xcode",
          platform: "ios",
          build_context: %{"scheme" => "App", "destination" => String.duplicate("x", 2_000), "secret" => "dropped"},
          requested_modules: ["AppTests"],
          skipped_modules: %{"CoreTests" => 3},
          outcome: "selected",
          rules_version: "1",
          rule_trace: [
            %{rule: "tracked_files", selected: 0, skipped: 0, verdict: "continue"},
            %{rule: "unaffected", selected: 0, skipped: 3, verdict: "done"}
          ],
          requested_count: 4,
          skipped_count: 3,
          selected_count: 1
        })

      assert {:ok, stored} = Storage.get_run(project.id, run.id)
      assert stored.outcome == "selected"
      assert stored.baseline_sha == "base"
      assert stored.platform == "ios"
      assert stored.requested_modules == ["AppTests"]
      assert stored.skipped_modules == %{"CoreTests" => 3}
      assert stored.build_context |> Map.keys() |> Enum.sort() == ["destination", "scheme"]
      assert String.length(stored.build_context["destination"]) == 1_024
      assert [%{rule: "tracked_files"}, %{rule: "unaffected", skipped: 3, verdict: "done"}] = stored.rule_trace
      assert {stored.requested_count, stored.skipped_count, stored.selected_count} == {4, 3, 1}
    end

    test "records a fallback without a baseline", %{project: project} do
      {:ok, run} =
        Storage.create_run(%{
          project_id: project.id,
          head_sha: "head",
          commit_sha: "head",
          build_system: "xcode",
          outcome: "fallback",
          reason: "no_baseline"
        })

      assert {:ok, %{outcome: "fallback", reason: "no_baseline", baseline_sha: nil}} =
               Storage.get_run(project.id, run.id)
    end

    test "rejects a run without its required fields", %{project: project} do
      assert {:error, changeset} = Storage.create_run(%{project_id: project.id, build_system: "xcode"})
      assert %{outcome: _, head_sha: _, commit_sha: _} = errors_on(changeset)
    end

    test "reads a run's checkout, skips and tracked files", %{project: project} do
      {:ok, dirty} =
        Storage.create_run(%{
          project_id: project.id,
          head_sha: "head",
          commit_sha: "head",
          build_system: "xcode",
          outcome: "fallback",
          dirty: true,
          dirty_files: [%{path: "App/Cart.swift", status: "M", blob: "b2", head_blob: "b1", complete: true}],
          tracked_files: ["Package.resolved"],
          skipped_modules: %{"CoreTests" => 3},
          skipped_count: 3
        })

      newer =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          outcome: "fallback",
          tracked_files: ["Podfile.lock"],
          skipped_count: 5,
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), 60)
        )

      assert {:ok, %{dirty: true}} = Storage.get_run(project.id, dirty.id)
      assert Storage.dirty_files(project.id, dirty.id) == [%{path: "App/Cart.swift", status: "M", blob: "b2"}]

      dirty_id = dirty.id

      assert %{^dirty_id => %{complete: true, files: [%{path: "App/Cart.swift", head_blob: "b1"}]}} =
               checkouts = Storage.checkouts(project.id, [dirty.id, newer.id])

      assert map_size(checkouts) == 1

      assert Storage.skips(project.id, [dirty.id, newer.id]) == %{dirty.id => :modules, newer.id => :tests}
      # The newest run's.
      assert Storage.tracked_files(project.id, [dirty.id, newer.id]) == {["Podfile.lock"], []}

      assert project.id |> Storage.get_runs([dirty.id, newer.id]) |> Map.keys() |> Enum.sort() ==
               Enum.sort([dirty.id, newer.id])
    end

    test "prune drops runs past their retention and clears dirty files past theirs", %{project: project} do
      create = fn days_ago ->
        {:ok, run} =
          Storage.create_run(%{
            project_id: project.id,
            head_sha: "head",
            commit_sha: "head",
            build_system: "xcode",
            outcome: "fallback",
            dirty: true,
            dirty_files: [%{path: "App/Cart.swift", status: "M", blob: "b2", head_blob: "b1", complete: true}]
          })

        Repo.update_all(from(r in RunRecord, where: r.id == ^run.id),
          set: [inserted_at: DateTime.add(DateTime.utc_now(), -days_ago, :day)]
        )

        run
      end

      recent = create.(30)
      older = create.(32)
      expired = create.(366)

      assert Storage.prune(%{files: 31, runs: 365}) == 1

      refute Repo.get(RunRecord, expired.id)
      assert [_] = Storage.dirty_files(project.id, recent.id)
      assert Storage.dirty_files(project.id, older.id) == []
      assert {:ok, _} = Storage.get_run(project.id, older.id)
    end

    test "scopes reads to the project", %{project: project} do
      {:ok, run} =
        Storage.create_run(%{
          project_id: project.id,
          head_sha: "head",
          commit_sha: "head",
          build_system: "xcode",
          outcome: "fallback"
        })

      assert Storage.get_run(project.id + 1, run.id) == {:error, :not_found}
    end
  end

  describe "references to an impact run" do
    test "a shard plan stores the impact run it distributes", %{project: project} do
      run_id = Ecto.UUID.generate()
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, test_impact_run_id: run_id)

      assert {:ok, %{test_impact_run_id: ^run_id}} = Tuist.Shards.get_shard_plan(plan.id)
    end

    test "a test run stores the impact run of its invocation", %{project: project} do
      run_id = Ecto.UUID.generate()
      {:ok, test} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: run_id)

      assert {:ok, %{test_impact_run_id: ^run_id}} = Tests.get_test(test.id)
    end

    test "a sharded run's reports merge the impact run into the run summary", %{project: project} do
      run_id = Ecto.UUID.generate()
      id = Ecto.UUID.generate()
      ran_at = NaiveDateTime.utc_now()

      IngestRepo.insert_all(TestReport, [
        %{
          id: id,
          project_id: project.id,
          status: "success",
          build_system: "xcode",
          ran_at: ran_at,
          inserted_at: ran_at,
          execution_started_at: ran_at,
          shard_index: 0,
          shard_count: 1,
          report_phase: 2,
          reporting_version: 1,
          test_impact_run_id: run_id
        }
      ])

      assert %{test_impact_run_id: ^run_id} =
               IngestRepo.one(from(t in Test.query(), where: t.project_id == ^project.id and t.id == ^id))
    end
  end

  # The test configuration splits parameters every 2,000 bytes, so these lists
  # travel as several parameters, as a large project's paths and blobs do.
  describe "array parameters" do
    test "a list past the parameter size reaches ClickHouse whole and in order" do
      values = for i <- 1..200, do: {"server/lib/tuist/file_#{i}.ex", "blob#{i}"}
      {sql, params} = Storage.array_param("head", "Array(Tuple(String, String))", values)

      assert map_size(params) > 1

      assert %{rows: rows} = Storage.query!("SELECT t.1, t.2 FROM (SELECT arrayJoin(#{sql}) AS t)", params)
      assert rows == Enum.map(values, &Tuple.to_list/1)
    end

    test "a joined list past the parameter size reaches ClickHouse whole and in order" do
      values = for i <- 1..200, do: "2026-11-30:#{i}:#{rem(i, 3)}"
      {sql, params} = Storage.joined_param("sets", values)

      assert map_size(params) > 1
      assert %{rows: rows} = Storage.query!("SELECT arrayJoin(#{sql})", params)
      assert rows == Enum.map(values, &[&1])
    end

    test "an empty list binds an empty array" do
      {sql, params} = Storage.array_param("ids", "Array(UUID)", [])
      assert %{rows: [[0]]} = Storage.query!("SELECT length(#{sql})", params)

      {sql, params} = Storage.joined_param("sets", [])
      assert %{rows: [[0]]} = Storage.query!("SELECT length(#{sql})", params)
    end
  end
end
