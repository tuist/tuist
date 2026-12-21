defmodule Tuist.TestImpactAnalysis.TestEvidenceTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.GitHistory
  alias Tuist.TestImpactAnalysis.PendingFailure
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.Tests.Coverage.Reported
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @sources ~w(Sources/Math.swift Sources/Sub.swift)

  # c1 ran MathTests with Sources/Math.swift at blob "a"; c2 changed it to
  # "b" and ran them again, so c2's checkpoint is the baseline. A checkout on
  # top of c2 that reverts Sources/Math.swift to "a" changes it against the
  # baseline, yet testAdd() already passed over exactly those bytes at c1.
  # c2 also added testAbs() over Sources/Sub.swift, which numbers the two
  # checkpoints' tests differently.
  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("c1", [], 0),
      CoverageFixtures.commit("c2", ["c1"], 1),
      CoverageFixtures.commit("c3", ["c2"], 2),
      CoverageFixtures.commit("c4", ["c3"], 3),
      CoverageFixtures.commit("c5", ["c4"], 4)
    ])

    listing(account, "c1", "a", "lock-1")
    listing(account, "c2", "b", "lock-1")

    run(project, account, "c1", "a")
    run(project, account, "c2", "b", "success", abs: true)

    %{project: project, account: account}
  end

  # Two replicas: the first answers each cross-replica comparison with what
  # this server holds, the second with `second.(inner_sql, rows)`.
  defp two_replicas(second) do
    Mimic.stub(Tuist.ClickHouse.Inserts, :replicas, fn -> 2 end)

    Mimic.stub(Tuist.IngestRepo, :query!, fn sql, params, opts ->
      # `Inserts.on_every_replica/1` reads the replica count within its module, unstubbed.
      case Regex.run(~r/\ASELECT toUInt32\(0\), \* FROM \((.*)\)\z/s, sql) do
        [_, inner] ->
          %{rows: rows} = result = Mimic.call_original(Tuist.IngestRepo, :query!, [inner, params, opts])
          %{result | rows: Enum.map(rows, &[1 | &1]) ++ Enum.map(second.(inner, rows), &[2 | &1])}

        nil ->
          Mimic.call_original(Tuist.IngestRepo, :query!, [sql, params, opts])
      end
    end)
  end

  defp listing(account, sha, math_blob, lock_blob) do
    GitHistory.record_listing(
      CoverageFixtures.repository_id(account),
      sha,
      [
        %{path: "Sources/Math.swift", git_blob_id: math_blob, mode: 0o100644},
        %{path: "Sources/Sub.swift", git_blob_id: "blob-Sources/Sub.swift", mode: 0o100644},
        %{path: "Package.resolved", git_blob_id: lock_blob, mode: 0o100644}
      ],
      files_count: 3,
      truncated: false
    )

    CoverageFixtures.write_file_changes(CoverageFixtures.repository_id(account), sha)
  end

  defp run(project, account, sha, math_blob, add_status \\ "success", opts \\ []) do
    abs? = Keyword.get(opts, :abs, false)
    add_files = Keyword.get(opts, :add_files, [0])
    previews? = Keyword.get(opts, :previews, false)

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        CoverageFixtures.file("Sources/Math.swift", [1], git_blob_id: math_blob),
        CoverageFixtures.file("Sources/Sub.swift", [1])
      ],
      %{
        git_commit_sha: sha,
        status: if(add_status == "success", do: "success", else: "failure"),
        test_modules: [
          %{
            name: "AppTests",
            status: add_status,
            duration: 1,
            test_cases:
              [
                %{name: "testAdd()", test_suite_name: "MathTests", status: add_status, duration: 50},
                %{name: "testSub()", test_suite_name: "MathTests", status: "success", duration: 50}
              ] ++
                if(abs?,
                  do: [%{name: "testAbs()", test_suite_name: "MathTests", status: "success", duration: 50}],
                  else: []
                ) ++ if(previews?, do: preview_cases(), else: [])
          }
        ],
        coverage_evidence: %{
          paths: @sources,
          scopes:
            [
              %{
                kind: "test",
                module: "AppTests",
                suite: "MathTests",
                name: "testAdd()",
                files: add_files,
                lines: [[1, 1]]
              },
              %{kind: "test", module: "AppTests", suite: "MathTests", name: "testSub()", files: [1], lines: [[1, 1]]}
            ] ++
              if(abs?,
                do: [
                  %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAbs()", files: [1], lines: [[1, 1]]}
                ],
                else: []
              ) ++ if(previews?, do: preview_scopes(), else: [])
        }
      }
    )
  end

  # Tests that executed no repository file, as a dependency's SwiftUI
  # previews do: in PreviewTests, one the client marked `external`, one it
  # sent an empty scope for without the mark, and one it sent nothing for;
  # in SetupTests, a marked one whose suite's setup ran Sources/Math.swift.
  defp preview_cases do
    [
      %{name: "testExternal()", test_suite_name: "PreviewTests", status: "success", duration: 50},
      %{name: "testUnmarked()", test_suite_name: "PreviewTests", status: "success", duration: 50},
      %{name: "testUnobserved()", test_suite_name: "PreviewTests", status: "success", duration: 50},
      %{name: "testExternalSetup()", test_suite_name: "SetupTests", status: "success", duration: 50}
    ]
  end

  defp preview_scopes do
    [
      %{kind: "test", module: "AppTests", suite: "PreviewTests", name: "testExternal()", files: [], evidence: "external"},
      %{kind: "test", module: "AppTests", suite: "PreviewTests", name: "testUnmarked()", files: []},
      %{kind: "suite", module: "AppTests", suite: "SetupTests", name: "", files: [0], lines: [[1, 1]]},
      %{
        kind: "test",
        module: "AppTests",
        suite: "SetupTests",
        name: "testExternalSetup()",
        files: [],
        evidence: "external"
      }
    ]
  end

  # The tests a request at `head` on the c2 baseline runs, when its checkout
  # has Sources/Math.swift at `math_blob`.
  defp selected(project, head, math_blob, xcode \\ %{scheme: "App"}) do
    {:ok, %{skipped_tests: skipped}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: head,
        baseline_sha: "c2",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [%{path: "Sources/Math.swift", status: "M", blob: math_blob, affected_modules: ["AppTests"]}],
        xcode: xcode
      })

    # A module none of whose tests runs is skipped whole, as `%{module}`.
    if %{module: "AppTests"} in skipped do
      []
    else
      names = Enum.map(skipped, &Map.get(&1, :name))
      for name <- ["testAdd()", "testSub()"], name not in names, do: name
    end
  end

  test "skips a test whose files are byte-identical to a run that passed it at another commit", %{project: project} do
    assert selected(project, "c3", "a") == []
  end

  test "selects a test whose files match no version", %{project: project} do
    assert selected(project, "c3", "z") == ["testAdd()"]
  end

  # A run from a dirty checkout records evidence under its working tree's
  # blobs, so a later checkout with the same uncommitted content (or that
  # content committed) skips what it passed.
  # A run at c2 whose checkout had `math_blob` for Sources/Math.swift; a
  # current client sends its whole uncommitted list (`uncommitted_files`), an
  # older one only the changed files.
  defp dirty_run(project, account, math_blob, opts \\ []) do
    math = %{path: "Sources/Math.swift", status: "M", blob: math_blob}

    request =
      if Keyword.get(opts, :older_client, false),
        do: %{},
        else: %{uncommitted_files: [Map.put(math, :head_blob, "b")]}

    {:ok, %{run: impact_run}} =
      Runs.create(
        project,
        Map.merge(
          %{
            build_system: "xcode",
            head_sha: "c2",
            baseline_sha: "c2",
            git_branch: "feature",
            dirty: true,
            modules: [%{name: "AppTests", skipped: false}],
            changed_files: [Map.merge(math, %{affected_modules: ["AppTests"], dirty: true})],
            xcode: %{scheme: "App"}
          },
          request
        )
      )

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        CoverageFixtures.file("Sources/Math.swift", [1], git_blob_id: math_blob),
        CoverageFixtures.file("Sources/Sub.swift", [1])
      ],
      %{
        git_commit_sha: "c2",
        git_dirty: true,
        test_impact_run_id: impact_run.id,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases: [%{name: "testAdd()", test_suite_name: "MathTests", status: "success", duration: 50}]
          }
        ],
        coverage_evidence: %{
          paths: @sources,
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 1]]}
          ]
        }
      }
    )
  end

  test "skips a test a dirty checkout's run passed over the same working-tree blobs", %{
    project: project,
    account: account
  } do
    dirty_run(project, account, "w")

    assert selected(project, "c3", "w") == []
    # Another commit, since a commit's diff from the baseline is stored once.
    assert selected(project, "c4", "z") == ["testAdd()"]
  end

  test "an older client's dirty run, whose tracked files aren't known, confirms nothing", %{
    project: project,
    account: account
  } do
    dirty_run(project, account, "w", older_client: true)

    assert selected(project, "c3", "w") == ["testAdd()"]
  end

  test "a newer failure over the same files selects the test, and one pass recovers it",
       %{project: project, account: account} do
    listing(account, "c3", "a", "lock-1")
    run(project, account, "c3", "a", "failure")
    assert selected(project, "c4", "a") == ["testAdd()"]

    listing(account, "c4", "a", "lock-1")
    run(project, account, "c4", "a")
    assert selected(project, "c5", "a") == []
  end

  test "a failure over other files selects the test although an older version matches, and one pass recovers it",
       %{project: project, account: account} do
    # testAdd() fails at c3 before reaching Sources/Math.swift, so the
    # failing run's file set is one no version holds, while c1's version
    # still matches a checkout with Sources/Math.swift at "a".
    listing(account, "c3", "a", "lock-1")
    run(project, account, "c3", "a", "failure", add_files: [1])
    assert selected(project, "c4", "a") == ["testAdd()"]

    listing(account, "c4", "a", "lock-1")
    run(project, account, "c4", "a")
    assert selected(project, "c5", "a") == []
  end

  test "a request without a scheme matches the evidence of its baseline's scheme", %{project: project} do
    assert selected(project, "c3", "a", %{}) == []
  end

  test "keeps only a test's newest versions with their confirmations, and every file set until it expires" do
    # With a cap of n, testAdd() passes at c1 over Math.swift and Sub.swift,
    # a file set only that version uses, then at c2..c(n+3) over n+2 blobs of
    # Math.swift alone: n+3 versions, of which c1's, c2's and c3's go. c1's
    # file set stays: a commit's carry plan may still name it.
    kept = TestEvidence.versions_per_test()
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    shas = for i <- 1..(kept + 5), do: "c#{i}"

    CoverageFixtures.seed_history(
      account,
      shas
      |> Enum.with_index()
      |> Enum.map(fn {sha, i} -> CoverageFixtures.commit(sha, Enum.slice(shas, i - 1, min(i, 1)), i) end)
    )

    for {sha, i} <- Enum.with_index(shas, 1), i <= kept + 3 do
      listing(account, sha, "b#{i}", "lock-1")
      run(project, account, sha, "b#{i}", "success", if(i == 1, do: [add_files: [0, 1], abs: true], else: [abs: true]))
    end

    selected = fn head, blob ->
      {:ok, %{skipped_tests: skipped}} =
        Runs.create(project, %{
          build_system: "xcode",
          head_sha: head,
          baseline_sha: "c#{kept + 3}",
          git_branch: "feature",
          modules: [%{name: "AppTests", skipped: false}],
          changed_files: [%{path: "Sources/Math.swift", status: "M", blob: blob, affected_modules: ["AppTests"]}],
          xcode: %{scheme: "App"}
        })

      "testAdd()" not in Enum.map(skipped, &Map.get(&1, :name)) and %{module: "AppTests"} not in skipped
    end

    assert selected.("c#{kept + 4}", "b3")
    refute selected.("c#{kept + 5}", "b4")

    %{rows: [[versions, orphaned, filesets]]} =
      Tuist.IngestRepo.query!(
        """
        WITH add_ids AS (SELECT DISTINCT test_case_id FROM test_case_runs WHERE project_id = {p:Int64} AND name = 'testAdd()')
        SELECT
          (SELECT count() FROM test_evidence_versions FINAL WHERE project_id = {p:Int64} AND test_case_id IN add_ids),
          (SELECT count() FROM test_evidence_confirmations FINAL WHERE project_id = {p:Int64} AND test_case_id IN add_ids
             AND (fileset_id, state_digest) NOT IN
               (SELECT fileset_id, state_digest FROM test_evidence_versions WHERE project_id = {p:Int64})),
          (SELECT count() FROM test_evidence_filesets FINAL WHERE project_id = {p:Int64} AND length(paths) = 2)
        """,
        %{p: project.id}
      )

    assert {versions, orphaned, filesets} == {kept, 0, 1}
  end

  test "a failure not every replica holds yet selects the test until they do", %{project: project, account: account} do
    listing(account, "c3", "a", "lock-1")

    # The second replica doesn't hold c3's failed confirmations yet.
    two_replicas(fn sql, rows ->
      if String.contains?(sql, "test_evidence_confirmations"), do: [[0]], else: rows
    end)

    run(project, account, "c3", "a", "failure")
    assert [%{confirmed_at: nil, failed_test_case_ids: [_]}] = Tuist.Repo.all(PendingFailure)

    # A reader on that replica finds only c1's passing confirmation.
    Tuist.IngestRepo.query!(
      "DELETE FROM test_evidence_confirmations WHERE project_id = {p:Int64} AND status = 'failed'",
      %{p: project.id}
    )

    assert selected(project, "c4", "a") == ["testAdd()"]
  end

  test "a failure every replica holds is confirmed, and decisions read it from the evidence",
       %{project: project, account: account} do
    listing(account, "c3", "a", "lock-1")
    two_replicas(fn _sql, rows -> rows end)

    run(project, account, "c3", "a", "failure")
    assert [%{confirmed_at: %DateTime{}}] = Tuist.Repo.all(PendingFailure)
    assert selected(project, "c4", "a") == ["testAdd()"]
  end

  test "writes a run split into parts with each test's whole file set" do
    # Two suites of 11 tests, three evidence rows each, written in parts of
    # 20 rows (config/test.exs): MathTests and MathTestsLong, whose key sorts
    # right after MathTests' tests'. Each test keeps its own two sources and
    # its suite's test file, never the other suite's.
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    CoverageFixtures.seed_history(account, [CoverageFixtures.commit("p1", [], 0)])
    suites = ~w(MathTests MathTestsLong)
    paths = for(i <- 0..21, do: "Sources/F#{i}.swift") ++ Enum.map(suites, &"Tests/#{&1}.swift")

    tests =
      for {suite, s} <- Enum.with_index(suites), i <- 0..10 do
        %{suite: suite, name: "test#{i}()", files: [s * 11 + i, rem(s * 11 + i + 1, 22), 22 + s]}
      end

    CoverageFixtures.run_with_coverage(
      project,
      account,
      Enum.map(paths, &CoverageFixtures.file(&1, [1], is_test: String.starts_with?(&1, "Tests/"))),
      %{
        git_commit_sha: "p1",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases: Enum.map(tests, &%{name: &1.name, test_suite_name: &1.suite, status: "success", duration: 1})
          }
        ],
        coverage_evidence: %{
          paths: paths,
          scopes:
            Enum.map(
              tests,
              &%{kind: "test", module: "AppTests", suite: &1.suite, name: &1.name, files: &1.files, lines: [[1, 1]]}
            )
        }
      }
    )

    %{rows: rows} =
      Tuist.IngestRepo.query!(
        """
        SELECT r.suite_name, r.name, f.paths
        FROM test_evidence_versions AS v
        INNER JOIN (SELECT DISTINCT test_case_id, suite_name, name FROM test_case_runs WHERE project_id = {p:Int64}) AS r
          ON r.test_case_id = v.test_case_id
        INNER JOIN test_evidence_filesets AS f ON f.project_id = v.project_id AND f.fileset_id = v.fileset_id
        WHERE v.project_id = {p:Int64}
        """,
        %{p: project.id}
      )

    assert Enum.sort(rows) ==
             tests
             |> Enum.map(&[&1.suite, &1.name, &1.files |> Enum.map(fn file -> Enum.at(paths, file) end) |> Enum.sort()])
             |> Enum.sort()
  end

  test "builds no versions from a report whose evidence insert failed after storing rows" do
    # The insert's connection closes once the server has written the rows,
    # as a request that times out does, so the rows exist but ingestion
    # recorded no test with evidence of its own.
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    CoverageFixtures.seed_history(account, [CoverageFixtures.commit("p1", [], 0)])
    inserts = :counters.new(1, [])

    stub(Tuist.IngestRepo, :query!, fn sql, params, opts ->
      if is_binary(sql) and sql =~ "INSERT INTO coverage_files" do
        :counters.add(inserts, 1, 1)
        if :counters.get(inserts, 1) == 1, do: call_original(Tuist.IngestRepo, :query!, [sql, params, opts])
        raise DBConnection.ConnectionError, "socket closed"
      else
        call_original(Tuist.IngestRepo, :query!, [sql, params, opts])
      end
    end)

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [CoverageFixtures.file("Sources/Math.swift", [1])],
      %{
        git_commit_sha: "p1",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases: [%{name: "testAdd()", test_suite_name: "MathTests", status: "success", duration: 1}]
          }
        ],
        coverage_evidence: %{
          paths: ["Sources/Math.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 1]]}
          ]
        }
      }
    )

    count = fn table ->
      %{rows: [[count]]} =
        Tuist.IngestRepo.query!("SELECT count() FROM #{table} WHERE project_id = {p:Int64}", %{p: project.id})

      count
    end

    assert count.("coverage_files") > 0
    assert count.("test_evidence_versions") == 0
  end

  test "carries a test skipped this way from the checkpoint of the run that confirmed it",
       %{project: project, account: account} do
    listing(account, "c3", "a", "lock-1")

    # Sub.swift changed too, so testSub() and testAbs() run and testAdd() is
    # skipped on its evidence from c1, where it's test 0, not 1 as at c2.
    {:ok, %{run: impact_run, skipped_tests: skipped}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "c3",
        baseline_sha: "c2",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [
          %{path: "Sources/Math.swift", status: "M", blob: "a", affected_modules: ["AppTests"]},
          %{path: "Sources/Sub.swift", status: "M", blob: "s2", affected_modules: ["AppTests"]}
        ],
        xcode: %{scheme: "App"}
      })

    assert skipped == [%{module: "AppTests", suite: "MathTests", name: "testAdd()"}]

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        CoverageFixtures.file("Sources/Math.swift", [0], git_blob_id: "a"),
        CoverageFixtures.file("Sources/Sub.swift", [1], git_blob_id: "s2")
      ],
      %{
        git_commit_sha: "c3",
        partial: true,
        test_impact_run_id: impact_run.id,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases: [
              %{name: "testSub()", test_suite_name: "MathTests", status: "success", duration: 50},
              %{name: "testAbs()", test_suite_name: "MathTests", status: "success", duration: 50}
            ]
          }
        ]
      }
    )

    assert %{kind: "reported", covered_lines: 2, carried_tests_count: 1, carried_from: ["c1"]} =
             Reported.compute(project, "c3")
  end

  test "newer confirmations at commits with other tracked files don't hide a valid older one",
       %{project: project, account: account} do
    # Three branches off c2 bump Package.resolved and pass testAdd() over
    # Sources/Math.swift at "a", as c1 did: each is a newer confirmation of
    # c1's version, at a commit whose tracked files aren't the baseline's.
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("d1", ["c2"], 10),
      CoverageFixtures.commit("d2", ["c2"], 11),
      CoverageFixtures.commit("d3", ["c2"], 12)
    ])

    for sha <- ~w(d1 d2 d3) do
      listing(account, sha, "a", "lock-2")
      run(project, account, sha, "a")
    end

    assert selected(project, "c3", "a") == []
  end

  test "ignores evidence from a commit whose tracked files differ from the baseline's" do
    # The same history in a fresh account, with Package.resolved changed at c2.
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("c1", [], 0),
      CoverageFixtures.commit("c2", ["c1"], 1),
      CoverageFixtures.commit("c3", ["c2"], 2)
    ])

    listing(account, "c1", "a", "lock-1")
    listing(account, "c2", "b", "lock-2")
    run(project, account, "c1", "a")
    run(project, account, "c2", "b", "success", abs: true)

    assert selected(project, "c3", "a") == ["testAdd()"]
  end

  test "a test that executed no repository file is skipped on its empty evidence and carried, unlike unmarked or unobserved ones",
       %{project: project, account: account} do
    baseline = run(project, account, "c2", "b", "success", abs: true, previews: true)

    %{rows: states} =
      Tuist.IngestRepo.query!(
        "SELECT name, toString(coverage_evidence) FROM test_case_runs WHERE project_id = {p:Int64} AND test_run_id = {r:UUID}",
        %{p: project.id, r: baseline.id}
      )

    assert Map.new(states, &List.to_tuple/1) == %{
             "testAdd()" => "own",
             "testSub()" => "own",
             "testAbs()" => "own",
             "testExternal()" => "external",
             "testUnmarked()" => "none",
             "testUnobserved()" => "none",
             "testExternalSetup()" => "external"
           }

    # Sources/Math.swift changes to bytes no run executed: testAdd() and the
    # test whose suite's setup ran it are impacted; the tests nothing vouches
    # for run; the test that executed no repository file doesn't.
    listing(account, "c3", "z", "lock-1")

    {:ok, %{run: impact_run, skipped_tests: skipped}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "c3",
        baseline_sha: "c2",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [%{path: "Sources/Math.swift", status: "M", blob: "z", affected_modules: ["AppTests"]}],
        xcode: %{scheme: "App"}
      })

    assert skipped |> Enum.map(& &1.name) |> Enum.sort() == ["testAbs()", "testExternal()", "testSub()"]

    %{tests: decided} = Tuist.TestImpactAnalysis.Decision.stored(project.id, impact_run.id)
    selected = for %{decision: :selected} = test <- decided, into: %{}, do: {test.name, to_string(test.reason)}

    assert Map.take(selected, ~w[testAdd() testExternalSetup() testUnmarked() testUnobserved()]) == %{
             "testAdd()" => "impacted",
             "testExternalSetup()" => "impacted",
             "testUnmarked()" => "no_evidence",
             "testUnobserved()" => "no_evidence"
           }

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        CoverageFixtures.file("Sources/Math.swift", [1], git_blob_id: "z"),
        CoverageFixtures.file("Sources/Sub.swift", [0])
      ],
      %{
        git_commit_sha: "c3",
        partial: true,
        test_impact_run_id: impact_run.id,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases:
              for name <- ~w[testAdd() testUnmarked() testUnobserved()] do
                %{
                  name: name,
                  test_suite_name: if(name == "testAdd()", do: "MathTests", else: "PreviewTests"),
                  status: "success",
                  duration: 50
                }
              end ++
                [%{name: "testExternalSetup()", test_suite_name: "SetupTests", status: "success", duration: 50}]
          }
        ]
      }
    )

    # testSub() and testAbs() carry their lines of Sources/Sub.swift, and
    # testExternal() its empty evidence: none of the three is a gap.
    assert %{carried_tests_count: 3, gap_reasons: 0} = Reported.compute(project, "c3")
  end
end
