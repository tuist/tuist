defmodule Tuist.Tests.Coverage.ReportedTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.IngestRepo
  alias Tuist.KeyValueStore
  alias Tuist.TestImpactAnalysis.Carry
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.Tests
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.GapReasons
  alias Tuist.Tests.Coverage.History
  alias Tuist.Tests.Coverage.Instrumentation
  alias Tuist.Tests.Coverage.Patch
  alias Tuist.Tests.Coverage.Reported
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.TestModuleRun
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id, default_branch: "main")

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("base", [], 0),
      CoverageFixtures.commit("head", ["base"], 1)
    ])

    # The carry rules are exercised without tracked files, whose default globs
    # need both commits' listings; the tests about tracked files use them.
    stub(GitHistory, :settings, fn project ->
      GitHistory |> call_original(:settings, [project]) |> Map.put(:tracked_file_globs, [])
    end)

    %{account: account, project: project}
  end

  test "unsigned runs are not proof that an unmeasured pipeline executed", %{project: project, account: account} do
    CoverageFixtures.run_with_coverage(project, account, [], %{
      git_commit_sha: "head",
      submission_auth: "network_trusted",
      account_id: 0,
      xcode_coverage: nil,
      recompute: false,
      build_system: "bazel"
    })

    assert Reported.compute(project, "head") == nil
    assert Reported.repository_id(project.id, "head") == nil
    assert Reported.build_system(project.id, "head") == ""
  end

  test "unsigned outcomes cannot enqueue recomputation or change carried coverage", %{project: project, account: account} do
    base_run(project, account)
    head_run(project, account, head_files())
    before = Reported.compute(project, "head")
    before_commit = Commits.summary(project.id, "head")
    assert before
    assert before.carried_tests_count > 0
    reject(Commits, :enqueue_recompute, 1)

    CoverageFixtures.run_with_coverage(project, account, [], %{
      git_commit_sha: "head",
      submission_auth: "network_trusted",
      account_id: 0,
      xcode_coverage: nil,
      recompute: false,
      build_system: "bazel",
      test_modules: modules([test_case("testTrim()", "TextTests", "failure")])
    })

    assert Reported.compute(project, "head") == before
    assert Commits.summary(project.id, "head") == before_commit
    assert Reported.build_system(project.id, "head") == "xcode"
  end

  defp track_default_files, do: stub(GitHistory, :settings, &call_original(GitHistory, :settings, [&1]))

  defp file(path, counts, opts \\ []), do: CoverageFixtures.file(path, counts, opts)

  # Stores the listing, replacing one stored before, and runs the file
  # changes' write it queues.
  defp record_listing(repository_id, sha, files, opts) do
    CoverageFixtures.forget_listing(repository_id, sha)
    GitHistory.record_listing(repository_id, sha, files, opts)
    CoverageFixtures.write_file_changes(repository_id, sha)
  end

  defp test_case(name, suite, status \\ "success"), do: %{name: name, test_suite_name: suite, status: status, duration: 1}

  defp modules(cases), do: [%{name: "AppTests", status: "success", duration: 1, test_cases: cases}]

  # The full run at the base: both tests ran, each with the lines it covered.
  defp base_run(project, account, opts \\ []) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        file("Sources/Math.swift", [1, 1, 0]),
        file("Sources/Text.swift", [1, 1, 1, 0], Keyword.take(opts, [:git_blob_id])),
        file("Tests/AppTests.swift", [1, 1], [is_test: true] ++ Keyword.take(opts, [:targets]))
      ],
      Map.merge(
        %{
          platform: Keyword.get(opts, :platform),
          git_commit_sha: Keyword.get(opts, :sha, "base"),
          scheme: Keyword.get(opts, :scheme, "App"),
          build_system: Keyword.get(opts, :build_system, "xcode"),
          test_modules:
            modules([
              test_case("testAdd()", "MathTests"),
              test_case("testTrim()", "TextTests", Keyword.get(opts, :trim_status, "success"))
            ]),
          coverage_evidence: %{
            paths: ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"],
            scopes: [
              %{
                kind: "test",
                module: "AppTests",
                suite: "MathTests",
                name: "testAdd()",
                files: [0, 2],
                lines: [[1, 2], [1, 1]]
              },
              %{
                kind: "test",
                module: "AppTests",
                suite: "TextTests",
                name: "testTrim()",
                files: [1, 2],
                lines: [Keyword.get(opts, :trim_lines, [1, 2]), [2, 2]]
              },
              %{kind: "suite", module: "AppTests", suite: "TextTests", name: "", files: [1], lines: [[3, 3]]}
            ]
          }
        },
        Map.new(Keyword.take(opts, [:ran_at, :status, :git_dirty, :test_impact_run_id]))
      )
    )
  end

  # The selective run at the head: only `testAdd()` ran, and Text.swift is
  # reported with nothing covered.
  defp head_run(project, account, files, attrs \\ %{}) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      files,
      Map.merge(
        %{
          git_commit_sha: "head",
          partial: true,
          test_modules: modules([test_case("testAdd()", "MathTests")]),
          skip_test_identifiers: ["AppTests/TextTests/testTrim()"]
        },
        attrs
      )
    )
  end

  defp reasons(%{gap_reasons: mask}), do: GapReasons.decode(mask)

  # What the evidence retention does to the runs' `test`, `suite` and
  # `target` rows; their `run` scope stays.
  defp expire_evidence(project) do
    IngestRepo.query!(
      "ALTER TABLE coverage_files DELETE WHERE project_id = {project_id:Int64} AND scope_kind != 'run' " <>
        "SETTINGS mutations_sync = 2",
      %{project_id: project.id}
    )
  end

  # Once the listed commits' file changes are written the listings are read
  # from them, and the answer must not change.
  defp assert_same_from_file_changes(project) do
    listed = Reported.compute(project, "head")
    Oban.drain_queue(queue: :coverage_deltas, with_recursion: true, with_safety: false)

    assert Tuist.Repo.exists?(from(l in Tuist.GitHistory.CommitListing, where: not is_nil(l.changes_ref_id)))
    assert Reported.compute(project, "head") == listed
  end

  # A skipped test without evidence of its own: what the base's run collected
  # tells why.
  defp missing_evidence_runs(project, account, status, opts \\ []) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Sources/Text.swift", [1, 1, 1, 0])],
      Map.merge(
        %{
          git_commit_sha: "base",
          test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")]),
          coverage_evidence:
            Map.merge(
              %{
                paths: ["Sources/Math.swift", "Sources/Text.swift"],
                scopes:
                  if(Keyword.get(opts, :test_scope, true),
                    do: [
                      %{
                        kind: "test",
                        module: "AppTests",
                        suite: "MathTests",
                        name: "testAdd()",
                        files: [0],
                        lines: [[1, 2]]
                      }
                    ],
                    else: []
                  ),
                overlapped_tests: Keyword.get(opts, :overlapped_tests, [])
              },
              if(status, do: %{status: status}, else: %{})
            )
        },
        Map.new(Keyword.take(opts, [:ran_at]))
      )
    )

    head_run(project, account, head_files())
    Reported.compute(project, "head")
  end

  test "tells why a skipped test without evidence of its own is a gap", %{project: project, account: account} do
    assert %{kind: "partial", carried_tests_count: 0} = reported = missing_evidence_runs(project, account, nil)
    assert reasons(reported) == [:collection_off]
  end

  test "a target that recorded nothing where evidence was collected doesn't link the package", %{
    project: project,
    account: account
  } do
    assert reasons(missing_evidence_runs(project, account, "collected", test_scope: false)) == [:not_linked]
    assert [%{coverage_evidence_status: "collected"}] = Commits.runs(project.id, "base")
  end

  test "a test whose target recorded only overlapping tests has no attribution because of the overlap", %{
    project: project,
    account: account
  } do
    overlapped = [%{module: "AppTests", suite: "TextTests", name: "testTrim()"}]

    assert reasons(missing_evidence_runs(project, account, "collected", test_scope: false, overlapped_tests: overlapped)) ==
             [:overlapped]
  end

  test "a test of a target that recorded evidence has no attribution of its own", %{project: project, account: account} do
    assert reasons(missing_evidence_runs(project, account, "collected")) == [:no_evidence]
  end

  test "a test recorded only as overlapping another has no attribution because of the overlap", %{
    project: project,
    account: account
  } do
    overlapped = [%{module: "AppTests", suite: "TextTests", name: "testTrim()"}]

    assert reasons(missing_evidence_runs(project, account, "collected", overlapped_tests: overlapped)) ==
             [:overlapped]
  end

  test "evidence collected past the file retention has expired", %{project: project, account: account} do
    ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -100 * 86_400, :second)

    assert reasons(missing_evidence_runs(project, account, "collected", ran_at: ran_at)) == [:evidence_expired]
  end

  defp head_files(text_opts \\ []) do
    [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Sources/Text.swift", [0, 0, 0, 0], text_opts),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ]
  end

  test "carries a skipped test's lines, and its suite's, when every file it ran is unchanged", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    head_run(project, account, head_files())
    # Carry reads the base's snapshot, not its runs' evidence, which expires first.
    expire_evidence(project)

    assert project |> Reported.compute("head") |> Map.drop([:files, :carry]) == %{
             kind: "reported",
             covered_lines: 5,
             executable_lines: 7,
             skipped_tests_count: 1,
             carried_tests_count: 1,
             gap_files_count: 0,
             gap_reasons: 0,
             carried_from: ["base"]
           }

    assert %{kind: "measured", covered_lines: 5, executable_lines: 7, skipped_tests_count: 0} =
             Reported.compute(project, "base")
  end

  test "carries a skipped test's lines for runs without a scheme, as Mix's are", %{
    project: project,
    account: account
  } do
    project = project |> Ecto.Changeset.change(build_system: :mix) |> Tuist.Repo.update!()
    base_run(project, account, scheme: nil, build_system: "mix")

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      scheme: nil,
      build_system: "mix",
      partial: true,
      test_modules: modules([test_case("testAdd()", "MathTests")]),
      skip_test_identifiers: ["AppTests/TextTests/testTrim()"]
    })

    expire_evidence(project)

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1, carried_from: ["base"]} =
             Reported.compute(project, "head")
  end

  test "carries a skipped test's lines from the nearest ancestor run that holds its evidence", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("root", [], -1),
      CoverageFixtures.commit("base", ["root"], 0)
    ])

    base_run(project, account, sha: "root", trim_lines: [1, 2, 4])
    base_run(project, account)
    head_run(project, account, head_files())

    # The root's evidence would cover a fourth line of Text.swift.
    assert %{kind: "reported", covered_lines: 5, carried_tests_count: 1, carried_from: ["base"]} =
             Reported.compute(project, "head")
  end

  test "a scheme whose runs took targets from the binary cache, none of them from sources, is partial", %{
    project: project,
    account: account
  } do
    head = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})
    binary_cache(project, head, ["Core"])

    assert %{kind: "partial", covered_lines: 2, executable_lines: 7} = reported = Reported.compute(project, "head")
    # No ancestor measured the scheme, so what the run didn't build is unknown too.
    assert reasons(reported) == [:unbuilt_file_unknown, :uninstrumented_code]
  end

  test "a run whose product code all came from the binary cache without counters is partial", %{
    project: project,
    account: account
  } do
    # Every product target was a plain hit, so the run measured no product line
    # and lists only its test files; what it took from the cache is still the
    # commit's to judge, rather than a run that never gathered coverage.
    head =
      CoverageFixtures.run_with_coverage(project, account, [file("Tests/AppTests.swift", [1, 0], is_test: true)], %{
        git_commit_sha: "head"
      })

    binary_cache(project, head, ["Core", "Text"])

    assert %{kind: "partial", covered_lines: 0, executable_lines: 0} = reported = Reported.compute(project, "head")
    assert :uninstrumented_code in reasons(reported)

    assert Instrumentation.incomplete_targets(project.id, Commits.runs(project.id, "head")) == %{
             "App" => ["Core", "Text"]
           }
  end

  test "a run that reported no file at all is no run of the commit", %{project: project, account: account} do
    CoverageFixtures.run_with_coverage(project, account, [], %{git_commit_sha: "head"})

    assert Commits.runs(project.id, "head") == []
  end

  test "a run that took only resource bundles and macros from the binary cache is measured", %{
    project: project,
    account: account
  } do
    head = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})
    binary_cache(project, head, ["CoreResources"], product: "bundle")
    binary_cache(project, head, ["CoreMacros"], product: "macro")

    assert %{kind: "measured", gap_reasons: 0} = Reported.compute(project, "head")
  end

  test "a run that took only remote packages from the binary cache is measured", %{project: project, account: account} do
    head = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})
    binary_cache(project, head, ["Alamofire"], external_hash: "alamofire-revision")

    assert %{kind: "measured", gap_reasons: 0} = Reported.compute(project, "head")
  end

  test "a scheme whose runs took binaries built with coverage counters from the cache is measured", %{
    project: project,
    account: account
  } do
    head = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})
    binary_cache(project, head, ["Core"], binary_cache_instrumented: true)

    assert %{kind: "measured", gap_reasons: 0} = Reported.compute(project, "head")
  end

  test "a target a full run of the scheme built from source is measured, one every run took without counters is a gap",
       %{project: project, account: account} do
    cached = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head", partial: true})
    binary_cache(project, cached, ["Core", "Net"])
    full = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})
    binary_cache(project, full, ["Net"])

    assert Instrumentation.incomplete_targets(project.id, Commits.runs(project.id, "head")) == %{"App" => ["Net"]}
    assert %{kind: "partial"} = reported = Reported.compute(project, "head")
    assert :uninstrumented_code in reasons(reported)
  end

  test "a scheme with a run that ran every test from sources is measured, whatever its other runs took from the cache",
       %{project: project, account: account} do
    cached = CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head", partial: true})
    binary_cache(project, cached, ["Core"])
    CoverageFixtures.run_with_coverage(project, account, head_files(), %{git_commit_sha: "head"})

    assert %{kind: "measured", gap_reasons: 0} = Reported.compute(project, "head")
  end

  test "carries the tests of a scheme selective testing skipped whole", %{project: project, account: account} do
    # Two schemes at the base, each running its own test.
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 1], is_test: true)],
      %{
        git_commit_sha: "base",
        scheme: "AppScheme",
        test_modules: modules([test_case("testAdd()", "MathTests")]),
        coverage_evidence: %{
          paths: ["Sources/Math.swift", "Tests/AppTests.swift"],
          scopes: [
            %{
              kind: "test",
              module: "AppTests",
              suite: "MathTests",
              name: "testAdd()",
              files: [0, 1],
              lines: [[1, 2], [1, 1]]
            }
          ]
        }
      }
    )

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Text.swift", [1, 1, 1, 0])],
      %{
        git_commit_sha: "base",
        scheme: "TextScheme",
        test_modules: modules([test_case("testTrim()", "TextTests")]),
        coverage_evidence: %{
          paths: ["Sources/Text.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "TextTests", name: "testTrim()", files: [0], lines: [[1, 2]]},
            %{kind: "suite", module: "AppTests", suite: "TextTests", name: "", files: [0], lines: [[3, 3]]}
          ]
        }
      }
    )

    # At the head only AppScheme ran. TextScheme was skipped whole, so it
    # never built: its run carries no coverage, and only its target's hit
    # says what it skipped.
    CoverageFixtures.run_with_coverage(
      project,
      account,
      head_files(),
      %{
        git_commit_sha: "head",
        scheme: "AppScheme",
        test_modules: modules([test_case("testAdd()", "MathTests")])
      }
    )

    skipped =
      CoverageFixtures.run_with_coverage(project, account, [], %{
        git_commit_sha: "head",
        scheme: "TextScheme",
        partial: true,
        test_modules: []
      })

    selective_testing(project, skipped, [{"AppTests", :local}])

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1, gap_files_count: 0, carried_from: ["base"]} =
             Reported.compute(project, "head")

    # No scheme ran partially, yet the figure carries testTrim()'s lines: the
    # commit's files add up to it.
    assert %{partial_schemes: [], reported_covered_lines: 5} = summary = Commits.recompute(project, "head")
    assert Commits.carried?(summary)
    {files, _count} = Commits.list_files(project.id, "head", 1, 10)
    assert {"Sources/Text.swift", 3, 4} in Enum.map(files, &{&1.path, &1.covered_lines, &1.executable_lines})
  end

  # Two test targets at the base; at the head selective testing skipped
  # TextKitTests, and the generated workspace no longer had it, so the head
  # neither ran nor listed `testTrim()`.
  defp pruned_target_runs(project, account) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        file("Sources/Math.swift", [1, 1, 0]),
        file("Sources/Text.swift", [1, 1, 1, 0]),
        file("Tests/AppTests.swift", [1, 1], is_test: true)
      ],
      %{
        git_commit_sha: "base",
        test_modules: [
          %{name: "AppTests", status: "success", duration: 1, test_cases: [test_case("testAdd()", "MathTests")]},
          %{name: "TextKitTests", status: "success", duration: 1, test_cases: [test_case("testTrim()", "TextTests")]}
        ],
        coverage_evidence: %{
          paths: ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"],
          scopes: [
            %{
              kind: "test",
              module: "AppTests",
              suite: "MathTests",
              name: "testAdd()",
              files: [0, 2],
              lines: [[1, 2], [1, 1]]
            },
            %{kind: "test", module: "TextKitTests", suite: "TextTests", name: "testTrim()", files: [1], lines: [[1, 3]]}
          ]
        }
      }
    )

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      partial: true,
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })
  end

  # Targets the run took from the binary cache: prebuilt, without coverage counters.
  defp binary_cache(project, run, targets, opts \\ []) do
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run.id)

    for target <- targets do
      XcodeFixtures.xcode_target_fixture([command_event_id: event.id, name: target, binary_cache_hit: :local] ++ opts)
    end
  end

  defp selective_testing(project, run, hits) do
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run.id)

    for hit <- hits do
      {target, hit, hash} =
        case hit do
          {target, hit} -> {target, hit, "#{target}-hash"}
          {target, hit, hash} -> {target, hit, hash}
        end

      XcodeFixtures.xcode_target_fixture(
        command_event_id: event.id,
        name: target,
        selective_testing_hash: hash,
        selective_testing_hit: hit
      )
    end
  end

  test "carries the tests of a target selective testing skipped and the workspace left out", %{
    project: project,
    account: account
  } do
    head = pruned_target_runs(project, account)
    selective_testing(project, head, [{"AppTests", :miss}, {"TextKitTests", :local}])

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1, gap_files_count: 0, carried_from: ["base"]} =
             Reported.compute(project, "head")
  end

  test "a module another project reported with the run's id doesn't count as run", %{project: project, account: account} do
    head = pruned_target_runs(project, account)
    selective_testing(project, head, [{"AppTests", :miss}, {"TextKitTests", :local}])

    IngestRepo.insert_all(TestModuleRun, [
      %{
        id: UUIDv7.generate(),
        test_run_id: head.id,
        project_id: ProjectsFixtures.project_fixture().id,
        name: "TextKitTests",
        status: "success",
        duration: 1,
        test_case_count: 1,
        inserted_at: NaiveDateTime.utc_now()
      }
    ])

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} = Reported.compute(project, "head")
  end

  # A base whose two test targets both ran, SnapshotTests in an app whose
  # launch ran two lines of Launch.swift outside any test, and a head that ran
  # only AppTests and compiled no Launch.swift.
  defp launched_app_runs(project, account, opts) do
    file_targets = Keyword.get(opts, :file_targets, ["Host.app"])

    base =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [file("Sources/Math.swift", [1, 1, 0]), file("Sources/Launch.swift", [1, 0, 1, 1, 0], targets: file_targets)],
        %{
          git_commit_sha: "base",
          test_modules: [
            %{name: "AppTests", status: "success", duration: 1, test_cases: [test_case("testAdd()", "MathTests")]},
            %{name: "SnapshotTests", status: "success", duration: 1, test_cases: [test_case("testHome()", "HomeTests")]}
          ],
          coverage_evidence: %{
            paths: ["Sources/Math.swift", "Sources/Launch.swift"],
            scopes: [
              %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 2]]},
              %{
                kind: "test",
                module: "SnapshotTests",
                suite: "HomeTests",
                name: "testHome()",
                files: [1],
                lines: [[1, 1]]
              }
            ]
          }
        }
      )

    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: base.id)

    for {name, product_name, hash, dependencies} <- [
          {"AppTests", "AppTests", "AppTests-hash", Keyword.get(opts, :app_tests_dependencies, ["App"])},
          {"SnapshotTests", "SnapshotTests", "SnapshotTests-hash", Keyword.get(opts, :dependencies, ["HostApp"])},
          {"App", "App", nil, []},
          # Its product isn't named after it, and the code is a level below.
          {"HostApp", "Host", nil, ["Core"]},
          {"Core", "Core", nil, []}
        ],
        name not in Keyword.get(opts, :unnamed, []) do
      XcodeFixtures.xcode_target_fixture(
        command_event_id: event.id,
        name: name,
        product_name: product_name,
        selective_testing_hash: hash,
        dependencies: dependencies
      )
    end

    if Keyword.get(opts, :listing, true),
      do: CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Launch.swift"])

    head =
      CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 1, 0])], %{
        git_commit_sha: "head",
        partial: true,
        test_modules: modules([test_case("testAdd()", "MathTests")])
      })

    selective_testing(project, head, [
      {"AppTests", :miss},
      {"SnapshotTests", :local, Keyword.get(opts, :hit_hash, "SnapshotTests-hash")}
    ])

    Commits.recompute(project, "head")
  end

  for {name, opts} <- [
        {"an app", []},
        {"a static library a level below the app", [file_targets: ["libCore.a"]]}
      ] do
    test "keeps what #{name} ran outside its tests while their target is skipped under the same hash", %{
      project: project,
      account: account
    } do
      launched_app_runs(project, account, unquote(opts))

      assert %{kind: "reported", gap_files_count: 0, files: files} = reported = Reported.compute(project, "head")
      assert reasons(reported) == []
      assert %{covered_lines: 3, executable_lines: 5} = files["Sources/Launch.swift"]
      assert {reported.covered_lines, reported.executable_lines} == {5, 8}

      # The file's page shows the lines the total counts.
      assert %{covered_lines: 3, carried_lines: [1, 3, 4]} =
               Commits.file_detail(project.id, "head", "Sources/Launch.swift")
    end
  end

  for {name, opts} <- [
        {"its hash differs from the one it ran with", [hit_hash: "other-hash"]},
        {"a target that ran reaches the file too",
         [app_tests_dependencies: ["App", "Core"], file_targets: ["Core.framework"]]},
        {"the graph doesn't name a target that ran", [unnamed: ["AppTests"]]},
        {"the client reported no dependencies", [dependencies: []]},
        {"the graph doesn't name one of the file's targets", [file_targets: ["Host.app", "Unknown.framework"]]}
      ] do
    test "a file with lines no test carried is a gap when #{name}", %{project: project, account: account} do
      launched_app_runs(project, account, unquote(opts))

      assert %{kind: "partial", gap_files_count: 1, files: files} = reported = Reported.compute(project, "head")
      assert reasons(reported) == [:unbuilt_file_uncarried]
      assert %{covered_lines: 1} = files["Sources/Launch.swift"]
    end
  end

  test "a file with lines no test carried is a gap when a tracked file changed", %{project: project, account: account} do
    track_default_files()

    for {sha, lock} <- [{"base", "one"}, {"head", "two"}] do
      listing =
        [%{path: "Package.resolved", git_blob_id: lock, mode: 0o100644}] ++
          for path <- ["Sources/Math.swift", "Sources/Launch.swift"],
              do: %{path: path, git_blob_id: "blob-" <> path, mode: 0o100644}

      record_listing(CoverageFixtures.repository_id(account), sha, listing, files_count: 3)
    end

    launched_app_runs(project, account, listing: false)

    assert %{kind: "partial", files: files} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:tracked_file_changed, :unbuilt_file_uncarried]
    assert %{covered_lines: 0} = files["Sources/Launch.swift"]
  end

  test "inherits nothing for a target that is merely missing from the run", %{project: project, account: account} do
    head = pruned_target_runs(project, account)
    selective_testing(project, head, [{"AppTests", :miss}])

    assert %{skipped_tests_count: 0, carried_tests_count: 0} = Reported.compute(project, "head")
  end

  # TextKitTests at the base as a Swift Testing target without the
  # attribution trait: its test recorded no evidence of its own, only the
  # target's floor. At the head selective testing skipped it.
  defp target_only_runs(project, account, opts \\ []) do
    base =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          file("Sources/Math.swift", [1, 1, 0]),
          file("Sources/Text.swift", [1, 1, 1, 0]),
          file("Tests/AppTests.swift", [1, 1], is_test: true)
        ],
        %{
          git_commit_sha: "base",
          test_modules: [
            %{name: "AppTests", status: "success", duration: 1, test_cases: [test_case("testAdd()", "MathTests")]},
            %{
              name: "TextKitTests",
              status: "success",
              duration: 1,
              test_cases: [test_case("testTrim()", "TextTests", Keyword.get(opts, :trim_status, "success"))]
            }
          ],
          coverage_evidence: target_only_evidence(Keyword.get(opts, :untracked, false))
        }
      )

    selective_testing(project, base, [{"AppTests", :miss, "app"}, {"TextKitTests", :miss, "text"}])

    case Keyword.get(opts, :head, :measured) do
      :measured -> target_only_head(project, account, opts)
      :skipped -> skipped_head(project, account, [{"AppTests", :local, "app"}, {"TextKitTests", :local, "text"}])
      :none -> :ok
    end
  end

  # With `untracked`, both tests also executed a file in a submodule: the
  # repository's Git tracks none of its files, so no run reports it and no
  # listing holds its blob.
  defp target_only_evidence(untracked) do
    {paths, extra, extra_lines} =
      if untracked, do: {["Vendor/Private/Sources/Secret.swift"], [3], [[1, 1]]}, else: {[], [], []}

    %{
      paths: ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"] ++ paths,
      scopes: [
        %{
          kind: "test",
          module: "AppTests",
          suite: "MathTests",
          name: "testAdd()",
          files: [0, 2] ++ extra,
          lines: [[1, 2], [1, 1]] ++ extra_lines
        },
        %{
          kind: "test",
          module: "TextKitTests",
          suite: "TextTests",
          name: "testTrim()",
          files: [1] ++ extra,
          lines: [[1, 3]] ++ extra_lines
        }
      ]
    }
  end

  # The scheme skipped whole at the head: its run measured nothing and listed
  # no candidates, and only its targets' hits say what it skipped.
  defp skipped_head(project, account, hits, attrs \\ %{}) do
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    {:ok, head} =
      Tests.create_test(
        Map.merge(
          %{
            id: UUIDv7.generate(),
            project_id: project.id,
            account_id: account.id,
            duration: 1,
            status: "success",
            scheme: "App",
            git_branch: "feature/skipped",
            git_remote_url_origin: CoverageFixtures.remote_url(),
            git_commit_sha: "head",
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            test_modules: []
          },
          attrs
        )
      )

    selective_testing(project, head, hits)
  end

  defp target_only_head(project, account, opts) do
    head =
      CoverageFixtures.run_with_coverage(project, account, head_files(Keyword.get(opts, :text_opts, [])), %{
        git_commit_sha: "head",
        partial: true,
        test_modules: modules([test_case("testAdd()", "MathTests")])
      })

    selective_testing(project, head, [
      {"AppTests", :miss, "app-changed"},
      {"TextKitTests", :local, Keyword.get(opts, :head_hash, "text")}
    ])
  end

  test "carries a target selective testing skipped whole, from its floor, when its inputs hash the same", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account)

    assert %{
             kind: "reported",
             covered_lines: 5,
             executable_lines: 7,
             skipped_tests_count: 1,
             carried_tests_count: 1,
             gap_files_count: 0,
             carried_from: ["base"]
           } = Reported.compute(project, "head")
  end

  test "reads the runs' selective-testing hashes by command event, once per set of runs", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account)

    report = fn
      %Ecto.Query{from: %{source: {"xcode_targets", _schema}}, joins: joins} = query ->
        if inspect(query) =~ "selective_testing_hash", do: send(self(), {:xcode_targets_query, joins})

      _query ->
        :ok
    end

    stub(ClickHouseRepo, :all, fn query ->
      report.(query)
      call_original(ClickHouseRepo, :all, [query])
    end)

    stub(ClickHouseRepo, :all, fn query, opts ->
      report.(query)
      call_original(ClickHouseRepo, :all, [query, opts])
    end)

    assert %{kind: "reported", carried_tests_count: 1} = Reported.compute(project, "head")

    # The head's runs only: the target's tests carry from the baseline's
    # checkpoint without reading its runs' hashes.
    assert_received {:xcode_targets_query, []}
    refute_received {:xcode_targets_query, _joins}
  end

  test "walks no ancestor window, and reads tracked files only where evidence comes from", %{
    project: project,
    account: account
  } do
    track_default_files()
    target_only_runs(project, account)

    # An older measured commit the evidence never comes from.
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("root", [], -1),
      CoverageFixtures.commit("base", ["root"], 0)
    ])

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 1, 0])], %{
      git_commit_sha: "root"
    })

    repository_id = CoverageFixtures.repository_id(account)
    listing = [%{path: "Package.resolved", git_blob_id: "one", mode: 0o100644}]
    for sha <- ["root", "base", "head"], do: record_listing(repository_id, sha, listing, files_count: 1)

    test_pid = self()

    stub(GitHistory, :ancestors, fn repository_id, sha ->
      send(test_pid, :window_walk)
      call_original(GitHistory, :ancestors, [repository_id, sha])
    end)

    stub(GitHistory, :changed_files, fn repository_id, from_sha, to_sha, opts ->
      send(test_pid, {:tracked_files, from_sha})
      call_original(GitHistory, :changed_files, [repository_id, from_sha, to_sha, opts])
    end)

    assert %{kind: "reported", carried_tests_count: 1} = Reported.compute(project, "head")

    refute_received :window_walk
    assert_received {:tracked_files, "base"}
    refute_received {:tracked_files, "root"}
  end

  test "carries a target selective testing skipped whole when its scheme was skipped whole", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, head: :skipped)

    assert %{
             kind: "reported",
             covered_lines: 5,
             executable_lines: 7,
             skipped_tests_count: 2,
             carried_tests_count: 2,
             gap_files_count: 0,
             carried_from: ["base"]
           } = Reported.compute(project, "head")
  end

  test "carries a target of a scheme skipped whole beside a scheme that measured", %{
    project: project,
    account: account
  } do
    base_app =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 1], is_test: true)],
        %{
          git_commit_sha: "base",
          test_modules: modules([test_case("testAdd()", "MathTests")]),
          coverage_evidence: %{
            paths: ["Sources/Math.swift", "Tests/AppTests.swift"],
            scopes: [
              %{
                kind: "test",
                module: "AppTests",
                suite: "MathTests",
                name: "testAdd()",
                files: [0, 1],
                lines: [[1, 2], [1, 1]]
              }
            ]
          }
        }
      )

    base_text =
      CoverageFixtures.run_with_coverage(project, account, [file("Sources/Text.swift", [1, 1, 1, 0])], %{
        git_commit_sha: "base",
        scheme: "TextScheme",
        test_modules: [
          %{name: "TextKitTests", status: "success", duration: 1, test_cases: [test_case("testTrim()", "TextTests")]}
        ],
        coverage_evidence: %{
          paths: ["Sources/Text.swift"],
          scopes: [
            %{kind: "test", module: "TextKitTests", suite: "TextTests", name: "testTrim()", files: [0], lines: [[1, 3]]}
          ]
        }
      })

    selective_testing(project, base_app, [{"AppTests", :miss, "app"}])
    selective_testing(project, base_text, [{"TextKitTests", :miss, "text"}])

    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    head =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 1], is_test: true)],
        %{
          git_commit_sha: "head",
          test_modules: modules([test_case("testAdd()", "MathTests")])
        }
      )

    selective_testing(project, head, [{"AppTests", :miss, "app-changed"}])

    {:ok, silent} =
      Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "TextScheme",
        git_branch: "main",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "head",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: []
      })

    selective_testing(project, silent, [{"TextKitTests", :local, "text"}])

    assert %{skipped_tests_count: 1, carried_tests_count: 1, carried_from: ["base"]} = Reported.compute(project, "head")
  end

  test "carries what executed a file the repository's Git does not track, such as a submodule's", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, head: :skipped, untracked: true)

    assert %{
             kind: "reported",
             covered_lines: 5,
             executable_lines: 7,
             carried_tests_count: 2,
             gap_files_count: 0
           } = Reported.compute(project, "head")
  end

  test "carries each of more skipped tests than one query names, from their recorded versions", %{
    project: project,
    account: account
  } do
    names = Enum.map(1..600, &"test#{&1}()")

    base =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 1], is_test: true)],
        %{
          git_commit_sha: "base",
          test_modules: modules(Enum.map(names, &test_case(&1, "MathTests"))),
          coverage_evidence: %{
            paths: ["Sources/Math.swift", "Tests/AppTests.swift"],
            scopes:
              Enum.map(
                names,
                &%{kind: "test", module: "AppTests", suite: "MathTests", name: &1, files: [0, 1], lines: [[1, 2], [1, 1]]}
              )
          }
        }
      )

    # The target's inputs changed, so its tests carry one by one.
    selective_testing(project, base, [{"AppTests", :miss, "app"}])
    skipped_head(project, account, [{"AppTests", :local, "app-changed"}])

    test_pid = self()

    stub(ClickHouseRepo, :all, fn query ->
      # Which runs hold the tests' evidence: the walk's question.
      if inspect(query) =~ "argMin" or
           (inspect(query) =~ ~s(scope_kind == ^"test") and inspect(query) =~ "select: {c0.scope_id, c0.test_run_id}"),
         do: send(test_pid, :walked_test_evidence)

      call_original(ClickHouseRepo, :all, [query])
    end)

    assert %{kind: "reported", skipped_tests_count: 600, carried_tests_count: 600, carried_from: ["base"]} =
             Reported.compute(project, "head")

    # The versions say where each test comes from: no run is searched for its evidence.
    refute_received :walked_test_evidence
  end

  # The base ran AppTests' testAdd() from its test file, and its hashes landed
  # after its fold, so nothing is recorded under them: at the head, which
  # skipped AppTests with a new hash, the target's tests come from the base.
  # `head_test_files` are the head's test files with their blobs.
  defp baseline_lists_runs(project, account, head_test_files) do
    repository_id = CoverageFixtures.repository_id(account)
    sources = [{"Sources/Math.swift", "blob-Sources/Math.swift"}, {"Sources/Text.swift", "blob-Sources/Text.swift"}]
    listing = fn files -> Enum.map(files, fn {path, blob} -> %{path: path, git_blob_id: blob, mode: 0o100644} end) end
    base_files = sources ++ [{"Tests/AppTests.swift", "blob-Tests/AppTests.swift"}]
    record_listing(repository_id, "base", listing.(base_files), files_count: length(base_files))

    record_listing(repository_id, "head", listing.(sources ++ head_test_files), files_count: 2 + length(head_test_files))

    base =
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          file("Sources/Math.swift", [1, 1, 0]),
          file("Tests/AppTests.swift", [1, 1], is_test: true, targets: ["AppTests.xctest"])
        ],
        %{
          git_commit_sha: "base",
          test_modules: modules([test_case("testAdd()", "MathTests")]),
          coverage_evidence: %{
            paths: ["Sources/Math.swift", "Tests/AppTests.swift"],
            scopes: [
              %{
                kind: "test",
                module: "AppTests",
                suite: "MathTests",
                name: "testAdd()",
                files: [0, 1],
                lines: [[1, 2], [1, 1]]
              }
            ]
          }
        }
      )

    selective_testing(project, base, [{"AppTests", :miss, "app"}])

    {:ok, head} =
      Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "App",
        git_branch: "feature/lists",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "head",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: []
      })

    selective_testing(project, head, [{"AppTests", :local, "app-new"}])
  end

  test "takes a skipped target's tests from the baseline while its test files are unchanged", %{
    project: project,
    account: account
  } do
    baseline_lists_runs(project, account, [{"Tests/AppTests.swift", "blob-Tests/AppTests.swift"}])

    assert %{skipped_tests_count: 1, carried_tests_count: 1, carried_from: ["base"]} = Reported.compute(project, "head")

    assert_same_from_file_changes(project)
  end

  test "a skipped target whose test files changed since the baseline is a gap", %{project: project, account: account} do
    baseline_lists_runs(project, account, [{"Tests/AppTests.swift", "blob-changed"}])

    assert %{kind: "partial", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert :test_list_changed in reasons(reported)

    assert_same_from_file_changes(project)
  end

  test "a skipped target with a test file added beside its own since the baseline is a gap", %{
    project: project,
    account: account
  } do
    baseline_lists_runs(project, account, [
      {"Tests/AppTests.swift", "blob-Tests/AppTests.swift"},
      {"Tests/NewTests.swift", "blob-Tests/NewTests.swift"}
    ])

    assert %{kind: "partial", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert :test_list_changed in reasons(reported)

    assert_same_from_file_changes(project)
  end

  test "carries a target skipped by its hash from the baseline's checkpoint", %{project: project, account: account} do
    target_only_runs(project, account, head: :skipped)
    expire_evidence(project)

    # The baseline's evidence holds the target's processes' lines.
    assert %{kind: "reported", carried_tests_count: 2, carried_from: ["base"]} = Reported.compute(project, "head")
  end

  # The hash says the target's inputs match the run selective testing hit,
  # not the baseline's, so its tests get the per-file check every skipped
  # test gets.
  test "a test of a target skipped by its hash whose executed file changed since the baseline is a gap", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, text_opts: [git_blob_id: "blob-changed"])

    assert %{kind: "partial", skipped_tests_count: 1, carried_tests_count: 0} =
             reported = Reported.compute(project, "head")

    assert reasons(reported) == [:executed_file_changed]
  end

  test "counts no test the baseline reported without executing among a skipped target's", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, trim_status: "skipped", head: :skipped)

    assert %{skipped_tests_count: 1, carried_tests_count: 1, carried_from: ["base"]} =
             reported = Reported.compute(project, "head")

    # The base covered lines of Text.swift that no executed test accounts for.
    assert reasons(reported) == [:unbuilt_file_uncarried]
  end

  # The partial run says nothing of what it skipped, so a `measured` figure
  # would be published as a lower bound (`Commits.recompute/3`).
  test "a commit that skipped only a target of disabled tests is whole", %{project: project, account: account} do
    target_only_runs(project, account, trim_status: "skipped")

    assert %{kind: "reported", gap_reasons: 0, skipped_tests_count: 0, carried_tests_count: 0} =
             Reported.compute(project, "head")

    assert %{reported_kind: "reported"} = Commits.recompute(project, "head")
  end

  test "counts no test the baseline reported without executing among those test selection skipped", %{
    project: project,
    account: account
  } do
    base_run(project, account, trim_status: "skipped")

    {:ok, %{run: impact_run}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "head",
        baseline_sha: "base",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: true}],
        changed_files: [%{path: "README.md", status: "M", blob: "r2", affected_modules: []}],
        xcode: %{scheme: "App"}
      })

    skipped_head(project, account, [{"AppTests", :local}], %{test_impact_run_id: impact_run.id})

    assert %{skipped_tests_count: 1, carried_tests_count: 1} = reported = Reported.compute(project, "head")
    refute :no_evidence in reasons(reported)
  end

  test "carries a target whose inputs hashed differently only from its tests' evidence", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, head_hash: "text-changed")

    # `testTrim()`'s evidence touched only unchanged files.
    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} = Reported.compute(project, "head")
  end

  test "carries no target a test failed in where its evidence comes from", %{project: project, account: account} do
    target_only_runs(project, account, trim_status: "failure")

    assert %{kind: "partial", skipped_tests_count: 1, carried_tests_count: 0} =
             reported = Reported.compute(project, "head")

    assert reasons(reported) == [:test_failed]
  end

  test "a run that measured nothing refolds its commit, and only a measured one", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    head_run(project, account, head_files())

    # A scheme skipped whole never builds: its run reports no coverage at all,
    # and it can land after the completion signal already folded the commit.
    silent = fn sha ->
      {:ok, run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1,
          status: "success",
          scheme: "TextScheme",
          git_branch: "main",
          git_remote_url_origin: CoverageFixtures.remote_url(),
          git_commit_sha: sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: []
        })

      run
    end

    silent.("unmeasured")
    refute_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "unmeasured"})

    silent.("head")
    assert_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "head"})
  end

  test "carries a commit whose every scheme was skipped whole", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    # With nothing measured at the commit there are no coverage rows to read a
    # blob from, so the listing the client uploads is the only thing that says
    # the files are unchanged.
    CoverageFixtures.seed_listing(account, "head", [
      "Sources/Math.swift",
      "Sources/Text.swift",
      "Tests/AppTests.swift"
    ])

    # Nothing at the head measured anything: the scheme was skipped whole, so
    # it reports a run with no coverage, and its target's hit.
    {:ok, skipped} =
      Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "App",
        git_branch: "feature/skipped",
        is_pull_request: true,
        pull_request_number: 9,
        base_branch: "main",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "head",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: []
      })

    selective_testing(project, skipped, [{"AppTests", :local}])

    assert %{
             kind: "reported",
             skipped_tests_count: 2,
             carried_tests_count: 2,
             gap_files_count: 0,
             carried_from: ["base"]
           } = reported = Reported.compute(project, "head")

    # Everything the base measured, carried: its own figure.
    assert {reported.covered_lines, reported.executable_lines} == {5, 7}

    row = Commits.recompute(project, "head")
    assert row.covered_lines == 0
    assert row.schemes == []
    assert row.reported_kind == "reported"
    assert row.reported_coverage == 71.4

    # The commit measured nothing, so it would read as a different measured set
    # than its baseline; carrying everything forward makes it comparable again.
    assert Commits.fully_carried?(row)

    # It is on its branch and its pull request, as its runs said, like a
    # measured commit.
    assert %{git_branch: "feature/skipped", pull_request_number: 9, base_branch: "main"} = row
    assert %{git_commit_sha: "head"} = History.head_commit(project, "feature/skipped")
  end

  test "a fully carried commit is in the branch's history and trend, and lists what it carried", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [], branch_heads: [{"main", "head"}])
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    {:ok, skipped} =
      Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "App",
        git_branch: "main",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "head",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: []
      })

    selective_testing(project, skipped, [{"AppTests", :local}])
    assert Commits.fully_carried?(Commits.recompute(project, "head"))

    assert %{"head" => _row} = Commits.by_shas(project.id, ["head"])
    assert "head" in Enum.map(Commits.all(project.id), & &1.git_commit_sha)

    assert [%{git_commit_sha: "head", measured: true, coverage: 71.4}, %{git_commit_sha: "base", coverage: 71.4}] =
             History.commit_cursor_page(project, "main").commits

    assert %{git_commit_sha: "head", coverage: 71.4} = History.head_commit(project, "main")

    assert {[%{path: "Sources/Math.swift", covered_lines: 2}, %{path: "Sources/Text.swift", covered_lines: 3}], 2} =
             Commits.list_files(project.id, "head", 1, 10)

    assert {[%{path: "Sources/Text.swift"}, %{path: "Sources/Math.swift"}], 2} =
             Commits.list_files(project.id, "head", 1, 10, sort: {:path, :desc})

    assert {[%{path: "Sources/Text.swift"}], 1} = Commits.list_files(project.id, "head", 1, 10, search: "text")

    assert [%{name: "App", files_count: 2, covered_lines: 5, executable_lines: 7}] = Commits.targets(project.id, "head")

    assert %{carried_lines: [1, 2, 3], covered_lines: 3, executable_lines: text_lines} =
             Commits.file_detail(project.id, "head", "Sources/Text.swift")

    # Its files compare with the base's as they read with what was carried in.
    {base_files, _} = Commits.list_files(project.id, "base", 1, 10)
    {head_files, _} = Commits.list_files(project.id, "head", 1, 10)
    base_by_path = Map.new(base_files, &{&1.path, &1})

    expected =
      for file <- head_files,
          previous = base_by_path[file.path],
          change =
            Float.round(
              Coverage.percentage(file.covered_lines, file.executable_lines) -
                Coverage.percentage(previous.covered_lines, previous.executable_lines),
              1
            ),
          change != 0.0,
          do: {file.path, change}

    assert project.id |> Commits.changed_files("base", "head", 5) |> Enum.map(&{&1.path, &1.change}) |> Enum.sort() ==
             Enum.sort(expected)

    # The file's trend ends on the figure its page shows, carried lines included,
    # though no run at the head compiled it.
    for sha <- ~w(base head), do: Commits.signal_complete(project, sha)
    %{points: points} = History.trend_points(project, "main")

    assert %{git_commit_sha: "head", covered_lines: 3, executable_lines: ^text_lines} =
             project |> History.file_points("Sources/Text.swift", points) |> List.last()
  end

  test "carries nothing for a test one of whose files changed", %{project: project, account: account} do
    base_run(project, account)
    head_run(project, account, head_files(git_blob_id: "blob-changed"))

    assert %{kind: "partial", covered_lines: 2, executable_lines: 7, skipped_tests_count: 1, carried_tests_count: 0} =
             reported = Reported.compute(project, "head")

    assert reasons(reported) == [:executed_file_changed]
    assert %{gap_reasons: gap_reasons} = Commits.summary(project.id, "head")
    assert GapReasons.decode(gap_reasons) == [:executed_file_changed]
  end

  test "a test that failed where its evidence comes from is a gap", %{project: project, account: account} do
    base_run(project, account, trim_status: "failure")
    head_run(project, account, head_files())

    assert %{kind: "partial", covered_lines: 2, carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:test_failed]
  end

  # Coverage-based test selection skips without skip identifiers: its runs
  # leave the tests out, and only its impact run knows which.
  test "carries a test coverage-based test selection skipped", %{project: project, account: account} do
    base_run(project, account)

    # Math.swift changed, so the impact run selects testAdd() and skips
    # testTrim(), storing that decision.
    {:ok, %{run: impact_run}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "head",
        baseline_sha: "base",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [%{path: "Sources/Math.swift", status: "M", blob: "m2", affected_modules: ["AppTests"]}],
        xcode: %{scheme: "App"}
      })

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      partial: true,
      test_impact_run_id: impact_run.id,
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    assert %{kind: "reported", covered_lines: 5, skipped_tests_count: 1, carried_tests_count: 1} =
             Reported.compute(project, "head")
  end

  # Swift Testing tests the selection skipped aren't left out: the
  # `.coverageAttribution` trait cancels them, and the run reports them skipped.
  test "carries a test coverage-based test selection skipped that the run reported as skipped", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    {:ok, %{run: impact_run}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "head",
        baseline_sha: "base",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [%{path: "Sources/Math.swift", status: "M", blob: "m2", affected_modules: ["AppTests"]}],
        xcode: %{scheme: "App"}
      })

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      partial: true,
      test_impact_run_id: impact_run.id,
      test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests", "skipped")])
    })

    assert %{kind: "reported", covered_lines: 5, skipped_tests_count: 1, carried_tests_count: 1} =
             Reported.compute(project, "head")
  end

  # A CI job that regenerates Package.resolved, a tracked file, before every
  # run: its dirty runs carry between each other while the regenerated file
  # is alike.
  test "carries between dirty checkouts whose uncommitted tracked files are alike, and not otherwise", %{
    project: project,
    account: account
  } do
    track_default_files()
    repository_id = CoverageFixtures.repository_id(account)
    listing = [%{path: "Package.resolved", git_blob_id: "one", mode: 0o100644}]
    record_listing(repository_id, "base", listing, files_count: 1)
    record_listing(repository_id, "head", listing, files_count: 1)

    impact_run = fn sha, lock ->
      {:ok, %{run: run}} =
        Runs.create(project, %{
          build_system: "xcode",
          head_sha: sha,
          git_branch: "main",
          fallback_reason: "no_baseline",
          dirty: true,
          uncommitted_files: [%{path: "Package.resolved", status: "M", blob: lock, head_blob: "one"}],
          modules: [%{name: "AppTests", skipped: false}],
          xcode: %{scheme: "App"}
        })

      run.id
    end

    base_run(project, account, git_dirty: true, test_impact_run_id: impact_run.("base", "ci"))
    head_run(project, account, head_files(), %{git_dirty: true, test_impact_run_id: impact_run.("head", "ci")})

    assert %{kind: "reported", carried_tests_count: 1} = Reported.compute(project, "head")

    head_run(project, account, head_files(), %{git_dirty: true, test_impact_run_id: impact_run.("head", "other")})

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:tracked_file_changed]
  end

  # Selection can leave nothing to run (every selected test ignored, or none
  # selected): no test process runs, so the client reports an empty partial
  # coverage block, and its commit had no figure until then.
  test "folds a commit whose only run coverage-based test selection left nothing to run", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])
    impact_run = nothing_to_run_impact_run(project)

    # The pipeline's completion signal lands first and is kept for the first fold.
    assert Commits.signal_complete(project, "head", wait_ms: 0) == nil

    {:ok, _run} =
      nothing_to_run_test(project, account, "head", %{
        test_impact_run_id: impact_run.id,
        coverage: %{tool: "xccov", partial: true, files: []}
      })

    assert_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "head"})

    row = Commits.recompute(project, "head")

    assert %{reported_kind: "reported", covered_lines: 0, complete: true, completeness: "signal"} = row
    assert {row.reported_covered_lines, row.reported_executable_lines} == {5, 7}
    assert Commits.fully_carried?(row)
  end

  # A run that executed tests but whose client collected no coverage sends no
  # block: its tests' lines are unknown, so it mustn't publish a figure built
  # only from what was carried.
  test "a run without a coverage block schedules no fold of an unmeasured commit", %{
    project: project,
    account: account
  } do
    impact_run = nothing_to_run_impact_run(project)

    {:ok, _run} = nothing_to_run_test(project, account, "head", %{test_impact_run_id: impact_run.id})

    refute_enqueued(worker: CommitWorker, args: %{project_id: project.id, git_commit_sha: "head"})
  end

  defp nothing_to_run_impact_run(project) do
    {:ok, %{run: impact_run}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "head",
        baseline_sha: "base",
        git_branch: "main",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [],
        xcode: %{scheme: "App"}
      })

    impact_run
  end

  defp nothing_to_run_test(project, account, sha, attrs) do
    Tests.create_test(
      Map.merge(
        %{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1,
          status: "success",
          scheme: "App",
          git_branch: "main",
          git_remote_url_origin: CoverageFixtures.remote_url(),
          git_commit_sha: sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          coverage_enabled: true,
          test_modules: []
        },
        attrs
      )
    )
  end

  test "carries from the scheme's nearest baseline, although another scheme left that commit partial", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("root", [], -1),
      CoverageFixtures.commit("base", ["root"], 0)
    ])

    # testTrim() executed Text.swift, which changed between the root and the base.
    base_run(project, account, sha: "root", git_blob_id: "text-at-root")
    base_run(project, account)

    # Another scheme's caller narrowed its run at the base: the base's figure
    # is partial, while its App baseline holds every App test.
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 0, 0])], %{
      git_commit_sha: "base",
      scheme: "Other",
      only_test_identifiers: ["AppTests/MathTests/testAdd()"],
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    assert %{reported_kind: "partial"} = Commits.summary(project.id, "base")
    head_run(project, account, head_files())

    assert %{kind: "reported", carried_tests_count: 1, carried_from: ["base"]} = Reported.compute(project, "head")
  end

  test "carries from another platform's baseline when the scheme has none on the run's platform", %{
    project: project,
    account: account
  } do
    base_run(project, account, platform: "macos")
    head_run(project, account, head_files(), %{platform: "ios"})

    assert %{kind: "reported", carried_tests_count: 1, carried_from: ["base"]} = Reported.compute(project, "head")
  end

  # The branch's previous run (`p1`) ran testTrim() over Text.swift at
  # text-p1, and main's newer baseline (`main2`) added testSub(). The merge
  # of main into the branch skips testTrim() on p1's evidence and testSub()
  # on main2's.
  test "carries a test selection skipped on the branch's previous run from that run's evidence", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("main2", ["base"], 1),
      CoverageFixtures.commit("p1", ["base"], 2),
      CoverageFixtures.commit("m", ["main2", "p1"], 3)
    ])

    base_paths = ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"]
    CoverageFixtures.seed_listing(account, "base", base_paths)
    CoverageFixtures.seed_listing(account, "main2", base_paths ++ ["Sources/Sub.swift", "Tests/SubTests.swift"])
    ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -600, :second)

    base_run(project, account, ran_at: NaiveDateTime.add(ran_at, -60, :second))
    sub_case = %{name: "testSub()", test_suite_name: "SubTests", status: "success", duration: 1}

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        file("Sources/Math.swift", [1, 1, 0]),
        file("Sources/Text.swift", [1, 1, 1, 0]),
        file("Sources/Sub.swift", [1, 1]),
        file("Tests/AppTests.swift", [1, 1], is_test: true),
        file("Tests/SubTests.swift", [1], is_test: true)
      ],
      %{
        git_commit_sha: "main2",
        ran_at: ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1,
            test_cases: [test_case("testAdd()", "MathTests"), sub_case, test_case("testTrim()", "TextTests")]
          }
        ],
        coverage_evidence: %{
          paths: ["Sources/Math.swift", "Sources/Text.swift", "Sources/Sub.swift", "Tests/SubTests.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 2]]},
            %{
              kind: "test",
              module: "AppTests",
              suite: "SubTests",
              name: "testSub()",
              files: [2, 3],
              lines: [[1, 2], [1, 1]]
            },
            %{kind: "test", module: "AppTests", suite: "TextTests", name: "testTrim()", files: [1], lines: [[1, 2]]}
          ]
        }
      }
    )

    {:ok, %{run: p1_impact}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "p1",
        baseline_sha: "base",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [%{path: "Sources/Text.swift", status: "M", blob: "text-p1", affected_modules: ["AppTests"]}],
        changed_files_count: 1,
        xcode: %{scheme: "App"}
      })

    # testTrim() covers only Text.swift's fourth line on the branch.
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [0, 0, 0]), file("Sources/Text.swift", [0, 0, 0, 1], git_blob_id: "text-p1")],
      %{
        git_commit_sha: "p1",
        git_branch: "feature",
        ran_at: NaiveDateTime.add(ran_at, 60, :second),
        partial: true,
        test_impact_run_id: p1_impact.id,
        test_modules: modules([test_case("testTrim()", "TextTests")]),
        coverage_evidence: %{
          paths: ["Sources/Text.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "TextTests", name: "testTrim()", files: [0], lines: [[4, 4]]}
          ]
        }
      }
    )

    {:ok, %{run: m_impact}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "m",
        baseline_sha: "main2",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [
          %{path: "Sources/Math.swift", status: "M", blob: "math-m", affected_modules: ["AppTests"]},
          %{path: "Sources/Text.swift", status: "M", blob: "text-p1", affected_modules: ["AppTests"]}
        ],
        changed_files_count: 2,
        xcode: %{scheme: "App"}
      })

    assert project.id |> Carry.skipped_tests(m_impact.id) |> Enum.map(& &1.suite_name) |> Enum.sort() ==
             ["SubTests", "TextTests"]

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        file("Sources/Math.swift", [1, 1, 0], git_blob_id: "math-m"),
        file("Sources/Text.swift", [0, 0, 0, 0], git_blob_id: "text-p1"),
        file("Sources/Sub.swift", [0, 0])
      ],
      %{
        git_commit_sha: "m",
        git_branch: "feature",
        partial: true,
        test_impact_run_id: m_impact.id,
        test_modules: modules([test_case("testAdd()", "MathTests")])
      }
    )

    assert %{kind: "reported", skipped_tests_count: 2, carried_tests_count: 2} =
             reported = Reported.compute(project, "m")

    assert %{"Sources/Text.swift" => text, "Sources/Sub.swift" => sub} =
             Reported.carried_lines(project, reported, ["Sources/Text.swift", "Sources/Sub.swift"])

    assert {text, sub} == {[[4, 4]], [[1, 2]]}
  end

  test "an impact run without a stored decision skipped nothing carry can name", %{project: project, account: account} do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      partial: true,
      test_impact_run_id: UUIDv7.generate(),
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    assert %{kind: "measured", skipped_tests_count: 0} = Reported.compute(project, "head")
  end

  test "evidence without lines for a file that counts is a gap", %{project: project, account: account} do
    base_run(project, account, trim_lines: [])
    head_run(project, account, head_files())

    assert %{kind: "partial", covered_lines: 2, carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:evidence_without_lines]
  end

  # A gettext catalog `cover` attributes a module to: the evidence names it
  # without lines, and its layout holds no executable lines.
  test "evidence without lines only for a file without executable lines still carries", %{
    project: project,
    account: account
  } do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Sources/Text.swift", [1, 1, 1, 0]), file("priv/default.po", [])],
      %{
        git_commit_sha: "base",
        scheme: "App",
        test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")]),
        coverage_evidence: %{
          paths: ["Sources/Math.swift", "Sources/Text.swift", "priv/default.po"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 2]]},
            %{
              kind: "test",
              module: "AppTests",
              suite: "TextTests",
              name: "testTrim()",
              files: [1, 2],
              lines: [[1, 2], []]
            }
          ]
        }
      }
    )

    head_run(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Sources/Text.swift", [0, 0, 0, 0]), file("priv/default.po", [])]
    )

    assert %{kind: "reported", covered_lines: 4, executable_lines: 7, carried_tests_count: 1} =
             Reported.compute(project, "head")
  end

  test "the pages read what the commit's published version settled, until it is folded again", %{
    project: project,
    account: account
  } do
    track_default_files()
    base_run(project, account)
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Package.resolved", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "base", listing.("one"), files_count: 1)
    record_listing(repository_id, "head", listing.("one"), files_count: 1)
    Commits.recompute(project, "head")

    carried = fn ->
      {files, _count} = Commits.list_files(project.id, "head", 1, 100)
      Enum.find(files, &(&1.path == "Sources/Text.swift"))
    end

    assert %{covered_lines: 3} = carried.()

    # The tracked file changes at the commit: the published version still
    # says what it said, and a fold settles the new answer.
    record_listing(repository_id, "head", listing.("two"), files_count: 1)
    assert %{covered_lines: 3} = carried.()

    Commits.recompute(project, "head")
    assert %{covered_lines: 0} = carried.()
  end

  test "the pages settle the reported coverage without taking the cache's lock", %{project: project, account: account} do
    base_run(project, account)
    head_run(project, account, head_files())
    Commits.recompute(project, "head")

    stub(KeyValueStore, :get_or_update, fn key, opts, fun ->
      if match?([:coverage_reported | _], key), do: send(self(), {:coverage_reported_opts, opts})
      fun.()
    end)

    Reported.files(project, "head")

    assert_received {:coverage_reported_opts, opts}
    assert Keyword.get(opts, :locking) == false
  end

  test "a changed tracked file carries nothing", %{project: project, account: account} do
    track_default_files()
    base_run(project, account)
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Package.resolved", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "base", listing.("one"), files_count: 1)
    record_listing(repository_id, "head", listing.("two"), files_count: 1)

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:tracked_file_changed]

    record_listing(repository_id, "head", listing.("one"), files_count: 1)
    assert %{kind: "reported", carried_tests_count: 1} = Reported.compute(project, "head")
  end

  # The tracked files a project configured are part of its configuration at a
  # commit, sent by that commit's impact runs, whatever a newer run elsewhere
  # sent.
  test "a file the commit's own configuration tracks carries nothing once it changed", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    impact_run = fn sha, tracked_files ->
      {:ok, %{run: run}} =
        Runs.create(project, %{
          build_system: "xcode",
          head_sha: sha,
          baseline_sha: "base",
          git_branch: "feature",
          modules: [%{name: "AppTests", skipped: false}],
          changed_files: [],
          tracked_files: tracked_files,
          xcode: %{scheme: "App"}
        })

      run
    end

    head_impact = impact_run.("head", ["Fixtures/**"])
    head_run(project, account, head_files(), %{test_impact_run_id: head_impact.id})
    # Newer, at another commit, whose configuration tracks nothing.
    impact_run.("other", [])

    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Fixtures/data.json", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "base", listing.("one"), files_count: 1)
    record_listing(repository_id, "head", listing.("two"), files_count: 1)

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:tracked_file_changed]

    record_listing(repository_id, "head", listing.("one"), files_count: 1)
    assert %{kind: "reported", carried_tests_count: 1} = Reported.compute(project, "head")
  end

  # A monorepo commit lists every toolchain's build files; only the project's
  # own build system's decide whether its evidence still holds.
  test "an Xcode project carries across a commit that changes only Mix's and Gradle's build inputs", %{
    project: project,
    account: account
  } do
    track_default_files()
    base_run(project, account)
    head_run(project, account, head_files())

    record_build_inputs(
      account,
      %{"Package.resolved" => "one", "server/mix.lock" => "one", "android/build.gradle.kts" => "one"},
      %{"Package.resolved" => "one", "server/mix.lock" => "two", "android/build.gradle.kts" => "two"}
    )

    assert %{kind: "reported", carried_tests_count: 1} = reported = Reported.compute(project, "head")
    assert reasons(reported) == []

    record_build_inputs(account, %{"Package.resolved" => "one"}, %{"Package.resolved" => "two"})
    assert reasons(Reported.compute(project, "head")) == [:tracked_file_changed]
  end

  for {build_system, input} <- [
        mix: "server/config/runtime.exs",
        cargo: "crates/cli/Cargo.lock",
        gradle: "android/app/build.gradle.kts"
      ] do
    @build_system build_system
    @input input

    test "a #{build_system} project is not stopped by a commit that changes only Xcode's build inputs", %{
      project: project,
      account: account
    } do
      track_default_files()
      project = project |> Ecto.Changeset.change(build_system: @build_system) |> Tuist.Repo.update!()
      base_run(project, account)
      head_run(project, account, head_files())

      record_build_inputs(account, %{"Package.resolved" => "one", @input => "one"}, %{
        "Package.resolved" => "two",
        @input => "one"
      })

      assert %{kind: "reported", carried_tests_count: 1} = reported = Reported.compute(project, "head")
      assert reasons(reported) == []

      record_build_inputs(account, %{@input => "one"}, %{@input => "two"})
      assert reasons(Reported.compute(project, "head")) == [:tracked_file_changed]
    end
  end

  # A target's selective-testing hash isn't trusted in place of the tracked
  # files: a commit that changes one carries no test skipped by hash either.
  test "carries no target skipped by hash across a commit that changes a tracked file", %{
    project: project,
    account: account
  } do
    track_default_files()
    target_only_runs(project, account)
    sources = Map.new(["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"], &{&1, "blob-" <> &1})

    for input <- ["Package.resolved", "App.xcodeproj/project.pbxproj", "App.xctestplan", "Podfile.lock"] do
      record_build_inputs(account, Map.put(sources, input, "one"), Map.put(sources, input, "two"))

      assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
      assert reasons(reported) == [:tracked_file_changed]
    end
  end

  test "carries no target skipped by hash from a baseline that predates a tracked-file change", %{
    project: project,
    account: account
  } do
    track_default_files()
    target_only_runs(project, account, head: :none)

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("bump", ["base"], 2),
      CoverageFixtures.commit("tip", ["bump"], 3)
    ])

    tip =
      CoverageFixtures.run_with_coverage(project, account, head_files(), %{
        git_commit_sha: "tip",
        partial: true,
        test_modules: modules([test_case("testAdd()", "MathTests")])
      })

    selective_testing(project, tip, [{"AppTests", :miss, "app-changed"}, {"TextKitTests", :local, "text"}])

    repository_id = CoverageFixtures.repository_id(account)
    sources = Enum.map(["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"], &{&1, "blob-" <> &1})

    for {sha, resolved} <- [{"base", "one"}, {"bump", "two"}, {"tip", "two"}] do
      listing =
        Enum.map([{"Package.resolved", resolved} | sources], fn {path, blob} ->
          %{path: path, git_blob_id: blob, mode: 0o100644}
        end)

      record_listing(repository_id, sha, listing, files_count: length(listing))
    end

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "tip")
    assert reasons(reported) == [:tracked_file_changed]
  end

  defp record_build_inputs(account, base, head) do
    repository_id = CoverageFixtures.repository_id(account)

    for {sha, blobs} <- [{"base", base}, {"head", head}] do
      listing = Enum.map(blobs, fn {path, blob} -> %{path: path, git_blob_id: blob, mode: 0o100644} end)
      record_listing(repository_id, sha, listing, files_count: length(listing))
    end
  end

  test "a commit that changes a tracked file carries nothing without reading any evidence", %{
    project: project,
    account: account
  } do
    track_default_files()

    # The head undoes the base's change, so the root's evidence would match
    # it again; it is not carried for.
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("root", [], -1),
      CoverageFixtures.commit("base", ["root"], 0)
    ])

    base_run(project, account, sha: "root")
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Package.resolved", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "root", listing.("one"), files_count: 1)
    record_listing(repository_id, "base", listing.("two"), files_count: 1)
    record_listing(repository_id, "head", listing.("one"), files_count: 1)

    test_pid = self()

    stub(GitHistory, :ancestors, fn repository_id, sha ->
      send(test_pid, :window_walk)
      call_original(GitHistory, :ancestors, [repository_id, sha])
    end)

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:tracked_file_changed]
    refute_received :window_walk

    assert_same_from_file_changes(project)
  end

  test "without the first parent's listing, each source is checked for changed tracked files", %{
    project: project,
    account: account
  } do
    track_default_files()

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("root", [], -1),
      CoverageFixtures.commit("base", ["root"], 0)
    ])

    base_run(project, account, sha: "root")
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = [%{path: "Package.resolved", git_blob_id: "one", mode: 0o100644}]
    record_listing(repository_id, "root", listing, files_count: 1)
    record_listing(repository_id, "head", listing, files_count: 1)

    assert %{kind: "reported", carried_tests_count: 1, carried_from: ["root"]} = Reported.compute(project, "head")

    assert_same_from_file_changes(project)
  end

  test "a merge commit carries from the merged side that made its tracked-file change", %{
    project: project,
    account: account
  } do
    track_default_files()

    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("feature", ["base"], 0),
      CoverageFixtures.commit("head", ["base", "feature"], 1)
    ])

    base_run(project, account, sha: "feature")
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Package.resolved", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "base", listing.("one"), files_count: 1)
    record_listing(repository_id, "feature", listing.("two"), files_count: 1)
    record_listing(repository_id, "head", listing.("two"), files_count: 1)

    assert %{kind: "reported", carried_tests_count: 1, carried_from: ["feature"]} = Reported.compute(project, "head")

    assert_same_from_file_changes(project)
  end

  test "without the head's listing, whether a tracked file changed is unknown and nothing is carried", %{
    project: project,
    account: account
  } do
    track_default_files()
    base_run(project, account)
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = [%{path: "Package.resolved", git_blob_id: "one", mode: 0o100644}]
    record_listing(repository_id, "base", listing, files_count: 1)

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:listing_missing]

    assert_same_from_file_changes(project)
  end

  test "a truncated listing cannot say a tracked file is unchanged, and nothing is carried", %{
    project: project,
    account: account
  } do
    track_default_files()
    base_run(project, account)
    head_run(project, account, head_files())

    repository_id = CoverageFixtures.repository_id(account)
    listing = [%{path: "Package.resolved", git_blob_id: "one", mode: 0o100644}]
    record_listing(repository_id, "base", listing, files_count: 1)
    record_listing(repository_id, "head", listing, files_count: 1, truncated: true)

    assert %{kind: "partial", carried_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:listing_missing]

    assert_same_from_file_changes(project)
  end

  # A pull request's second push skips what its first push already ran: the
  # changed lines are covered by coverage carried from the first push.
  for {name, head_files} <- [
        {"a file the runs compiled", [{"Sources/Math.swift", [1, 1, 0]}, {"Sources/Text.swift", [0, 0, 0, 0]}]},
        {"a file no run compiled", [{"Sources/Math.swift", [1, 1, 0]}]}
      ] do
    test "a pull request's patch counts the coverage carried from its earlier push into #{name}", %{
      project: project,
      account: account
    } do
      base_run(project, account)
      paths = ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"]
      CoverageFixtures.seed_listing(account, "head", paths)
      head_run(project, account, for({path, counts} <- unquote(Macro.escape(head_files)), do: file(path, counts)))

      assert %{reported_kind: "reported"} = summary = Commits.summary(project.id, "head")

      diff = fn "trunk", "head" ->
        {:ok, %{files: [%{path: "Sources/Text.swift", added_lines: [1, 2, 3, 4]}], truncated: false}}
      end

      assert %{covered_lines: 3, executable_lines: 4, files: [%{missing_lines: [[4, 4]], targets: ["App"]}]} =
               Patch.compute(project.id, summary, "trunk", diff)
    end
  end

  describe "a pull request's later push that skipped every test" do
    # Both pushes were measured on GitHub's merge commits, neither an ancestor
    # of the other. The first changed AppTests.swift and Text.swift and added
    # New.swift, and ran AppTests; the second changed only documentation.
    setup %{project: project, account: account} do
      CoverageFixtures.seed_history(account, [
        CoverageFixtures.commit("h1", ["base"], 2),
        CoverageFixtures.commit("m1", ["base", "h1"], 3),
        CoverageFixtures.commit("h2", ["h1"], 4),
        CoverageFixtures.commit("m2", ["base", "h2"], 5)
      ])

      repository_id = CoverageFixtures.repository_id(account)

      changed = %{
        "Sources/Text.swift" => "text-pr",
        "Sources/New.swift" => "new-pr",
        "Tests/AppTests.swift" => "tests-pr"
      }

      base = %{"Sources/Math.swift" => "blob-Sources/Math.swift"}
      base_files = Map.merge(base, Map.new(["Sources/Text.swift", "Tests/AppTests.swift"], &{&1, "blob-" <> &1}))
      push(repository_id, "base", base_files)
      push(repository_id, "m1", Map.merge(base, changed))
      push(repository_id, "m2", base |> Map.merge(changed) |> Map.put("README.md", "docs"))

      now = NaiveDateTime.utc_now()
      base_run = base_run(project, account, ran_at: NaiveDateTime.add(now, -120), targets: ["AppTests.xctest"])
      selective_testing(project, base_run, [{"AppTests", :miss, "base-hash"}])

      first =
        CoverageFixtures.run_with_coverage(
          project,
          account,
          [
            file("Sources/Math.swift", [1, 1, 0]),
            # Line 6, which one of its tests ran, is not in the base's version.
            file("Sources/Text.swift", [1, 0, 0, 0, 0, 1], git_blob_id: "text-pr"),
            file("Sources/New.swift", [0, 0, 0], git_blob_id: "new-pr"),
            file("Tests/AppTests.swift", [1, 1], is_test: true, git_blob_id: "tests-pr", targets: ["AppTests.xctest"])
          ],
          Map.merge(pull_request(), %{
            git_commit_sha: "m1",
            ran_at: NaiveDateTime.add(now, -60),
            test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")]),
            coverage_evidence: %{
              paths: ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"],
              scopes: [
                %{
                  kind: "test",
                  module: "AppTests",
                  suite: "MathTests",
                  name: "testAdd()",
                  files: [0, 2],
                  lines: [[1, 2], [1, 1]]
                },
                %{
                  kind: "test",
                  module: "AppTests",
                  suite: "TextTests",
                  name: "testTrim()",
                  files: [1, 2],
                  lines: [[1, 1, 6, 6], [2, 2]]
                }
              ]
            }
          })
        )

      selective_testing(project, first, [{"AppTests", :miss, "pr-hash"}])

      {:ok, second} = nothing_to_run_test(project, account, "m2", pull_request())
      %{repository_id: repository_id, second: second}
    end

    defp pull_request, do: %{git_branch: "feature", is_pull_request: true, pull_request_number: 7}

    defp push(repository_id, sha, files) do
      listing = Enum.map(files, fn {path, blob} -> %{path: path, git_blob_id: blob, mode: 0o100644} end)
      record_listing(repository_id, sha, listing, files_count: length(listing))
    end

    # The fold gives the commit its place, and its files are read there once
    # the write that queues has moved them.
    defp complete(project, sha) do
      Commits.signal_complete(project, sha)
      CoverageFixtures.settle_account_file_changes(project.account_id)
    end

    defp totals(project, sha),
      do: Map.take(Commits.summary(project.id, sha), [:reported_covered_lines, :reported_executable_lines])

    test "keeps the figure and the patch of the push that ran them", %{project: project, second: second} do
      selective_testing(project, second, [{"AppTests", :local, "pr-hash"}])
      complete(project, "m2")

      assert %{reported_kind: "reported", skipped_tests_count: 2, carried_tests_count: 2} =
               summary = Commits.summary(project.id, "m2")

      # New.swift, which no test ran, still counts against the pull request.
      assert totals(project, "m2") == %{reported_covered_lines: 4, reported_executable_lines: 12}
      assert totals(project, "m2") == totals(project, "m1")

      paths = ["Sources/Text.swift", "Sources/New.swift", "Tests/AppTests.swift", "README.md"]

      diff = fn "base", _head ->
        {:ok, %{files: Enum.map(paths, &%{path: &1, added_lines: [1, 2, 3]}), truncated: false}}
      end

      for sha <- ["m1", "m2"] do
        assert %{covered_lines: 1, executable_lines: 6} =
                 Patch.compute(project.id, Commits.summary(project.id, sha), "base", diff)
      end

      assert Commits.unmeasured_among(project, summary, paths) == []
    end

    test "is a gap when the target was skipped under another hash", %{project: project, second: second} do
      selective_testing(project, second, [{"AppTests", :local, "other-hash"}])
      complete(project, "m2")

      assert %{reported_kind: "partial"} = summary = Commits.summary(project.id, "m2")
      assert :test_list_changed in reasons(summary)

      assert "Sources/New.swift" in Commits.unmeasured_among(project, summary, [
               "Sources/New.swift",
               "Tests/AppTests.swift"
             ])

      refute "Tests/AppTests.swift" in Commits.unmeasured_among(project, summary, ["Tests/AppTests.swift"])
    end

    test "says nothing of a file that changed again and no run compiled", %{
      project: project,
      second: second,
      repository_id: repository_id
    } do
      push(repository_id, "m2", %{
        "Sources/Math.swift" => "blob-Sources/Math.swift",
        "Sources/Text.swift" => "text-pr",
        "Sources/New.swift" => "new-again",
        "Tests/AppTests.swift" => "tests-pr"
      })

      selective_testing(project, second, [{"AppTests", :local, "pr-hash"}])
      complete(project, "m2")
      summary = Commits.summary(project.id, "m2")
      assert totals(project, "m2") == %{reported_covered_lines: 4, reported_executable_lines: 9}

      assert Commits.unmeasured_among(project, summary, ["Sources/New.swift", "Sources/Text.swift"]) == [
               "Sources/New.swift"
             ]
    end
  end

  describe "a pull request's later push whose changed target reaches a file the pull request left alone" do
    # Launch.swift is the same at every commit. The base's run covered lines 1,
    # 3 and 4 of it, 3 and 4 outside any test. The pull request changes
    # AppTests' test file, so its hash, and its second push only documentation.
    setup %{project: project, account: account} do
      CoverageFixtures.seed_history(account, [
        CoverageFixtures.commit("h1", ["base"], 2),
        CoverageFixtures.commit("m1", ["base", "h1"], 3),
        CoverageFixtures.commit("h2", ["h1"], 4),
        CoverageFixtures.commit("m2", ["base", "h2"], 5)
      ])

      repository_id = CoverageFixtures.repository_id(account)
      launch = %{"Sources/Launch.swift" => "blob-Sources/Launch.swift"}
      push(repository_id, "base", Map.put(launch, "Tests/AppTests.swift", "blob-Tests/AppTests.swift"))
      push(repository_id, "m1", Map.put(launch, "Tests/AppTests.swift", "tests-pr"))
      push(repository_id, "m2", Map.merge(launch, %{"Tests/AppTests.swift" => "tests-pr", "README.md" => "docs"}))

      base = launch_run(project, account, "base", [1, 0, 1, 1, 0], tests: ["testHome()", "testGone()"], minutes: -2)
      launch_targets(project, base, [{"AppTests", :miss, "base-hash"}, {"KitTests", :miss, "kit-hash"}])
      :ok
    end

    defp launch_run(project, account, sha, counts, opts) do
      tests = Keyword.fetch!(opts, :tests)
      blob = if sha == "base", do: "blob-Tests/AppTests.swift", else: "tests-pr"

      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          file("Sources/Launch.swift", counts, targets: ["Core.framework"]),
          file("Tests/AppTests.swift", [1, 1], is_test: true, git_blob_id: blob, targets: ["AppTests.xctest"])
        ],
        Map.merge(
          %{
            git_commit_sha: sha,
            status: Keyword.get(opts, :status, "success"),
            only_test_identifiers: Keyword.get(opts, :only_test_identifiers, []),
            test_impact_run_id: Keyword.get(opts, :test_impact_run_id),
            ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), opts[:minutes], :minute),
            test_modules: if(tests == [], do: [], else: modules(Enum.map(tests, &test_case(&1, "HomeTests")))),
            coverage_evidence: %{
              paths: ["Sources/Launch.swift", "Tests/AppTests.swift"],
              scopes:
                for test <- tests do
                  %{kind: "test", module: "AppTests", suite: "HomeTests", name: test, files: [0], lines: [[1, 1]]}
                end
            }
          },
          if(sha == "base", do: %{}, else: pull_request())
        )
      )
    end

    defp launch_targets(project, run, hits) do
      event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run.id)

      for {name, hit, hash} <- hits ++ [{"Core", :miss, nil}] do
        XcodeFixtures.xcode_target_fixture(
          command_event_id: event.id,
          name: name,
          product_name: name,
          selective_testing_hash: hash,
          selective_testing_hit: hit,
          dependencies: if(name == "Core", do: [], else: ["Core"])
        )
      end
    end

    defp docs_push(project, account, app_hash \\ "pr-hash") do
      {:ok, second} = nothing_to_run_test(project, account, "m2", pull_request())
      launch_targets(project, second, [{"AppTests", :local, app_hash}, {"KitTests", :local, "kit-hash"}])
      complete(project, "m2")
      Commits.summary(project.id, "m2")
    end

    test "keeps what the first push covered outside its tests", %{project: project, account: account} do
      # Line 5, not lines 3 and 4, is what now runs outside the tests.
      first = launch_run(project, account, "m1", [1, 0, 0, 0, 1], tests: ["testHome()"], minutes: -1)
      launch_targets(project, first, [{"AppTests", :miss, "pr-hash"}, {"KitTests", :remote, "kit-hash"}])

      summary = docs_push(project, account)
      assert {summary.reported_kind, reasons(summary)} == {"reported", []}
      assert totals(project, "m2") == %{reported_covered_lines: 2, reported_executable_lines: 5}
      assert totals(project, "m2") == totals(project, "m1")

      # The file's page reads the same run, not the base's.
      assert %{covered_lines: 2, executable_lines: 5} = Commits.file_detail(project.id, "m2", "Sources/Launch.swift")
    end

    test "is a gap when a target that reaches the file has another hash", %{project: project, account: account} do
      first = launch_run(project, account, "m1", [1, 0, 0, 0, 1], tests: ["testHome()"], minutes: -1)
      launch_targets(project, first, [{"AppTests", :miss, "pr-hash"}, {"KitTests", :remote, "other-kit-hash"}])

      summary = docs_push(project, account)
      assert {summary.reported_kind, reasons(summary)} == {"partial", [:unbuilt_file_uncarried]}
    end

    # The first push built AppTests, and its test selection skipped every test.
    defp selected_first_push(project, account, status, only \\ []) do
      {:ok, %{run: impact_run}} =
        Runs.create(project, %{
          build_system: "xcode",
          head_sha: "m1",
          baseline_sha: "base",
          git_branch: "feature",
          modules: [%{name: "AppTests", skipped: false}],
          changed_files: [],
          xcode: %{scheme: "App"}
        })

      first =
        launch_run(project, account, "m1", [0, 0, 0, 0, 1],
          tests: [],
          minutes: -1,
          status: status,
          only_test_identifiers: only,
          test_impact_run_id: impact_run.id
        )

      launch_targets(project, first, [{"AppTests", :miss, "pr-hash"}, {"KitTests", :remote, "kit-hash"}])
    end

    test "keeps the figure of a first push whose selection skipped every test", %{project: project, account: account} do
      selected_first_push(project, account, "success")
      summary = docs_push(project, account)

      assert {summary.reported_kind, reasons(summary)} == {"reported", []}
      assert %{skipped_tests_count: 2, carried_tests_count: 2} = summary
      # Line 1 is carried from the tests it skipped, and line 5 is its own.
      assert totals(project, "m2") == %{reported_covered_lines: 2, reported_executable_lines: 5}
      assert %{covered_lines: 2} = Commits.file_detail(project.id, "m2", "Sources/Launch.swift")
    end

    for {name, status, only} <- [
          {"failed", "failure", []},
          {"ran only another target its caller chose", "success", ["KitTests"]}
        ] do
      test "is a gap when that first push #{name}", %{project: project, account: account} do
        selected_first_push(project, account, unquote(status), unquote(only))
        summary = docs_push(project, account)

        assert summary.reported_kind == "partial"
        assert reasons(summary) -- [:test_list_changed, :unbuilt_file_uncarried] == []
        assert :test_list_changed in reasons(summary)
        assert :unbuilt_file_uncarried in reasons(summary)
      end
    end
  end

  test "keeps an unchanged file no run at the commit compiled, with what was carried into it", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    head_run(project, account, [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ])

    assert %{kind: "reported", covered_lines: 5, executable_lines: 7, gap_files_count: 0} =
             Reported.compute(project, "head")

    assert_same_from_file_changes(project)
  end

  test "counts what was carried into an unbuilt file against the executable lines it keeps", %{
    project: project,
    account: account
  } do
    # The head's run reported Text.swift with fewer executable lines than the
    # base's, as a Cargo run that loaded it from another binary does, and the
    # next commit compiled no Text.swift: it keeps the head's two lines, so of
    # the three lines carried from the base's evidence only two count.
    CoverageFixtures.seed_history(account, [CoverageFixtures.commit("next", ["head"], 2)])
    base_run(project, account)

    head_run(project, account, [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Sources/Text.swift", [0, 0]),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ])

    CoverageFixtures.seed_listing(account, "next", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    head_run(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 0], is_test: true)],
      %{git_commit_sha: "next"}
    )

    assert %{kind: "reported", covered_lines: 4, executable_lines: 5, files: files} = Reported.compute(project, "next")
    assert %{covered_lines: 2, executable_lines: 2} = files["Sources/Text.swift"]
  end

  # Cargo's line sets for an unchanged file depend on the test binaries a run
  # exported, so the full baseline and a later selective run can list
  # different lines for the same blob. A commit that ran nothing reads every
  # file through the selective run (its basis) and carries from both.
  test "carries every file of a commit that ran nothing against the line sets of its basis", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("mid", ["base"], 1),
      CoverageFixtures.commit("tip", ["mid"], 2)
    ])

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Sources/Text.swift", [1, 1, 0])],
      %{
        git_commit_sha: "base",
        test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")]),
        coverage_evidence: %{
          paths: ["Sources/Math.swift", "Sources/Text.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 2]]},
            %{
              kind: "test",
              module: "AppTests",
              suite: "TextTests",
              name: "testTrim()",
              files: [1, 0],
              lines: [[1, 2], [1, 1]]
            }
          ]
        }
      }
    )

    # Only testAdd() ran, and its binary lists a line of Math.swift the
    # baseline's binaries didn't.
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0, 1]), file("Sources/Text.swift", [0, 0, 0])],
      %{
        git_commit_sha: "mid",
        partial: true,
        skip_test_identifiers: ["AppTests/TextTests/testTrim()"],
        test_modules: modules([test_case("testAdd()", "MathTests")]),
        coverage_evidence: %{
          paths: ["Sources/Math.swift"],
          scopes: [
            %{kind: "test", module: "AppTests", suite: "MathTests", name: "testAdd()", files: [0], lines: [[1, 2, 4, 4]]}
          ]
        }
      }
    )

    CoverageFixtures.seed_listing(account, "tip", ["Sources/Math.swift", "Sources/Text.swift"])

    {:ok, %{run: impact_run}} =
      Runs.create(project, %{
        build_system: "xcode",
        head_sha: "tip",
        baseline_sha: "base",
        git_branch: "main",
        modules: [%{name: "AppTests", skipped: false}],
        changed_files: [],
        xcode: %{scheme: "App"}
      })

    {:ok, _run} =
      Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "App",
        git_branch: "main",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "tip",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        coverage_enabled: true,
        test_impact_run_id: impact_run.id,
        test_modules: []
      })

    assert %{kind: "reported", skipped_tests_count: 2, carried_tests_count: 2} =
             reported = Reported.compute(project, "tip")

    assert reasons(reported) == []
    # Math.swift: lines 1, 2 and 4 of the basis's 4; Text.swift: 1 and 2 of 3.
    assert {reported.covered_lines, reported.executable_lines} == {5, 7}
  end

  test "lists as without coverage data only the unbuilt files the reported coverage does not keep", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    paths = ["Sources/Math.swift", "Sources/Text.swift", "Sources/Untested.swift", "Tests/AppTests.swift"]
    repository_id = CoverageFixtures.seed_listing(account, "head", paths)

    head_run(project, account, [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ])

    # Text.swift is unchanged since the base, so the reported coverage keeps
    # it; no run ever measured Untested.swift.
    assert Commits.summary(project.id, "head").unmeasured_files_count == 1

    # Changed since the base, Text.swift is a gap in the reported coverage and
    # has no coverage data at the commit.
    record_listing(
      repository_id,
      "head",
      Enum.map(paths, fn
        "Sources/Text.swift" = path -> %{path: path, git_blob_id: "blob-changed", mode: 0o100644}
        path -> %{path: path, git_blob_id: "blob-" <> path, mode: 0o100644}
      end),
      files_count: length(paths)
    )

    Commits.recompute(project, "head")

    assert Commits.summary(project.id, "head").unmeasured_files_count == 2
  end

  test "an unbuilt file whose coverage came from tests the caller left out is a gap", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 0], is_test: true)],
      %{
        git_commit_sha: "head",
        partial: true,
        test_modules: modules([test_case("testAdd()", "MathTests")]),
        only_test_identifiers: ["AppTests/MathTests"]
      }
    )

    assert %{kind: "partial", covered_lines: 2, executable_lines: 7, skipped_tests_count: 0, gap_files_count: 1} =
             reported = Reported.compute(project, "head")

    # Nothing Tuist skipped is carried for what the caller left out.
    assert reasons(reported) == [:unbuilt_file_uncarried, :caller_selected_tests]
  end

  test "a scheme whose every run executed only the tests its caller selected is partial", %{
    project: project,
    account: account
  } do
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 0])], %{
      git_commit_sha: "head",
      only_test_identifiers: ["AppTests/MathTests"]
    })

    assert %{kind: "partial", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:unbuilt_file_unknown, :caller_selected_tests]
  end

  test "a scheme the caller narrowed in one run and ran whole in another is measured", %{
    project: project,
    account: account
  } do
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 0])], %{
      git_commit_sha: "head",
      only_test_identifiers: ["AppTests/MathTests"]
    })

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 0])], %{git_commit_sha: "head"})

    assert %{kind: "measured"} = Reported.compute(project, "head")
  end

  defp skipping(project, account, skips) do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests")]),
      skip_test_identifiers: skips
    })

    Reported.compute(project, "head")
  end

  test "carries the tests a skip identifier names by suite", %{project: project, account: account} do
    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} =
             skipping(project, account, ["AppTests/TextTests"])
  end

  test "carries a test a skip identifier names without its parentheses", %{project: project, account: account} do
    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} =
             skipping(project, account, ["AppTests/TextTests/testTrim"])
  end

  test "carries every test of a target a skip identifier names", %{project: project, account: account} do
    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} =
             skipping(project, account, ["AppTests"])
  end

  test "a percent-encoded skip identifier names a test whose suite holds a slash", %{project: project, account: account} do
    project = project |> Ecto.Changeset.change(build_system: :mix) |> Tuist.Repo.update!()

    CoverageFixtures.run_with_coverage(project, account, [file("lib/cart.ex", [1, 1])], %{
      git_commit_sha: "base",
      build_system: "mix",
      scheme: nil,
      test_modules: [
        %{
          name: "CartTest",
          status: "success",
          duration: 2,
          test_cases: [
            %{name: "rejects nil", test_suite_name: "add/2", status: "success", duration: 1},
            %{name: "totals", test_suite_name: "", status: "success", duration: 1}
          ]
        }
      ]
    })

    CoverageFixtures.run_with_coverage(project, account, [file("lib/cart.ex", [1, 0])], %{
      git_commit_sha: "head",
      build_system: "mix",
      scheme: nil,
      partial: true,
      test_modules: [
        %{
          name: "CartTest",
          status: "success",
          duration: 1,
          test_cases: [%{name: "totals", test_suite_name: "", status: "success", duration: 1}]
        }
      ],
      skip_test_identifiers: ["CartTest/add%2F2/rejects nil"]
    })

    # The base run collected no per-test evidence, so the skipped test is a gap.
    assert %{kind: "partial", skipped_tests_count: 1, carried_tests_count: 0} =
             reported = Reported.compute(project, "head")

    assert reasons(reported) == [:collection_off]
  end

  # A Gradle run reports its modules by project path and its suites by class,
  # and `-x :app:test` skips a whole module by identifier.
  defp gradle_runs(project, account, evidence?) do
    project = project |> Ecto.Changeset.change(build_system: :gradle) |> Tuist.Repo.update!()
    jacoco = &%{tool: "jacoco", tool_version: "0.8.16", partial: &1, files: &2}
    calc = "core/src/main/java/dev/tuist/Calc.java"
    greeter = "app/src/main/java/dev/tuist/Greeter.java"

    gradle_modules = fn names ->
      Enum.map(names, fn
        ":core" ->
          %{name: ":core", status: "success", duration: 1, test_cases: [test_case("adds()", "dev.tuist.CalcTest")]}

        ":app" ->
          %{name: ":app", status: "success", duration: 1, test_cases: [test_case("greets()", "dev.tuist.GreeterTest")]}
      end)
    end

    CoverageFixtures.run_with_coverage(project, account, [], %{
      git_commit_sha: "base",
      build_system: "gradle",
      scheme: "fixture",
      coverage: jacoco.(false, [file(calc, [1, 1]), file(greeter, [1])]),
      test_modules: gradle_modules.([":core", ":app"]),
      coverage_evidence:
        if(evidence?,
          do: %{
            paths: [calc, greeter],
            status: "collected",
            scopes: [
              %{kind: "test", module: ":core", suite: "dev.tuist.CalcTest", name: "adds()", files: [0], lines: [[1, 1]]},
              %{
                kind: "test",
                module: ":app",
                suite: "dev.tuist.GreeterTest",
                name: "greets()",
                files: [0, 1],
                lines: [[2, 2], [1, 1]]
              }
            ]
          },
          else: %{paths: [], scopes: [], status: "not_linked"}
        )
    })

    CoverageFixtures.run_with_coverage(project, account, [], %{
      git_commit_sha: "head",
      build_system: "gradle",
      scheme: "fixture",
      coverage: jacoco.(true, [file(calc, [1, 0]), file(greeter, [0])]),
      test_modules: gradle_modules.([":core"]),
      skip_test_identifiers: [":app"]
    })

    Reported.compute(project, "head")
  end

  test "carries a Gradle module the run excluded from the evidence of its tests", %{project: project, account: account} do
    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1, covered_lines: 3, executable_lines: 3} =
             gradle_runs(project, account, true)
  end

  test "a Gradle module the run excluded is a gap when no run recorded evidence of its tests", %{
    project: project,
    account: account
  } do
    assert %{kind: "partial", skipped_tests_count: 1, carried_tests_count: 0} =
             reported = gradle_runs(project, account, false)

    assert reasons(reported) == [:collection_off]
  end

  test "carries nothing for a skip identifier that names a test no ancestor ran", %{project: project, account: account} do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests")]),
      skip_test_identifiers: ["AppTests/TextTests/testGone()"]
    })

    assert %{kind: "measured", skipped_tests_count: 0} = Reported.compute(project, "head")
  end

  # The client reports only the caller's skips: a quarantined test it skipped
  # is outside the suite, so a run that skipped only it is a full run.
  test "a commit whose only skipped test is a quarantined one is measured", %{project: project, account: account} do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    assert %{kind: "measured", skipped_tests_count: 0, carried_tests_count: 0} = Reported.compute(project, "head")
  end

  test "a caller's skip beside a quarantined test carries only the caller's", %{project: project, account: account} do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([]),
      skip_test_identifiers: ["AppTests/TextTests/testTrim()"]
    })

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} = Reported.compute(project, "head")
  end

  test "a target selective testing skipped that no ancestor run executed is a gap", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    head =
      CoverageFixtures.run_with_coverage(project, account, head_files(), %{
        git_commit_sha: "head",
        test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")])
      })

    selective_testing(project, head, [{"AppTests", :miss}, {"NewKitTests", :remote}])

    assert %{kind: "partial", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:target_without_history]
  end

  describe "a target selective testing skipped that holds no tests" do
    # The baseline run built EmptyKitTests, which records no tests, under
    # `built_hash`; the head's run skipped it under `skipped_hash`.
    defp empty_target(project, account, built_hash, skipped_hash, status \\ "success") do
      base = base_run(project, account, status: status)
      selective_testing(project, base, [{"AppTests", :miss}, {"EmptyKitTests", :miss, built_hash}])

      head =
        CoverageFixtures.run_with_coverage(project, account, head_files(), %{
          git_commit_sha: "head",
          test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")])
        })

      selective_testing(project, head, [{"AppTests", :miss}, {"EmptyKitTests", :local, skipped_hash}])
      Reported.compute(project, "head")
    end

    test "leaves no gap when a passed baseline run built it under the same hash", %{
      project: project,
      account: account
    } do
      assert %{kind: "measured", gap_reasons: 0, skipped_tests_count: 0} =
               empty_target(project, account, "empty-hash", "empty-hash")
    end

    test "is a gap when the baseline run built it under another hash", %{project: project, account: account} do
      assert %{kind: "partial"} = reported = empty_target(project, account, "old-hash", "empty-hash")
      assert reasons(reported) == [:target_without_history]
    end

    test "is a gap when the baseline run that built it failed", %{project: project, account: account} do
      assert %{kind: "partial"} = reported = empty_target(project, account, "empty-hash", "empty-hash", "failure")
      assert reasons(reported) == [:target_without_history]
    end
  end

  test "ignores what selective testing skipped in a run not set up to collect coverage", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")])
    })

    # Another pipeline's test job on the same commit, without coverage.
    skipped_head(project, account, [{"AcceptanceTests", :remote}], %{scheme: "Acceptance", coverage_enabled: false})

    assert %{kind: "measured", gap_reasons: 0, skipped_tests_count: 0} = Reported.compute(project, "head")
  end

  test "still reads what selective testing skipped in a run that didn't say whether it collected coverage", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")])
    })

    skipped_head(project, account, [{"AcceptanceTests", :remote}], %{scheme: "Acceptance"})

    assert %{kind: "partial"} = reported = Reported.compute(project, "head")
    assert reasons(reported) == [:target_without_history]
  end

  test "carries a scheme skipped whole in a run set up to collect coverage", %{project: project, account: account} do
    target_only_runs(project, account, head: :none)

    skipped_head(project, account, [{"AppTests", :local, "app"}, {"TextKitTests", :local, "text"}], %{
      coverage_enabled: true
    })

    assert %{kind: "reported", skipped_tests_count: 2, carried_tests_count: 2} = Reported.compute(project, "head")
  end

  test "has no coverage for a commit whose only runs weren't set up to collect it", %{
    project: project,
    account: account
  } do
    target_only_runs(project, account, head: :none)

    skipped_head(project, account, [{"AppTests", :local, "app"}, {"TextKitTests", :local, "text"}], %{
      coverage_enabled: false
    })

    assert Reported.compute(project, "head") == nil
  end

  # base → kit → tip: the base ran App, kit only Kit, and at the tip a
  # selective App run compiled part of what the base did.
  defp scheme_split_runs(project, account, base_scheme) do
    CoverageFixtures.seed_history(account, [
      CoverageFixtures.commit("kit", ["base"], 2),
      CoverageFixtures.commit("tip", ["kit"], 3)
    ])

    base_run(project, account, scheme: base_scheme)

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Unused.swift", [0, 0])], %{
      git_commit_sha: "base",
      scheme: base_scheme
    })

    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Kit.swift", [1, 0], targets: ["Kit"])], %{
      git_commit_sha: "kit",
      scheme: "Kit"
    })

    CoverageFixtures.seed_listing(account, "tip", [
      "Sources/Math.swift",
      "Sources/Text.swift",
      "Sources/Unused.swift",
      "Sources/Kit.swift",
      "Tests/AppTests.swift"
    ])

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 0], is_test: true)],
      %{
        git_commit_sha: "tip",
        partial: true,
        test_modules: modules([test_case("testAdd()", "MathTests")]),
        skip_test_identifiers: ["AppTests/TextTests/testTrim()"]
      }
    )
  end

  test "reads the unbuilt files from the nearest ancestor that measured the commit's schemes", %{
    project: project,
    account: account
  } do
    scheme_split_runs(project, account, "App")

    # Unused.swift is only in the base's App run: nothing carried touches it.
    assert %{kind: "reported", covered_lines: 5, executable_lines: 9, gap_files_count: 0} =
             Reported.compute(project, "tip")
  end

  test "a selective commit no ancestor measured the schemes of is partial", %{project: project, account: account} do
    scheme_split_runs(project, account, "AppAll")

    # Carry reads the baseline of the commit's own scheme, so the base's
    # AppAll runs are neither a source nor what the unbuilt files are read from.
    assert %{kind: "partial", carried_tests_count: 0, gap_files_count: 1} = reported = Reported.compute(project, "tip")
    assert :unbuilt_file_unknown in reasons(reported)
  end

  test "a selective commit joins the trend with its reported coverage, and is partial with a gap", %{
    project: project,
    account: account
  } do
    CoverageFixtures.seed_history(account, [], branch_heads: [{"main", "head"}])
    base_run(project, account)
    head_run(project, account, head_files())

    for sha <- ~w(base head), do: Commits.signal_complete(project, sha)

    assert [%{git_commit_sha: "base", coverage: 71.4}, %{git_commit_sha: "head", coverage: 71.4}] =
             History.trend_points(project, "main").points

    head_run(project, account, head_files(git_blob_id: "blob-changed"))
    assert %{reported_kind: "partial"} = Commits.summary(project.id, "head")
  end

  test "a carried commit lists its files and targets, and details a file, over its reported coverage", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    head_run(project, account, [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ])

    assert {[
              %{path: "Sources/Math.swift", covered_lines: 2},
              %{path: "Sources/Text.swift", covered_lines: 3, executable_lines: 4}
            ], 2} =
             Commits.list_files(project.id, "head", 1, 10)

    assert {[%{path: "Sources/Math.swift"}], 1} = Commits.list_files(project.id, "head", 1, 10, measured: true)
    assert [%{name: "App", files_count: 2, covered_lines: 5, executable_lines: 7}] = Commits.targets(project.id, "head")

    # No run at the commit compiled Text.swift: its lines come from the run the
    # skipped test last executed in, none of them executed here.
    assert %{
             lines: [{1, 0}, {2, 0}, {3, 0}, {4, 0}],
             carried_lines: [1, 2, 3],
             covered_lines: 3,
             executable_lines: 4
           } = Commits.file_detail(project.id, "head", "Sources/Text.swift")

    assert %{carried_lines: [], covered_lines: 2} = Commits.file_detail(project.id, "head", "Sources/Math.swift")
    assert Commits.file_detail(project.id, "head", "Sources/Text.swift", measured: true) == nil
  end

  test "a carried commit's files keep their carried lines once the evidence versions they came from are pruned", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    CoverageFixtures.seed_listing(account, "head", ["Sources/Math.swift", "Sources/Text.swift", "Tests/AppTests.swift"])

    head_run(project, account, [
      file("Sources/Math.swift", [1, 1, 0]),
      file("Tests/AppTests.swift", [1, 0], is_test: true)
    ])

    # Later runs push the versions the commit carried from out of each test's
    # newest ones, deleting them with their confirmations.
    for table <- ~w(test_evidence_confirmations test_evidence_versions) do
      IngestRepo.query!("DELETE FROM #{table} WHERE project_id = {project_id:Int64}", %{project_id: project.id},
        settings: [lightweight_deletes_sync: 2]
      )
    end

    assert %{reported_kind: "reported"} = Commits.summary(project.id, "head")

    assert %{lines: [{1, 0}, {2, 0}, {3, 0}, {4, 0}], carried_lines: [1, 2, 3], covered_lines: 3} =
             Commits.file_detail(project.id, "head", "Sources/Text.swift")

    assert %{carried_lines: [], covered_lines: 2} = Commits.file_detail(project.id, "head", "Sources/Math.swift")
    assert Commits.file_detail(project.id, "head", "Sources/Missing.swift") == nil
  end

  test "is the measured figure when Tuist skipped nothing", %{project: project, account: account} do
    CoverageFixtures.run_with_coverage(project, account, [file("Sources/Math.swift", [1, 0])], %{git_commit_sha: "head"})

    assert %{kind: "measured", covered_lines: 1, executable_lines: 2} = Reported.compute(project, "head")
    assert Reported.compute(project, "unknown") == nil
  end

  # Another run of the commit's scheme, as a second pipeline runs it beside a
  # selective one: every test, or those its caller selected.
  defp other_run(project, account, attrs \\ %{}) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      [
        file("Sources/Math.swift", [1, 1, 0]),
        file("Sources/Text.swift", [1, 1, 1, 0]),
        file("Tests/AppTests.swift", [1, 1], is_test: true)
      ],
      Map.merge(
        %{
          git_commit_sha: "head",
          test_modules: modules([test_case("testAdd()", "MathTests"), test_case("testTrim()", "TextTests")])
        },
        attrs
      )
    )
  end

  defp change_tracked_file(account) do
    track_default_files()
    repository_id = CoverageFixtures.repository_id(account)
    listing = fn blob -> [%{path: "Package.resolved", git_blob_id: blob, mode: 0o100644}] end
    record_listing(repository_id, "base", listing.("one"), files_count: 1)
    record_listing(repository_id, "head", listing.("two"), files_count: 1)
  end

  test "a target selective testing skipped that another run of the commit executed is measured, whatever the commit changed",
       %{project: project, account: account} do
    base_run(project, account)
    skipped_head(project, account, [{"AppTests", :remote}])
    change_tracked_file(account)

    assert :tracked_file_changed in reasons(Reported.compute(project, "head"))

    other_run(project, account)

    assert %{kind: "measured", skipped_tests_count: 0, carried_tests_count: 0, gap_files_count: 0} =
             reported = Reported.compute(project, "head")

    assert reasons(reported) == []
  end

  test "carries only the skipped targets no other run of the commit executed", %{project: project, account: account} do
    target_only_runs(project, account, head: :skipped)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1, gap_files_count: 0} =
             Reported.compute(project, "head")
  end

  test "a skipped target another run of the commit executed is no gap when its test files changed", %{
    project: project,
    account: account
  } do
    baseline_lists_runs(project, account, [{"Tests/AppTests.swift", "blob-changed"}])
    assert :test_list_changed in reasons(Reported.compute(project, "head"))

    CoverageFixtures.run_with_coverage(
      project,
      account,
      [file("Sources/Math.swift", [1, 1, 0]), file("Tests/AppTests.swift", [1, 1], is_test: true)],
      %{git_commit_sha: "head", test_modules: modules([test_case("testAdd()", "MathTests")])}
    )

    assert %{kind: "measured"} = reported = Reported.compute(project, "head")
    assert reasons(reported) == []
  end

  test "a target another run executed only the tests its caller selected of stays skipped", %{
    project: project,
    account: account
  } do
    base_run(project, account)
    skipped_head(project, account, [{"AppTests", :remote}])

    other_run(project, account, %{
      only_test_identifiers: ["AppTests/MathTests"],
      test_modules: modules([test_case("testAdd()", "MathTests")])
    })

    # What the caller's run executed is measured; the rest of the target is carried.
    assert %{skipped_tests_count: 1, carried_tests_count: 1} = Reported.compute(project, "head")

    change_tracked_file(account)
    assert :tracked_file_changed in reasons(Reported.compute(project, "head"))
  end

  test "a test a skip identifier names that another run of the commit executed is measured, whatever the commit changed",
       %{project: project, account: account} do
    base_run(project, account)
    head_run(project, account, head_files())
    change_tracked_file(account)

    assert reasons(Reported.compute(project, "head")) == [:tracked_file_changed]

    other_run(project, account)

    assert %{kind: "measured", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == []
  end

  test "a suite the other run skipped itself stays skipped and is carried", %{project: project, account: account} do
    base_run(project, account)
    skipped_head(project, account, [{"AppTests", :remote}])

    other_run(project, account, %{
      test_modules: modules([test_case("testAdd()", "MathTests")]),
      skip_test_identifiers: ["AppTests/TextTests"]
    })

    assert %{kind: "reported", skipped_tests_count: 1, carried_tests_count: 1} = Reported.compute(project, "head")
  end

  test "a suite a skip identifier names that another run executed is measured, whatever the commit changed", %{
    project: project,
    account: account
  } do
    base_run(project, account)

    CoverageFixtures.run_with_coverage(project, account, head_files(), %{
      git_commit_sha: "head",
      test_modules: modules([test_case("testAdd()", "MathTests")]),
      skip_test_identifiers: ["AppTests/TextTests"]
    })

    change_tracked_file(account)
    assert :tracked_file_changed in reasons(Reported.compute(project, "head"))

    other_run(project, account)

    assert %{kind: "measured", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == []
  end

  test "a test a skip identifier names that another scheme's run executed is measured, whatever the commit changed",
       %{project: project, account: account} do
    base_run(project, account)
    head_run(project, account, head_files())
    change_tracked_file(account)

    assert reasons(Reported.compute(project, "head")) == [:tracked_file_changed]

    other_run(project, account, %{scheme: "Other"})

    assert %{kind: "measured", skipped_tests_count: 0} = reported = Reported.compute(project, "head")
    assert reasons(reported) == []
  end
end
