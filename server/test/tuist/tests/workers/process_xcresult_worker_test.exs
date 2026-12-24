defmodule Tuist.Tests.Workers.ProcessXcresultWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.ClickHouseRepo
  alias Tuist.Processor.XCResultParser
  alias Tuist.Processor.XCResultProcessor
  alias Tuist.Tests.TestCaseRun
  alias Tuist.Tests.Workers.BroadcastTestCreatedWorker
  alias Tuist.Tests.Workers.IngestTestReportWorker
  alias Tuist.Tests.Workers.ProcessXcresultWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @moduletag capture_log: true

  setup :verify_on_exit!

  @storage_key "tuist/tests/test-xcresult.zip"

  setup do
    %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

    project = ProjectsFixtures.project_fixture()

    {:ok, objects} = Agent.start_link(fn -> %{} end)
    stub(Tuist.Storage, :put_object, fn key, content, _actor -> Agent.update(objects, &Map.put(&1, key, content)) end)

    stub(Tuist.Storage, :get_object, fn key, _actor ->
      case Agent.get(objects, &Map.get(&1, key)) do
        nil -> {:error, :not_found}
        content -> {:ok, content}
      end
    end)

    stub(Tuist.Storage, :delete_object, fn key, _actor -> Agent.update(objects, &Map.delete(&1, key)) end)

    %{account: account, project: project, objects: objects}
  end

  # Performs the job, then the report it handed to `IngestTestReportWorker`, the way the
  # `:test_reports` queue would.
  defp process(job) do
    result = ProcessXcresultWorker.perform(job)

    for %{args: args, meta: meta} <- all_enqueued(worker: IngestTestReportWorker) do
      perform_job(IngestTestReportWorker, args, meta: meta)
    end

    result
  end

  defp job_args(test_run_id, account_id, project_id, opts \\ []) do
    base = %{
      "test_run_id" => test_run_id,
      "storage_key" => @storage_key,
      "account_id" => account_id,
      "project_id" => project_id,
      "account_handle" => Keyword.get(opts, :account_handle, "test-account"),
      "project_handle" => Keyword.get(opts, :project_handle, "test-project"),
      "is_ci" => false,
      "git_branch" => "main",
      "git_commit_sha" => "abc123",
      "git_ref" => "refs/heads/main",
      "macos_version" => "15.0",
      "xcode_version" => "16.0",
      "model_identifier" => "Mac15,3",
      "scheme" => "App"
    }

    Enum.reduce(opts, base, fn
      {:extra, extra}, acc -> Map.merge(acc, extra)
      _, acc -> acc
    end)
  end

  defp oban_job(args, attempt \\ 1, max_attempts \\ 20) do
    %Oban.Job{args: args, attempt: attempt, max_attempts: max_attempts}
  end

  defp parsed_data do
    %{
      "test_plan_name" => "AppTests",
      "status" => "success",
      "duration" => 45.2,
      "test_modules" => [
        %{
          "name" => "AppModuleTests",
          "status" => "success",
          "duration" => 30.0,
          "test_suites" => [
            %{
              "name" => "AppSuite",
              "status" => "success",
              "duration" => 30.0
            }
          ],
          "test_cases" => [
            %{
              "name" => "test_example",
              "test_suite_name" => "AppSuite",
              "status" => "success",
              "duration" => 10.0,
              "failures" => [],
              "repetitions" => [],
              "attachments" => [
                %{
                  "attachment_id" => "att-001",
                  "file_name" => "screenshot.png",
                  "repetition_number" => nil
                }
              ]
            }
          ]
        }
      ]
    }
  end

  defp parsed_data_with_failure do
    %{
      "test_plan_name" => "AppTests",
      "status" => "failure",
      "duration" => 45.2,
      "test_modules" => [
        %{
          "name" => "AppModuleTests",
          "status" => "failure",
          "duration" => 30.0,
          "test_suites" => [
            %{
              "name" => "AppSuite",
              "status" => "failure",
              "duration" => 30.0
            }
          ],
          "test_cases" => [
            %{
              "name" => "test_failing",
              "test_suite_name" => "AppSuite",
              "status" => "failure",
              "duration" => 5.0,
              "failures" => [
                %{
                  "message" => "XCTAssertTrue failed",
                  "path" => "AppTests/AppTests.swift",
                  "line_number" => 42,
                  "issue_type" => "assertion_failure"
                }
              ],
              "repetitions" => []
            }
          ]
        }
      ]
    }
  end

  @tag :tmp_dir
  test "hands the streamed coverage to the run and removes the file afterwards", %{tmp_dir: tmp_dir} do
    project = ProjectsFixtures.project_fixture()
    coverage_path = Path.join(tmp_dir, "coverage.ndjson")
    File.write!(coverage_path, "")

    parsed =
      Map.merge(parsed_data(), %{"coverage_path" => coverage_path, "coverage_partial" => true})

    expect_local_parse(parsed)

    expect(Tuist.Tests, :create_test, fn attrs ->
      assert attrs.xcode_coverage == %{path: coverage_path, partial: true, paths: []}
      assert File.exists?(coverage_path)
      {:ok, %{id: attrs.id}}
    end)

    assert :ok =
             perform_job(ProcessXcresultWorker, %{
               "test_run_id" => UUIDv7.generate(),
               "storage_key" => "key",
               "project_id" => project.id,
               "account_handle" => "acc",
               "project_handle" => "proj",
               "account_id" => project.account_id
             })

    refute File.exists?(coverage_path)
  end

  # Evidence the client left in the bundle reaches the server only through the
  # processor, so the coverage paths the client wrote into the bundle's manifest
  # scope it, as the coverage block's paths scope evidence sent inline.
  test "stores the bundle's evidence without the files outside its coverage paths", %{account: account} do
    project = ProjectsFixtures.project_fixture()
    test_run_id = UUIDv7.generate()

    evidence = %{
      "paths" => ["App/Sources/A.swift", "Backend/Sources/B.swift", "App/Generated/C.swift"],
      "scopes" => [
        %{"kind" => "test", "module" => "AppTests", "suite" => "ATests", "name" => "testA()", "files" => [0, 1, 2]}
      ]
    }

    expect_local_parse(
      Map.merge(evidence_parsed_data(), %{
        "coverage_evidence" => evidence,
        "coverage_paths" => ["App/**", "!App/Generated/**"]
      })
    )

    assert :ok = process(oban_job(job_args(test_run_id, account.id, project.id)))

    paths =
      %{id: test_run_id, project_id: project.id}
      |> CoverageFixtures.evidence_rows()
      |> Enum.map(& &1.path)

    assert paths == ["App/Sources/A.swift"]
  end

  # A current client uploads the evidence and sends the coverage block, paths included,
  # with the placeholder run; the job carries those paths to the write.
  @tag :tmp_dir
  test "stores the uploaded evidence without the files outside the request's coverage paths", %{
    account: account,
    tmp_dir: tmp_dir
  } do
    project = ProjectsFixtures.project_fixture()
    test_run_id = UUIDv7.generate()
    key = "#{project.account.name}/#{project.name}/runs/#{test_run_id}/coverage_evidence.ndjson.deflate"

    scope = %{
      "kind" => "test",
      "module" => "AppTests",
      "suite" => "ATests",
      "name" => "testA()",
      "files" => ["App/Sources/A.swift", "Backend/Sources/B.swift", "App/Generated/C.swift"]
    }

    upload = deflated(tmp_dir, JSON.encode!(scope) <> "\n")
    stub(Tuist.Storage, :get_object_size, fn ^key, _account -> {:ok, File.stat!(upload).size} end)
    stub(Tuist.Storage, :stream_object, fn ^key, _account -> File.stream!(upload, 65_536) end)
    expect_local_parse(evidence_parsed_data())

    args =
      job_args(test_run_id, account.id, project.id,
        extra: %{
          "coverage_evidence" => %{"storage_key" => key, "status" => "collected", "overlapped_tests" => []},
          "coverage_paths" => ["App/**", "!App/Generated/**"]
        }
      )

    assert :ok = process(oban_job(args))

    paths =
      %{id: test_run_id, project_id: project.id}
      |> CoverageFixtures.evidence_rows()
      |> Enum.map(& &1.path)

    assert paths == ["App/Sources/A.swift"]
  end

  # Older CLIs record no paths in the manifest: nothing is filtered.
  test "stores the whole evidence of a bundle whose manifest names no coverage paths", %{account: account} do
    project = ProjectsFixtures.project_fixture()
    test_run_id = UUIDv7.generate()

    evidence = %{
      "paths" => ["App/Sources/A.swift", "Backend/Sources/B.swift"],
      "scopes" => [
        %{"kind" => "test", "module" => "AppTests", "suite" => "ATests", "name" => "testA()", "files" => [0, 1]}
      ]
    }

    expect_local_parse(Map.put(evidence_parsed_data(), "coverage_evidence", evidence))

    assert :ok = process(oban_job(job_args(test_run_id, account.id, project.id)))

    paths =
      %{id: test_run_id, project_id: project.id}
      |> CoverageFixtures.evidence_rows()
      |> Enum.map(& &1.path)
      |> Enum.sort()

    assert paths == ["App/Sources/A.swift", "Backend/Sources/B.swift"]
  end

  for version <- [0, 1] do
    @reporting_version version
    test "version #{version} parsing preserves legacy coverage and skips immutable coverage", %{
      account: account,
      project: project
    } do
      id = Ecto.UUID.generate()
      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _path, opts ->
        assert opts[:read_coverage] == (@reporting_version == 0)
        {:ok, parsed_data()}
      end)

      expect(Tuist.Tests, :create_test, fn attrs ->
        refute attrs.coverage_enabled
        {:ok, %{id: id}}
      end)

      args =
        job_args(id, account.id, project.id,
          extra: %{"coverage_enabled" => false, "reporting_version" => @reporting_version}
        )

      assert :ok = process(oban_job(args))
    end
  end

  defp deflated(tmp_dir, ndjson) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    path = Path.join(tmp_dir, "evidence.ndjson.deflate")
    File.write!(path, [:zlib.deflate(z, ndjson), :zlib.deflate(z, "", :finish)])
    :zlib.close(z)
    path
  end

  defp evidence_parsed_data do
    %{
      "test_plan_name" => "AppTests",
      "status" => "success",
      "duration" => 5,
      "test_modules" => [
        %{
          "name" => "AppTests",
          "status" => "success",
          "duration" => 5,
          "test_suites" => [%{"name" => "ATests", "status" => "success", "duration" => 5}],
          "test_cases" => [
            %{"name" => "testA()", "test_suite_name" => "ATests", "status" => "success", "duration" => 5}
          ]
        }
      ]
    }
  end

  defp expect_local_parse(parsed) do
    expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)
    expect(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, parsed} end)
  end

  defp stress_parsed(module, suite, name, statuses) do
    %{
      "test_plan_name" => "AppTests",
      "status" => "success",
      "duration" => 1.0,
      "test_modules" => [
        %{
          "name" => module,
          "status" => "success",
          "duration" => 1.0,
          "test_suites" => [],
          "test_cases" => [
            %{
              "name" => name,
              "test_suite_name" => suite,
              "status" => "success",
              "duration" => 1,
              "failures" => [],
              "repetitions" =>
                statuses
                |> Enum.with_index(1)
                |> Enum.map(fn {status, number} ->
                  failures =
                    if status == "failure",
                      do: [
                        %{
                          "message" => "boom #{number}",
                          "path" => "A.swift",
                          "line_number" => 7,
                          "issue_type" => "assertion_failure"
                        }
                      ],
                      else: []

                  %{
                    "repetition_number" => number,
                    "name" => "Repetition #{number}",
                    "status" => status,
                    "duration" => 2,
                    "failures" => failures
                  }
                end)
            }
          ]
        }
      ]
    }
  end

  defp expect_stress_parse(main, stress) do
    expect(Tuist.Storage, :download_to_file, 2, fn _key, _path, _account -> {:ok, :done} end)
    expect(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, main} end)
    expect(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, stress} end)
  end

  describe "perform/1 with a stress bundle" do
    test "forwards the full attachment scope and distinguishes main from stress", %{account: account, project: project} do
      id = Ecto.UUID.generate()
      source = Ecto.UUID.generate()
      parent = self()
      expect(Tuist.Storage, :download_to_file, 2, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, 2, fn _path, opts ->
        assert opts[:source_test_run_id] == source
        assert opts[:shard_index] == 1
        assert opts[:shard_attempt] == 2
        assert opts[:shard_report_revision] == 3
        send(parent, {:artifact, opts[:artifact]})
        {:ok, parsed_data()}
      end)

      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: id}} end)

      args =
        job_args(id, account.id, project.id,
          extra: %{
            "source_test_run_id" => source,
            "shard_index" => 1,
            "shard_attempt" => 2,
            "shard_report_revision" => 3,
            "stress_storage_key" => "stress.zip"
          }
        )

      assert :ok = process(oban_job(args))
      assert_received {:artifact, :main}
      assert_received {:artifact, :stress}
    end

    test "attaches the gate's reruns to the test case that shares its suite, not its namesake", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      main =
        put_in(parsed_data(), ["test_modules", Access.at(0), "test_cases"], [
          %{
            "name" => "testExample",
            "test_suite_name" => "FirstTests",
            "status" => "success",
            "duration" => 1,
            "failures" => []
          },
          %{
            "name" => "testExample",
            "test_suite_name" => "SecondTests",
            "status" => "success",
            "duration" => 1,
            "failures" => []
          }
        ])

      expect_stress_parse(main, stress_parsed("AppModuleTests", "FirstTests", "testExample", ["success", "failure"]))

      expect(Tuist.Tests, :create_test, fn attrs ->
        [first, second] = hd(attrs.test_modules)["test_cases"]

        # The first pass leads, so a candidate that failed every rerun still reads as flaky.
        assert Enum.map(first["repetitions"], &{&1["repetition_number"], &1["status"], &1["source"]}) == [
                 {1, "success", "run"},
                 {2, "success", "stress"},
                 {3, "failure", "stress"}
               ]

        # The rerun's failure lives on the test case, where every other failure does.
        assert Enum.map(first["failures"], & &1["message"]) == ["boom 2"]

        assert Map.get(second, "repetitions", []) == []
        assert second["failures"] == []
        {:ok, %{id: test_run_id}}
      end)

      args =
        job_args(test_run_id, account.id, project.id, extra: %{"stress_storage_key" => "tuist/tests/stress.zip"})

      assert :ok == process(oban_job(args))
    end

    test "keeps the first pass's execution so a candidate that failed every rerun reads as flaky", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      main =
        put_in(parsed_data(), ["test_modules", Access.at(0), "test_cases"], [
          %{
            "name" => "testExample",
            "test_suite_name" => "FirstTests",
            "status" => "success",
            "duration" => 1,
            "failures" => []
          }
        ])

      expect_stress_parse(
        main,
        stress_parsed("AppModuleTests", "FirstTests", "testExample", ["failure", "failure"])
      )

      expect(Tuist.Tests, :create_test, fn attrs ->
        [test_case] = hd(attrs.test_modules)["test_cases"]
        statuses = Enum.map(test_case["repetitions"], & &1["status"])

        assert statuses == ["success", "failure", "failure"]
        assert "success" in statuses and "failure" in statuses

        {:ok, %{id: test_run_id}}
      end)

      args = job_args(test_run_id, account.id, project.id, extra: %{"stress_storage_key" => "tuist/tests/stress.zip"})
      assert :ok == process(oban_job(args))
    end

    test "numbers the reruns after the test case's own attempts", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      main =
        put_in(parsed_data(), ["test_modules", Access.at(0), "test_cases"], [
          %{
            "name" => "testExample",
            "test_suite_name" => "FirstTests",
            "status" => "success",
            "duration" => 1,
            "failures" => [],
            "repetitions" => [
              %{"repetition_number" => 1, "name" => "First Run", "status" => "failure", "duration" => 1},
              %{"repetition_number" => 2, "name" => "Retry 1", "status" => "success", "duration" => 1}
            ]
          }
        ])

      expect_stress_parse(main, stress_parsed("AppModuleTests", "FirstTests", "testExample", ["success"]))

      expect(Tuist.Tests, :create_test, fn attrs ->
        [test_case] = hd(attrs.test_modules)["test_cases"]

        assert Enum.map(test_case["repetitions"], &{&1["repetition_number"], &1["name"], Map.get(&1, "source", "run")}) ==
                 [
                   {1, "First Run", "run"},
                   {2, "Retry 1", "run"},
                   {3, "Stress 1", "stress"}
                 ]

        {:ok, %{id: test_run_id}}
      end)

      args = job_args(test_run_id, account.id, project.id, extra: %{"stress_storage_key" => "tuist/tests/stress.zip"})
      assert :ok == process(oban_job(args))
    end
  end

  describe "perform/1 success path" do
    test "adds the test run identifier to the root processing span", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      stub(OpenTelemetry.Tracer, :set_attribute, fn _key, _value -> :ok end)
      expect(OpenTelemetry.Tracer, :set_attribute, fn "test_run_id", ^test_run_id -> :ok end)
      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "downloads + parses + creates the test run", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.project_id == project.id
        assert attrs.account_id == account.id
        assert attrs.scheme == "AppTests"
        assert attrs.status == "success"
        assert attrs.duration == 45.2
        assert attrs.is_ci == false
        assert attrs.git_branch == "main"
        assert attrs.git_commit_sha == "abc123"
        assert attrs.xcode_version == "16.0"
        assert attrs.macos_version == "15.0"
        assert length(attrs.test_modules) == 1

        [module] = attrs.test_modules
        assert module["name"] == "AppModuleTests"
        assert module["status"] == "success"

        [test_case] = module["test_cases"]
        [attachment] = test_case["attachments"]
        assert attachment["attachment_id"] == "att-001"
        assert attachment["file_name"] == "screenshot.png"
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "deserializes ran_at from the persisted job arguments", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.ran_at == ~N[2026-07-21 02:59:14.935065]
        {:ok, %{id: test_run_id}}
      end)

      args =
        job_args(test_run_id, account.id, project.id, extra: %{"ran_at" => "2026-07-21T02:59:14.935065"})

      assert :ok == process(oban_job(args))
    end

    test "reports a bundle with no test modules as passed", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      # xcodebuild finished but the selection resolved to zero tests, so the
      # bundle carries a plan name and a duration and nothing else. The parser
      # calls that "skipped" vacuously, from an empty test-case list; Xcode
      # itself reports the run as passing with no issues.
      expect_local_parse(%{
        "test_plan_name" => "AppTests",
        "status" => "skipped",
        "duration" => 63_127,
        "test_modules" => [],
        "run_destinations" => [],
        "errors" => []
      })

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.status == "success"
        assert attrs.test_modules == []
        assert attrs.duration == 63_127
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "keeps a runner error failing even though it carries no test modules", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      # A target whose .xctest cannot be loaded, or a runner that cannot launch, is lifted out of
      # the test cases by the parser, so the module list is empty while the run genuinely failed.
      expect_local_parse(%{
        "test_plan_name" => "AppTests",
        "status" => "failure",
        "duration" => 12_500,
        "test_modules" => [],
        "run_destinations" => [],
        "errors" => [
          %{"target" => "AppModuleTests", "message" => "Failed to create a bundle instance."}
        ]
      })

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.status == "failure"
        assert attrs.test_modules == []
        assert [%{"target" => "AppModuleTests"}] = attrs.run_errors
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "passes failure status through unchanged", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data_with_failure())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.status == "failure"

        [module] = attrs.test_modules
        assert module["status"] == "failure"

        [test_case] = module["test_cases"]
        assert test_case["status"] == "failure"
        assert length(test_case["failures"]) == 1

        [failure] = test_case["failures"]
        assert failure["message"] == "XCTAssertTrue failed"
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "normalises xcresult platform strings into the canonical snake-case form before passing them to create_test",
         %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      parsed =
        Map.put(parsed_data(), "run_destinations", [
          %{"name" => "iPhone 17", "platform" => "iOS Simulator", "os_version" => "26.4"},
          %{"name" => "iPad", "platform" => "iPadOS Simulator", "os_version" => "26.4"},
          %{"name" => "Apple Watch", "platform" => "watchOS Simulator", "os_version" => "11.0"},
          %{"name" => "Mac", "platform" => "macOS", "os_version" => "26.3"}
        ])

      expect_local_parse(parsed)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.run_destinations == [
                 %{name: "iPhone 17", platform: "ios_simulator", os_version: "26.4"},
                 %{name: "iPad", platform: "ios_simulator", os_version: "26.4"},
                 %{name: "Apple Watch", platform: "watchos_simulator", os_version: "11.0"},
                 %{name: "Mac", platform: "macos", os_version: "26.3"}
               ]

        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "maps unrecognised platform strings to \"unknown\"", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      parsed =
        Map.put(parsed_data(), "run_destinations", [
          %{"name" => "Mystery Box", "platform" => "linuxOS", "os_version" => "1.0"}
        ])

      expect_local_parse(parsed)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert [%{platform: "unknown"}] = attrs.run_destinations
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "defaults run_destinations to an empty list when parsed data omits them", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.run_destinations == []
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "uses test_plan_name from parsed data as scheme", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.scheme == "AppTests"
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "falls back to job args scheme when test_plan_name is nil", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      parsed_without_plan_name = %{parsed_data() | "test_plan_name" => nil}
      expect_local_parse(parsed_without_plan_name)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.scheme == "App"
        {:ok, %{id: test_run_id}}
      end)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "passes ci_project_handle, build_run_id, shard_plan_id, and shard_index to create_test", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      build_run_id = Ecto.UUID.generate()
      shard_plan_id = Ecto.UUID.generate()

      extra = %{
        "ci_project_handle" => "tuist/tuist",
        "build_run_id" => build_run_id,
        "shard_plan_id" => shard_plan_id,
        "shard_index" => 2
      }

      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.ci_project_handle == "tuist/tuist"
        assert attrs.build_run_id == build_run_id
        assert attrs.shard_plan_id == shard_plan_id
        assert attrs.shard_index == 2
        {:ok, %{id: test_run_id}}
      end)

      args = job_args(test_run_id, account.id, project.id, extra: extra)
      assert :ok == process(oban_job(args))
    end
  end

  describe "perform/1 failure path" do
    test "returns an error when the parsed run can't be handed to the report writer", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      stub(Tuist.Storage, :put_object, fn _key, _content, _actor -> {:error, :unavailable} end)
      reject(&Tuist.Tests.create_test/1)

      assert {:error, :unavailable} =
               ProcessXcresultWorker.perform(oban_job(job_args(test_run_id, account.id, project.id), 1, 3))

      assert [] == all_enqueued(worker: IngestTestReportWorker)
    end

    @tag :tmp_dir
    test "returns an error when the run whose coverage it read can't be persisted", %{
      account: account,
      project: project,
      tmp_dir: tmp_dir
    } do
      test_run_id = Ecto.UUID.generate()
      coverage_path = Path.join(tmp_dir, "coverage.ndjson")
      File.write!(coverage_path, "")
      expect_local_parse(Map.put(parsed_data(), "coverage_path", coverage_path))

      expect(Tuist.Tests, :create_test, fn _attrs -> {:error, :clickhouse_unavailable} end)

      assert {:error, :clickhouse_unavailable} =
               ProcessXcresultWorker.perform(oban_job(job_args(test_run_id, account.id, project.id), 1, 3))
    end

    test "returns error when the parser fails", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _path, _opts ->
        {:error, "parse failed"}
      end)

      assert {:error, "parse failed"} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 1, 3))
    end

    test "returns error when S3 download fails", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account ->
        {:error, {:http_error, 500, "server error"}}
      end)

      assert {:error, {:http_error, 500, "server error"}} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 1, 3))
    end

    test "uses later Oban attempts to mark the test run as failed processing", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.status == "failed_processing"
        assert attrs.duration == 0
        assert attrs.test_modules == []
        {:ok, %{id: test_run_id}}
      end)

      assert {:cancel, :processing_failed} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 6, 20))

      assert_enqueued(worker: BroadcastTestCreatedWorker, args: %{"test_run_id" => test_run_id})
    end

    test "passes ci_project_handle through for failed_processing", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      extra = %{
        "ci_project_handle" => "tuist/tuist",
        "ci_run_id" => "12345",
        "ci_provider" => "github"
      }

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.status == "failed_processing"
        assert attrs.ci_project_handle == "tuist/tuist"
        {:ok, %{id: test_run_id}}
      end)

      args = job_args(test_run_id, account.id, project.id, extra: extra)
      assert {:cancel, :processing_failed} = process(oban_job(args, 6, 20))
    end

    test "snoozes finalization when the failure status cannot be persisted", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)
      expect(Tuist.Tests, :create_test, fn _attrs -> {:error, :clickhouse_unavailable} end)

      assert {:snooze, 300} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 6, 20))
    end

    test "snoozes finalization when persisting the failure status raises", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)
      expect(Tuist.Tests, :create_test, fn _attrs -> raise "ClickHouse unavailable" end)

      assert {:snooze, 300} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 6, 20))
    end

    test "snoozes finalization when the web-tier broadcast cannot be enqueued", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)
      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)
      expect(Oban, :insert, fn _changeset -> {:error, :database_unavailable} end)

      assert {:snooze, 300} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 6, 20))
    end

    test "does not mark as failed_processing on non-final attempt", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _path, _opts ->
        {:error, "parse failed"}
      end)

      reject(&Tuist.Tests.create_test/1)

      assert {:error, _} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 1, 3))
    end

    for reason <- [:bundle_invalid, :xcresult_not_found] do
      test "discards the job and marks failed_processing on the first attempt for #{inspect(reason)}", %{
        account: account,
        project: project
      } do
        test_run_id = Ecto.UUID.generate()

        expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)
        expect(XCResultProcessor, :process_local, fn _path, _opts -> {:error, unquote(reason)} end)

        expect(Tuist.Tests, :create_test, fn attrs ->
          assert attrs.id == test_run_id
          assert attrs.status == "failed_processing"
          {:ok, %{id: test_run_id}}
        end)

        assert {:cancel, unquote(reason)} =
                 process(oban_job(job_args(test_run_id, account.id, project.id), 1, 20))
      end
    end

    test "discards the job and marks failed_processing on the first attempt when the project has been deleted",
         %{account: account} do
      test_run_id = Ecto.UUID.generate()
      deleted_project_id = 999_999_999

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.status == "failed_processing"
        assert attrs.project_id == deleted_project_id
        {:ok, %{id: test_run_id}}
      end)

      assert {:cancel, :project_not_found} =
               process(oban_job(job_args(test_run_id, account.id, deleted_project_id), 1, 20))
    end

    test "discards the job and marks failed_processing when the project is deleted while the bundle is parsed",
         %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _path, _opts ->
        Tuist.Projects.delete_project(project)
        {:ok, parsed_data()}
      end)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.status == "failed_processing"
        {:ok, %{id: test_run_id}}
      end)

      assert {:cancel, :project_not_found} =
               ProcessXcresultWorker.perform(oban_job(job_args(test_run_id, account.id, project.id), 1, 20))

      assert [] == all_enqueued(worker: IngestTestReportWorker)
    end
  end

  describe "perform/1 parse timeouts" do
    test "retries the first parse timeout", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)
      expect(XCResultProcessor, :process_local, fn _path, _opts -> {:error, :parse_timeout} end)

      reject(&Tuist.Tests.create_test/1)

      assert {:error, :parse_timeout} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 1, 20))
    end

    test "stops replaying the bundle once the retry also times out", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)
      expect(XCResultProcessor, :process_local, fn _path, _opts -> {:error, :parse_timeout} end)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.status == "failed_processing"
        {:ok, %{id: test_run_id}}
      end)

      assert {:cancel, :parse_timeout} =
               process(oban_job(job_args(test_run_id, account.id, project.id), 2, 20))
    end
  end

  describe "job timeouts" do
    @job_timeout_error "** (Oban.TimeoutError) Tuist.Tests.Workers.ProcessXcresultWorker timed out after 1500000ms"

    # Lifeline (config/runtime.exs) puts an executing job back after 30
    # minutes while the first copy keeps running, so a longer job runs twice.
    test "times a job out before Lifeline would run it a second time" do
      assert ProcessXcresultWorker.timeout(%Oban.Job{}) < to_timeout(minute: 30)
    end

    test "processes the bundle again after one timeout", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      job = oban_job(job_args(test_run_id, account.id, project.id), 2, 20)
      job = %{job | errors: [%{"attempt" => 1, "error" => @job_timeout_error}]}

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)
      expect(XCResultProcessor, :process_local, fn _path, _opts -> {:error, :parse_failed} end)
      reject(&Tuist.Tests.create_test/1)

      assert {:error, :parse_failed} = process(job)
    end

    test "marks the run failed without downloading it again after a second timeout", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      job = oban_job(job_args(test_run_id, account.id, project.id), 3, 20)

      job = %{
        job
        | errors: [
            %{"attempt" => 1, "error" => @job_timeout_error},
            %{"attempt" => 2, "error" => @job_timeout_error}
          ]
      }

      reject(&Tuist.Storage.download_to_file/3)

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.id == test_run_id
        assert attrs.status == "failed_processing"
        {:ok, %{id: test_run_id}}
      end)

      assert {:cancel, :job_timeout} = process(job)
    end
  end

  describe "backoff/1" do
    test "spaces processing retries and enters finalization immediately after the fifth failure" do
      assert [30, 120, 300, 600, 1] ==
               Enum.map(1..5, fn attempt ->
                 ProcessXcresultWorker.backoff(%Oban.Job{attempt: attempt, max_attempts: 20})
               end)
    end

    test "waits out the in-flight parses before retrying a timeout" do
      job = %Oban.Job{
        attempt: 1,
        max_attempts: 20,
        errors: [%{"attempt" => 1, "error" => "** (Oban.PerformError) ... failed with {:error, :parse_timeout}"}]
      }

      assert 900 == ProcessXcresultWorker.backoff(job)
    end

    test "waits out the in-flight parses before retrying a job that timed out" do
      job = %Oban.Job{
        attempt: 1,
        max_attempts: 20,
        errors: [
          %{
            "attempt" => 1,
            "error" => "** (Oban.TimeoutError) Tuist.Tests.Workers.ProcessXcresultWorker timed out after 1500000ms"
          }
        ]
      }

      assert 900 == ProcessXcresultWorker.backoff(job)
    end

    test "keeps the transient ladder for failures that are not parse timeouts" do
      job = %Oban.Job{
        attempt: 1,
        max_attempts: 20,
        errors: [%{"attempt" => 1, "error" => "** (Oban.PerformError) ... failed with {:error, :bundle_invalid}"}]
      }

      assert 30 == ProcessXcresultWorker.backoff(job)
    end
  end

  describe "perform/1 hand-off to the report writer" do
    test "leaves the write to the :test_reports job", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())
      reject(&Tuist.Tests.create_test/1)

      vcs_params = %{"git_commit_sha" => "abc123", "project_id" => project.id}
      args = test_run_id |> job_args(account.id, project.id) |> Map.put("vcs_comment_params", vcs_params)

      assert :ok == ProcessXcresultWorker.perform(oban_job(args))

      assert [%{queue: "test_reports", args: report_args, meta: report_meta}] =
               all_enqueued(worker: IngestTestReportWorker)

      assert report_args["test_run_id"] == test_run_id
      assert report_args["report_id"] == test_run_id
      assert report_meta["vcs_comment_params"] == vcs_params
      assert report_meta["failed_processing"]["storage_key"] == @storage_key
      refute Map.has_key?(report_meta["failed_processing"], "vcs_comment_params")
      # The run isn't written yet, so there is nothing to broadcast.
      assert [] == all_enqueued(worker: BroadcastTestCreatedWorker)
    end

    test "writes the run with the evidence the client uploaded", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      key = "test-account/test-project/runs/#{test_run_id}/coverage_evidence.ndjson.deflate"
      # A bundle from an older client can still carry evidence; the uploaded one is the run's.
      expect_local_parse(Map.put(parsed_data(), "coverage_evidence", %{"paths" => ["Stale.swift"], "scopes" => []}))

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.coverage_evidence == %{
                 storage_key: key,
                 overlapped_tests: [%{"module" => "AppModuleTests", "suite" => "AppSuite", "name" => "test_example"}],
                 status: "collected"
               }

        assert attrs.xcode_coverage == nil
        {:ok, %{id: test_run_id}}
      end)

      args =
        job_args(test_run_id, account.id, project.id,
          extra: %{
            "coverage_evidence" => %{
              "storage_key" => key,
              "overlapped_tests" => [%{"module" => "AppModuleTests", "suite" => "AppSuite", "name" => "test_example"}],
              "status" => "collected"
            }
          }
        )

      assert :ok == process(oban_job(args))
    end

    test "writes the evidence an older client's bundle carries", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      evidence = %{"paths" => ["App.swift"], "scopes" => []}
      expect_local_parse(Map.put(parsed_data(), "coverage_evidence", evidence))

      expect(Tuist.Tests, :create_test, fn attrs ->
        assert attrs.coverage_evidence == evidence
        {:ok, %{id: test_run_id}}
      end)

      assert :ok == process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "names each shard's report after its own upload", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()
      stub(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, parsed_data()} end)
      stub(Tuist.Storage, :download_to_file, fn _key, _path, _actor -> {:ok, :done} end)

      for {shard_index, source} <- [{0, Ecto.UUID.generate()}, {1, Ecto.UUID.generate()}] do
        args =
          job_args(test_run_id, account.id, project.id,
            extra: %{"shard_index" => shard_index, "source_test_run_id" => source, "shard_attempt" => 1}
          )

        assert :ok == ProcessXcresultWorker.perform(oban_job(args))
      end

      report_ids = for %{args: args} <- all_enqueued(worker: IngestTestReportWorker), do: args["report_id"]
      assert length(Enum.uniq(report_ids)) == 2
      assert Enum.all?(report_ids, &String.ends_with?(&1, "-1-0"))
    end
  end

  describe "perform/1 VCS comment refresh" do
    test "enqueues VCS comment after successful processing when vcs_comment_params present", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)

      vcs_params = %{
        "git_commit_sha" => "abc123",
        "git_ref" => "refs/pull/1/merge",
        "git_remote_url_origin" => "https://github.com/tuist/tuist",
        "project_id" => project.id
      }

      expect(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn params ->
        assert params["git_commit_sha"] == "abc123"
        assert params["git_ref"] == "refs/pull/1/merge"
        assert params["git_remote_url_origin"] == "https://github.com/tuist/tuist"
        assert params["project_id"] == project.id
        {:ok, %{}}
      end)

      args =
        test_run_id
        |> job_args(account.id, project.id)
        |> Map.put("vcs_comment_params", vcs_params)

      assert :ok == process(oban_job(args))
    end

    test "does not enqueue VCS comment when vcs_comment_params not present", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()
      expect_local_parse(parsed_data())

      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)
      reject(&Tuist.VCS.enqueue_vcs_pull_request_comment/1)

      assert :ok ==
               process(oban_job(job_args(test_run_id, account.id, project.id)))
    end

    test "does not enqueue VCS comment on failed processing", %{
      account: account,
      project: project
    } do
      test_run_id = Ecto.UUID.generate()

      reject(&Tuist.Storage.download_to_file/3)
      reject(&XCResultProcessor.process_local/2)

      expect(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)
      reject(&Tuist.VCS.enqueue_vcs_pull_request_comment/1)

      vcs_params = %{
        "git_commit_sha" => "abc123",
        "git_ref" => "refs/pull/1/merge",
        "project_id" => project.id
      }

      args =
        test_run_id
        |> job_args(account.id, project.id)
        |> Map.put("vcs_comment_params", vcs_params)

      assert {:cancel, :processing_failed} = process(oban_job(args, 6, 20))
    end
  end

  describe "concurrent shard workers" do
    test "writes each shard to a distinct temp path", %{account: account, project: project} do
      # Two workers for the same merged test_run_id (one per shard) must
      # not race on the same temp file. Otherwise a concurrent download
      # can clobber the bundle another worker is still reading.
      test_run_id = Ecto.UUID.generate()

      paths = :ets.new(:paths, [:set, :public])

      stub(Tuist.Storage, :download_to_file, fn _key, path, _account ->
        :ets.insert(paths, {path, true})
        {:ok, :done}
      end)

      stub(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, parsed_data()} end)
      stub(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)

      args_0 =
        job_args(test_run_id, account.id, project.id, extra: %{"shard_index" => 0})

      args_1 =
        job_args(test_run_id, account.id, project.id, extra: %{"shard_index" => 1})

      assert :ok == process(oban_job(args_0))
      assert :ok == process(oban_job(args_1))

      keys = paths |> :ets.tab2list() |> Enum.map(&elem(&1, 0))

      assert Enum.all?(keys, &(Path.basename(&1) =~ "xcresult_#{test_run_id}_"))
      assert length(Enum.uniq(keys)) == 2
    end

    test "uses invocation-local paths even for non-sharded runs", %{account: account, project: project} do
      test_run_id = Ecto.UUID.generate()

      parent = self()

      stub(Tuist.Storage, :download_to_file, fn _key, path, _account ->
        send(parent, {:download_path, path})
        {:ok, :done}
      end)

      stub(XCResultProcessor, :process_local, fn _path, _opts -> {:ok, parsed_data()} end)
      stub(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: test_run_id}} end)

      args = job_args(test_run_id, account.id, project.id)
      assert :ok == process(oban_job(args))

      assert_received {:download_path, path}
      assert Path.basename(path) =~ "xcresult_#{test_run_id}_"
    end

    test "overlapping attempts and revisions cannot overwrite or remove each other's archives", %{
      account: account,
      project: project
    } do
      id = Ecto.UUID.generate()
      parent = self()

      stub(Tuist.Storage, :download_to_file, fn key, path, _account ->
        File.write!(path, key)
        {:ok, :done}
      end)

      stub(XCResultProcessor, :process_local, fn path, opts ->
        expected = "#{opts[:shard_attempt]}:#{opts[:shard_report_revision]}"
        send(parent, {:parsing, self(), path})
        receive do: (:continue -> :ok)
        assert File.read!(path) == expected
        {:ok, parsed_data()}
      end)

      stub(Tuist.Tests, :create_test, fn _attrs -> {:ok, %{id: id}} end)

      tasks =
        for {attempt, revision} <- [{1, 0}, {2, 0}, {2, 1}] do
          args =
            job_args(id, account.id, project.id,
              extra: %{
                "shard_index" => 0,
                "shard_attempt" => attempt,
                "shard_report_revision" => revision,
                "storage_key" => "#{attempt}:#{revision}"
              }
            )

          Task.async(fn -> process(oban_job(args)) end)
        end

      parsing =
        for _ <- tasks do
          assert_receive {:parsing, pid, path}, 5_000
          {pid, path}
        end

      assert length(Enum.uniq_by(parsing, &elem(&1, 1))) == 3
      Enum.each(parsing, fn {pid, _} -> send(pid, :continue) end)
      Enum.each(tasks, fn task -> assert :ok = Task.await(task, 15_000) end)
      Enum.each(parsing, fn {_, path} -> refute File.exists?(path) end)
    end
  end

  describe "uniqueness across shards" do
    test "new attempts and corrections enqueue while exact retries deduplicate", %{account: account, project: project} do
      id = Ecto.UUID.generate()

      jobs =
        for {attempt, revision} <- [{1, 0}, {2, 0}, {2, 1}] do
          args =
            job_args(id, account.id, project.id,
              extra: %{"shard_index" => 0, "shard_attempt" => attempt, "shard_report_revision" => revision}
            )

          args |> ProcessXcresultWorker.new() |> Oban.insert!()
        end

      assert length(Enum.uniq_by(jobs, & &1.id)) == 3

      retry_args =
        job_args(id, account.id, project.id,
          extra: %{"shard_index" => 0, "shard_attempt" => 2, "shard_report_revision" => 0}
        )

      duplicate = retry_args |> ProcessXcresultWorker.new() |> Oban.insert!()
      assert duplicate.conflict?
      assert duplicate.id == Enum.at(jobs, 1).id
    end

    test "different shard_index values are treated as distinct jobs" do
      test_run_id = Ecto.UUID.generate()

      shard_0 =
        ProcessXcresultWorker.new(%{
          "test_run_id" => test_run_id,
          "storage_key" => "runs/shard-0/result_bundle.zip",
          "account_id" => 1,
          "shard_index" => 0
        })

      shard_1 =
        ProcessXcresultWorker.new(%{
          "test_run_id" => test_run_id,
          "storage_key" => "runs/shard-1/result_bundle.zip",
          "account_id" => 1,
          "shard_index" => 1
        })

      assert shard_0.changes.unique.keys == [:test_run_id, :shard_index, :shard_attempt, :shard_report_revision]
      assert shard_1.changes.unique.keys == [:test_run_id, :shard_index, :shard_attempt, :shard_report_revision]
    end
  end

  describe "perform/1 with a crashed test case" do
    @tag :tmp_dir
    test "stores the parsed crash report linked to its uploaded .ips attachment", %{
      account: account,
      project: project,
      tmp_dir: tmp_dir
    } do
      test_run_id = Ecto.UUID.generate()
      ips_path = Path.join(tmp_dir, "App-2026-11-02-101500.ips")
      File.write!(ips_path, "ips")
      frames = "0  libsystem_kernel.dylib  __pthread_kill + 8\n1  AppTests  AppTests.testCrash() + 52"

      expect(Tuist.Storage, :download_to_file, fn _key, path, _account ->
        {:ok, _} = :zip.create(~c"#{path}", [{~c"Test.xcresult/Info.plist", "plist"}])
        {:ok, :done}
      end)

      expect(XCResultParser, :parse, fn _xcresult_path, _root_dir ->
        {:ok,
         %{
           "test_plan_name" => "AppTests",
           "status" => "failure",
           "duration" => 1500,
           "test_modules" => [
             %{
               "name" => "AppTests",
               "status" => "failure",
               "duration" => 1500,
               "test_suites" => [%{"name" => "CrashTests", "status" => "failure", "duration" => 1500}],
               "test_cases" => [
                 %{
                   "name" => "testCrash",
                   "test_suite_name" => "CrashTests",
                   "status" => "failure",
                   "duration" => 1500,
                   "failures" => [
                     %{"message" => "Crash: AppTests (12345) at __pthread_kill", "issue_type" => "error_thrown"}
                   ],
                   "attachments" => [
                     %{"file_path" => ips_path, "file_name" => "App-2026-11-02-101500.ips", "repetition_number" => nil}
                   ],
                   "crash_report" => %{
                     "exception_type" => "EXC_CRASH",
                     "signal" => "SIGABRT",
                     "exception_subtype" => "KERN_INVALID_ADDRESS",
                     "file_path" => ips_path,
                     "triggered_thread_frames" => frames
                   }
                 }
               ]
             }
           ]
         }}
      end)

      expect(Tuist.Storage, :upload_file, fn ^ips_path, _key, :system, _opts -> {:ok, :uploaded} end)

      assert :ok == process(oban_job(job_args(test_run_id, account.id, project.id)))

      [test_case_run_id] =
        ClickHouseRepo.all(from(r in TestCaseRun, where: r.test_run_id == ^test_run_id, select: r.id))

      {:ok, test_case_run} =
        Tuist.Tests.get_test_case_run_by_id(test_case_run_id, preload: [crash_report: :test_case_run_attachment])

      assert %{
               exception_type: "EXC_CRASH",
               signal: "SIGABRT",
               exception_subtype: "KERN_INVALID_ADDRESS",
               triggered_thread_frames: ^frames,
               test_case_run_attachment: %{file_name: "App-2026-11-02-101500.ips", test_case_run_id: ^test_case_run_id}
             } = test_case_run.crash_report
    end
  end
end
