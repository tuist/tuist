defmodule Tuist.Processor.XCResultProcessorTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Processor.XCResultParser
  alias Tuist.Processor.XCResultProcessor
  alias Tuist.Processor.XCResultTempDirs

  defp handle_multipart_request(op, opts \\ %{}) do
    case op do
      %{http_method: :post, resource: "uploads"} ->
        {:ok, %{body: %{upload_id: "test-upload-id"}}}

      %{http_method: :put, params: %{"partNumber" => n, "uploadId" => _}} ->
        case Map.get(opts, :on_part) do
          nil -> {:ok, %{headers: [{"ETag", "etag-#{n}"}]}}
          fun -> fun.(n)
        end

      %{http_method: :post, params: %{"uploadId" => _}} ->
        {:ok, %{}}

      %{http_method: :delete, params: %{"uploadId" => _}} ->
        case Map.get(opts, :on_abort) do
          nil -> {:ok, %{}}
          fun -> fun.()
        end
    end
  end

  setup :verify_on_exit!

  setup do
    stub(Tuist.Environment, :s3_bucket_name, fn -> "tuist" end)
    :ok
  end

  defp create_xcresult_zip do
    temp_dir =
      Path.join(
        System.tmp_dir!(),
        "xcresult_test_fixture_#{:erlang.unique_integer([:positive])}"
      )

    File.mkdir_p!(temp_dir)

    zip_path = Path.join(temp_dir, "fixture.zip")

    {:ok, _} =
      :zip.create(
        ~c"#{zip_path}",
        [{~c"Test.xcresult/Info.plist", "fake-plist-content"}]
      )

    {temp_dir, zip_path}
  end

  describe "process_local/2" do
    test "returns parsed data on successful processing" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      parsed_data = %{"tests" => [%{"name" => "testExample", "status" => "passed"}]}

      expect(XCResultParser, :parse, fn xcresult_path, _root_dir ->
        assert String.ends_with?(xcresult_path, "Test.xcresult")
        {:ok, parsed_data}
      end)

      assert {:ok, ^parsed_data} = XCResultProcessor.process_local(fixture_zip)
    end

    test "returns error when the parse fails" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn _xcresult_path, _root_dir ->
        {:error, "parse failed"}
      end)

      assert {:error, {:parse_failed, "parse failed"}} =
               XCResultProcessor.process_local(fixture_zip)
    end

    test "classifies native error codes independently of the diagnostic message" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      for {code, expected} <- [{"missing_object", :bundle_invalid}, {"parse_timeout", :parse_timeout}],
          message <- ["A different diagnostic\nwith \"quotes\" and \\paths", "xcresult parsing timed out"] do
        expect(XCResultParser, :parse, fn _xcresult_path, _root_dir ->
          {:error, JSON.encode!(%{"code" => code, "error" => message})}
        end)

        assert {:error, ^expected} = XCResultProcessor.process_local(fixture_zip)
      end
    end

    test "keeps legacy and unknown parser failures retryable" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      legacy_message =
        "The command 'xcresulttool get test-results tests' terminated unsuccessfully:\nError: item missing for id 0~example=="

      failures = [
        {legacy_message, legacy_message},
        {JSON.encode!(%{"error" => legacy_message}), legacy_message},
        {~s({"error": "#{legacy_message}"}), ~s({"error": "#{legacy_message}"})}
      ]

      failures =
        failures ++
          for code <- ["command_failed", "parse_failed", "future_error"] do
            message = "xcresult parsing timed out: a diagnostic cannot override an explicit code"
            {JSON.encode!(%{"code" => code, "error" => message}), message}
          end

      for {reason, message} <- failures do
        expect(XCResultParser, :parse, fn _xcresult_path, _root_dir -> {:error, reason} end)

        assert {:error, {:parse_failed, ^message}} = XCResultProcessor.process_local(fixture_zip)
      end
    end

    test "collapses a parse timeout to a stable reason regardless of bundle path" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn xcresult_path, _root_dir ->
        {:error, JSON.encode!(%{"error" => "xcresult parsing timed out after 600s at #{xcresult_path}"})}
      end)

      assert {:error, :parse_timeout} = XCResultProcessor.process_local(fixture_zip)
    end

    test "strips the bundle path out of a non-timeout parse failure" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn xcresult_path, _root_dir ->
        {:error,
         JSON.encode!(%{
           "error" => "Failed to decode xcresult test-results at #{xcresult_path}: dataCorrupted"
         })}
      end)

      assert {:error, {:parse_failed, message}} = XCResultProcessor.process_local(fixture_zip)

      assert message == "Failed to decode xcresult test-results at <xcresult>: dataCorrupted"
      refute message =~ "xcresult_test_fixture_"
    end

    test "logs the original message with the path it stripped" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn xcresult_path, _root_dir ->
        {:error, JSON.encode!(%{"error" => "xcresult parsing timed out after 600s at #{xcresult_path}"})}
      end)

      log = capture_log(fn -> XCResultProcessor.process_local(fixture_zip) end)

      assert log =~ "xcresult parse failed at"
      assert log =~ "Test.xcresult"
    end

    @tag :tmp_dir
    test "only leaves the coverage manifest for the parser when asked to read coverage", %{tmp_dir: tmp_dir} do
      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/tuist_coverage_manifest.json", "{}"}
          ]
        )

      manifest_seen = fn read_coverage ->
        expect(XCResultParser, :parse, fn xcresult_path, _root_dir ->
          send(self(), {:manifest, File.exists?(Path.join(xcresult_path, "tuist_coverage_manifest.json"))})
          {:ok, %{"test_modules" => []}}
        end)

        {:ok, _} = XCResultProcessor.process_local(to_string(fixture_zip), read_coverage: read_coverage)
        assert_receive {:manifest, seen}
        seen
      end

      refute manifest_seen.(false)
      assert manifest_seen.(true)
    end

    @tag :tmp_dir
    test "returns the coverage paths the bundle's manifest records", %{tmp_dir: tmp_dir} do
      parse = fn name, manifest ->
        {:ok, zip} =
          :zip.create(~c"#{Path.join(tmp_dir, name)}", [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/tuist_coverage_manifest.json", manifest}
          ])

        expect(XCResultParser, :parse, fn _xcresult_path, _root_dir -> {:ok, %{"test_modules" => []}} end)
        {:ok, parsed} = XCResultProcessor.process_local(to_string(zip), read_coverage: true)
        parsed["coverage_paths"]
      end

      assert parse.("scoped.zip", ~s({"paths":["App/**","!App/Generated/**"]})) == ["App/**", "!App/Generated/**"]
      # Older CLIs, and a mangled manifest, scope nothing.
      assert parse.("older.zip", ~s({"root_directories":[],"partial":false,"files":[]})) == nil
      assert parse.("invalid.zip", "{") == nil
    end

    test "moves the coverage the parser streamed out of the job's directory" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn _xcresult_path, root_dir ->
        path = Path.join(root_dir, "tuist_coverage.ndjson")
        File.write!(path, ~s({"path":"Sources/A.swift"}\n))
        {:ok, %{"test_modules" => [], "coverage_path" => path, "coverage_partial" => true, "coverage_file_count" => 1}}
      end)

      assert {:ok, %{"coverage_path" => relocated, "coverage_partial" => true}} =
               XCResultProcessor.process_local(fixture_zip, read_coverage: true)

      on_exit(fn -> File.rm(relocated) end)
      assert File.read!(relocated) == ~s({"path":"Sources/A.swift"}\n)

      # A job killed before it removes the file leaves it to the sweep.
      swept_dir = Path.join(fixture_dir, "swept")
      File.mkdir_p!(swept_dir)
      File.cp!(relocated, Path.join(swept_dir, Path.basename(relocated)))
      later = System.os_time(:millisecond) + XCResultTempDirs.max_age_ms() + 2000
      assert XCResultTempDirs.sweep(swept_dir, later) == 1
      refute String.contains?(relocated, Path.basename(fixture_dir))
    end

    test "logs why the coverage could not be read and keeps the parsed tests" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :parse, fn _xcresult_path, _root_dir ->
        {:ok, %{"test_modules" => [], "coverage_error" => "xcresult parsing timed out after 300s"}}
      end)

      log =
        capture_log(fn ->
          assert {:ok, %{"test_modules" => []}} = XCResultProcessor.process_local(fixture_zip)
        end)

      assert log =~ "xcresult coverage could not be read: xcresult parsing timed out after 300s"
    end

    @tag :tmp_dir
    test "applies quarantine marking from quarantined_tests.json", %{tmp_dir: tmp_dir} do
      quarantined_tests = [
        %{"target" => "AppTests", "class" => "Suite", "method" => "testA()"}
      ]

      quarantine_json = JSON.encode!(quarantined_tests)

      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/quarantined_tests.json", quarantine_json}
          ]
        )

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "AppTests",
            "test_cases" => [
              %{"name" => "testA()", "test_suite_name" => "Suite", "status" => "failed"},
              %{"name" => "testB()", "test_suite_name" => "Suite", "status" => "passed"}
            ]
          }
        ]
      }

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok, parsed_data}
      end)

      {:ok, result} = XCResultProcessor.process_local(to_string(fixture_zip))
      [module] = result["test_modules"]
      [case_a, case_b] = module["test_cases"]

      assert case_a["is_quarantined"] == true
      assert case_b["is_quarantined"] == false
    end

    @tag :tmp_dir
    test "fails once when quarantined_tests.json inflates past what the server can hold", %{tmp_dir: tmp_dir} do
      {:ok, fixture_zip} =
        :zip.create(~c"#{Path.join(tmp_dir, "fixture.zip")}", [
          {~c"Test.xcresult/Info.plist", "fake"},
          {~c"Test.xcresult/quarantined_tests.json", :binary.copy(" ", 16 * 1024 * 1024 + 1)}
        ])

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, %{"test_modules" => []}} end)
      assert {:error, :bundle_invalid} = XCResultProcessor.process_local(to_string(fixture_zip))
    end

    @tag :tmp_dir
    test "matches a nested suite by its innermost name, as older CLIs write it", %{tmp_dir: tmp_dir} do
      quarantined_tests = [%{"target" => "AppTests", "class" => "Inner", "method" => "testA()"}]

      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/quarantined_tests.json", JSON.encode!(quarantined_tests)}
          ]
        )

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "AppTests",
            "test_cases" => [
              %{"name" => "testA()", "test_suite_name" => "Outer/Inner", "status" => "failed"},
              %{"name" => "testA()", "test_suite_name" => "Inner/Deeper", "status" => "failed"}
            ]
          }
        ]
      }

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      {:ok, result} = XCResultProcessor.process_local(to_string(fixture_zip))
      [module] = result["test_modules"]
      [nested, deeper] = module["test_cases"]

      assert nested["is_quarantined"] == true
      assert deeper["is_quarantined"] == false
    end

    @tag :tmp_dir
    test "demotes run status to success when every failing test is quarantined", %{
      tmp_dir: tmp_dir
    } do
      quarantined_tests = [
        %{"target" => "AppTests", "class" => "Suite", "method" => "testFlaky()"}
      ]

      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/quarantined_tests.json", JSON.encode!(quarantined_tests)}
          ]
        )

      parsed_data = %{
        "status" => "failure",
        "test_modules" => [
          %{
            "name" => "AppTests",
            "test_cases" => [
              %{"name" => "testStable()", "test_suite_name" => "Suite", "status" => "success"},
              %{"name" => "testFlaky()", "test_suite_name" => "Suite", "status" => "failure"}
            ]
          }
        ]
      }

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      {:ok, result} = XCResultProcessor.process_local(to_string(fixture_zip))

      assert result["status"] == "success"
      [module] = result["test_modules"]
      [stable, flaky] = module["test_cases"]
      assert stable["status"] == "success"
      assert flaky["status"] == "failure"
      assert flaky["is_quarantined"] == true
    end

    @tag :tmp_dir
    test "keeps run status as failure when at least one failing test is not quarantined", %{
      tmp_dir: tmp_dir
    } do
      quarantined_tests = [
        %{"target" => "AppTests", "class" => "Suite", "method" => "testFlaky()"}
      ]

      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [
            {~c"Test.xcresult/Info.plist", "fake"},
            {~c"Test.xcresult/quarantined_tests.json", JSON.encode!(quarantined_tests)}
          ]
        )

      parsed_data = %{
        "status" => "failure",
        "test_modules" => [
          %{
            "name" => "AppTests",
            "test_cases" => [
              %{"name" => "testFlaky()", "test_suite_name" => "Suite", "status" => "failure"},
              %{"name" => "testReal()", "test_suite_name" => "Suite", "status" => "failure"}
            ]
          }
        ]
      }

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      {:ok, result} = XCResultProcessor.process_local(to_string(fixture_zip))

      assert result["status"] == "failure"
    end

    test "returns parsed data unchanged when no quarantined_tests.json" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "AppTests",
            "test_cases" => [
              %{"name" => "testA()", "test_suite_name" => "Suite", "status" => "passed"}
            ]
          }
        ]
      }

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok, parsed_data}
      end)

      {:ok, result} = XCResultProcessor.process_local(fixture_zip)
      [module] = result["test_modules"]
      [case_a] = module["test_cases"]

      refute Map.has_key?(case_a, "is_quarantined")
    end

    test "uploads attachments to S3 when handles are provided" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      attachment_file = Path.join(fixture_dir, "screenshot.png")
      File.write!(attachment_file, "fake-png-data")

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "Module",
            "test_cases" => [
              %{
                "name" => "test_example",
                "attachments" => [
                  %{
                    "file_path" => attachment_file,
                    "file_name" => "screenshot.png",
                    "repetition_number" => nil
                  }
                ]
              }
            ]
          }
        ]
      }

      stub(ExAws, :request, fn op, _config -> handle_multipart_request(op) end)

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok, parsed_data}
      end)

      opts = [
        test_run_id: "run-123",
        account_handle: "MyOrg",
        project_handle: "MyProject"
      ]

      assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)

      [module] = result["test_modules"]
      [test_case] = module["test_cases"]
      [attachment] = test_case["attachments"]
      assert attachment["attachment_id"]
      assert attachment["file_name"] == "screenshot.png"
      refute Map.has_key?(attachment, "file_path")
    end

    test "links a crash report to the id of the uploaded .ips it was parsed from" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)
      stub(Tuist.Storage, :upload_file, fn _path, _key, :system, _opts -> {:ok, :uploaded} end)

      screenshot_path = Path.join(fixture_dir, "screenshot.png")
      ips_path = Path.join(fixture_dir, "crash.ips")
      File.write!(screenshot_path, "png")
      File.write!(ips_path, "ips")

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok,
         %{
           "test_modules" => [
             %{
               "name" => "Module",
               "test_cases" => [
                 %{
                   "name" => "test_crash",
                   "attachments" => [
                     %{"file_path" => screenshot_path, "file_name" => "screenshot.png"},
                     %{"file_path" => ips_path, "file_name" => "crash.ips"}
                   ],
                   "crash_report" => %{
                     "exception_type" => "EXC_CRASH",
                     "signal" => "SIGABRT",
                     "file_path" => ips_path,
                     "triggered_thread_frames" => "0  libsystem_kernel.dylib  __pthread_kill + 8"
                   }
                 }
               ]
             }
           ]
         }}
      end)

      opts = [test_run_id: "run-123", account_handle: "org", project_handle: "project"]
      assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)

      [module] = result["test_modules"]
      [test_case] = module["test_cases"]
      ips_attachment = Enum.find(test_case["attachments"], &(&1["file_name"] == "crash.ips"))

      assert test_case["crash_report"] == %{
               "exception_type" => "EXC_CRASH",
               "signal" => "SIGABRT",
               "triggered_thread_frames" => "0  libsystem_kernel.dylib  __pthread_kill + 8",
               "attachment_id" => ips_attachment["attachment_id"]
             }
    end

    test "drops a crash report whose .ips could not be uploaded" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)
      stub(Tuist.Storage, :upload_file, fn _path, _key, :system, _opts -> {:error, :unavailable} end)

      ips_path = Path.join(fixture_dir, "crash.ips")
      File.write!(ips_path, "ips")

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok,
         %{
           "test_modules" => [
             %{
               "name" => "Module",
               "test_cases" => [
                 %{
                   "name" => "test_crash",
                   "attachments" => [%{"file_path" => ips_path, "file_name" => "crash.ips"}],
                   "crash_report" => %{"exception_type" => "EXC_CRASH", "file_path" => ips_path}
                 }
               ]
             }
           ]
         }}
      end)

      opts = [test_run_id: "run-123", account_handle: "org", project_handle: "project"]

      capture_log(fn ->
        assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)
        [module] = result["test_modules"]
        [test_case] = module["test_cases"]
        assert test_case["attachments"] == []
        refute Map.has_key?(test_case, "crash_report")
      end)
    end

    test "skips attachments whose file name is not a single key segment" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)
      test_pid = self()

      stub(Tuist.Storage, :upload_file, fn _path, key, :system, _opts ->
        send(test_pid, {:uploaded, key})
        {:ok, :uploaded}
      end)

      file_names = ["screenshot.png", "../../../../victim/app/screenshot.png", "nested/name.png", ".."]

      attachments =
        file_names
        |> Enum.with_index()
        |> Enum.map(fn {file_name, index} ->
          path = Path.join(fixture_dir, "attachment-#{index}")
          File.write!(path, "data")
          %{"file_path" => path, "file_name" => file_name}
        end)

      expect(XCResultParser, :parse, fn _path, _root ->
        {:ok,
         %{
           "test_modules" => [
             %{"name" => "Module", "test_cases" => [%{"name" => "test_example", "attachments" => attachments}]}
           ]
         }}
      end)

      opts = [test_run_id: "run-123", account_handle: "org", project_handle: "project"]

      capture_log(fn ->
        assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)
        [module] = result["test_modules"]
        [test_case] = module["test_cases"]
        assert Enum.map(test_case["attachments"], & &1["file_name"]) == ["screenshot.png"]
      end)

      assert_received {:uploaded, key}
      assert String.starts_with?(key, "org/project/tests/runs/run-123/attachments/")
      assert String.ends_with?(key, "/screenshot.png")
      refute_received {:uploaded, _}
    end

    test "native module order cannot change attachment identities or reorder legacy payloads" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)
      stub(Tuist.Storage, :upload_file, fn _path, _key, :system, _opts -> {:ok, :uploaded} end)

      parsed = fn names, root ->
        modules =
          Enum.map(names, fn name ->
            path = Path.join(root, name <> ".png")
            File.write!(path, name)

            %{
              "name" => name,
              "test_suites" => Enum.map(names, &%{"name" => &1}),
              "test_cases" => [
                %{"name" => "test_one", "attachments" => [%{"file_path" => path, "file_name" => name <> ".png"}]}
              ]
            }
          end)

        {:ok, %{"test_modules" => modules}}
      end

      expect(XCResultParser, :parse, fn _path, root -> parsed.(["B", "A"], root) end)
      expect(XCResultParser, :parse, fn _path, root -> parsed.(["A", "B"], root) end)
      opts = [test_run_id: "run", account_handle: "org", project_handle: "project"]
      assert {:ok, first} = XCResultProcessor.process_local(fixture_zip, opts)
      assert {:ok, replay} = XCResultProcessor.process_local(fixture_zip, opts)

      attachments = fn data ->
        Map.new(data["test_modules"], fn module ->
          {module["name"], hd(module["test_cases"])["attachments"]}
        end)
      end

      assert attachments.(first) == attachments.(replay)
      assert Enum.map(first["test_modules"], & &1["name"]) == ["B", "A"]
      assert Enum.map(replay["test_modules"], & &1["name"]) == ["A", "B"]
    end

    test "attachment identities and storage keys survive fresh exports and preserve occurrences" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)
      parent = self()

      stub(Tuist.Storage, :upload_file, fn path, key, :system, _opts ->
        assert File.read!(path) == "attachment"
        send(parent, {:uploaded, key})
        {:ok, :uploaded}
      end)

      stub(XCResultParser, :parse, fn _path, root ->
        path = Path.join(root, "screenshot.png")
        File.write!(path, "attachment")
        attachment = %{"file_path" => path, "file_name" => "screenshot.png"}

        {:ok,
         %{
           "test_modules" => [
             %{
               "name" => "Tests",
               "test_cases" => [%{"name" => "test_one", "attachments" => [attachment, attachment]}]
             }
           ]
         }}
      end)

      opts = [test_run_id: "run", source_test_run_id: "upload", account_handle: "org", project_handle: "project"]
      assert {:ok, first} = XCResultProcessor.process_local(fixture_zip, opts)
      assert_receive {:uploaded, first_key}
      assert_receive {:uploaded, second_key}
      refute first_key == second_key

      assert {:ok, replay} = XCResultProcessor.process_local(fixture_zip, Enum.reverse(opts))
      assert replay == first
      assert_receive {:uploaded, replay_key}
      assert_receive {:uploaded, replay_second_key}
      assert MapSet.new([replay_key, replay_second_key]) == MapSet.new([first_key, second_key])

      assert {:ok, correction} = XCResultProcessor.process_local(fixture_zip, opts ++ [shard_report_revision: 1])
      refute correction == first

      stress_opts = opts ++ [artifact: :stress, shard_index: 0, shard_attempt: 1]
      assert {:ok, stress} = XCResultProcessor.process_local(fixture_zip, stress_opts)
      assert {:ok, stress_replay} = XCResultProcessor.process_local(fixture_zip, stress_opts)
      assert stress == stress_replay
      refute stress == first

      assert {:ok, next_attempt} =
               XCResultProcessor.process_local(fixture_zip, Keyword.put(stress_opts, :shard_attempt, 2))

      refute next_attempt == stress

      assert {:ok, next_source} =
               XCResultProcessor.process_local(
                 fixture_zip,
                 Keyword.put(stress_opts, :source_test_run_id, "another-upload")
               )

      refute next_source == stress
    end

    test "uploads an empty part for zero-byte attachments" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      attachment_file = Path.join(fixture_dir, "empty.log")
      File.write!(attachment_file, "")

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "Module",
            "test_cases" => [
              %{
                "name" => "test_example",
                "attachments" => [
                  %{
                    "file_path" => attachment_file,
                    "file_name" => "empty.log",
                    "repetition_number" => nil
                  }
                ]
              }
            ]
          }
        ]
      }

      stub(ExAws, :request, fn op, _config -> handle_multipart_request(op) end)

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      opts = [
        test_run_id: "run-123",
        account_handle: "MyOrg",
        project_handle: "MyProject"
      ]

      assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)

      [module] = result["test_modules"]
      [test_case] = module["test_cases"]
      [attachment] = test_case["attachments"]
      assert attachment["attachment_id"]
      assert attachment["file_name"] == "empty.log"
    end

    test "retries part upload on transient ExAws error before succeeding" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      attachment_file = Path.join(fixture_dir, "screenshot.png")
      File.write!(attachment_file, "fake-png-data")

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "Module",
            "test_cases" => [
              %{
                "name" => "test_example",
                "attachments" => [
                  %{
                    "file_path" => attachment_file,
                    "file_name" => "screenshot.png",
                    "repetition_number" => nil
                  }
                ]
              }
            ]
          }
        ]
      }

      attempts = start_supervised!({Agent, fn -> 0 end})

      on_part = fn n ->
        case Agent.get_and_update(attempts, &{&1 + 1, &1 + 1}) do
          1 -> {:error, :timeout}
          _ -> {:ok, %{headers: [{"ETag", "etag-#{n}"}]}}
        end
      end

      stub(ExAws, :request, fn op, _config -> handle_multipart_request(op, %{on_part: on_part}) end)

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      opts = [
        test_run_id: "run-123",
        account_handle: "MyOrg",
        project_handle: "MyProject"
      ]

      assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)

      [module] = result["test_modules"]
      [test_case] = module["test_cases"]
      [attachment] = test_case["attachments"]
      assert attachment["attachment_id"]
      assert Agent.get(attempts, & &1) == 2
    end

    test "aborts multipart upload and drops attachment after retries are exhausted" do
      {fixture_dir, fixture_zip} = create_xcresult_zip()
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      attachment_file = Path.join(fixture_dir, "screenshot.png")
      File.write!(attachment_file, "fake-png-data")

      parsed_data = %{
        "test_modules" => [
          %{
            "name" => "Module",
            "test_cases" => [
              %{
                "name" => "test_example",
                "attachments" => [
                  %{
                    "file_path" => attachment_file,
                    "file_name" => "screenshot.png",
                    "repetition_number" => nil
                  }
                ]
              }
            ]
          }
        ]
      }

      counters = start_supervised!({Agent, fn -> %{part: 0, abort: 0} end})

      on_part = fn _n ->
        Agent.update(counters, &%{&1 | part: &1.part + 1})
        {:error, :timeout}
      end

      on_abort = fn ->
        Agent.update(counters, &%{&1 | abort: &1.abort + 1})
        {:ok, %{}}
      end

      stub(
        ExAws,
        :request,
        fn op, _config -> handle_multipart_request(op, %{on_part: on_part, on_abort: on_abort}) end
      )

      expect(XCResultParser, :parse, fn _path, _root -> {:ok, parsed_data} end)

      opts = [
        test_run_id: "run-123",
        account_handle: "MyOrg",
        project_handle: "MyProject"
      ]

      capture_log(fn ->
        assert {:ok, result} = XCResultProcessor.process_local(fixture_zip, opts)

        [module] = result["test_modules"]
        [test_case] = module["test_cases"]
        assert test_case["attachments"] == []
      end)

      state = Agent.get(counters, & &1)
      assert state.part == 3
      assert state.abort == 1
    end

    test "dispatches to the AppleArchive extractor when the downloaded payload is not PKZIP" do
      # AppleArchive LZFSE-compressed streams start with the "bvx" prefix; any
      # non-PKZIP header routes through `XCResultParser.decompress_archive`.
      fixture_dir =
        Path.join(
          System.tmp_dir!(),
          "xcresult_aar_fixture_#{:erlang.unique_integer([:positive])}"
        )

      File.mkdir_p!(fixture_dir)
      fixture_path = Path.join(fixture_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      parsed_data = %{"tests" => [%{"name" => "testAar", "status" => "passed"}]}

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        File.mkdir_p!(Path.join(temp_dir, "Test.xcresult"))
        File.write!(Path.join([temp_dir, "Test.xcresult", "Info.plist"]), "fake-plist")
        :ok
      end)

      expect(XCResultParser, :parse, fn xcresult_path, _root ->
        assert String.ends_with?(xcresult_path, "Test.xcresult")
        {:ok, parsed_data}
      end)

      assert {:ok, ^parsed_data} = XCResultProcessor.process_local(fixture_path)
    end

    test "treats temp dir as the bundle when archive lacks an .xcresult wrapper" do
      fixture_dir =
        Path.join(
          System.tmp_dir!(),
          "xcresult_legacy_fixture_#{:erlang.unique_integer([:positive])}"
        )

      File.mkdir_p!(fixture_dir)
      fixture_path = Path.join(fixture_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      parsed_data = %{"tests" => [%{"name" => "testLegacy", "status" => "passed"}]}

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        File.write!(Path.join(temp_dir, "Info.plist"), "fake-plist")
        File.mkdir_p!(Path.join(temp_dir, "Data"))
        :ok
      end)

      expect(XCResultParser, :parse, fn xcresult_path, _root ->
        assert File.exists?(Path.join(xcresult_path, "Info.plist"))
        {:ok, parsed_data}
      end)

      assert {:ok, ^parsed_data} = XCResultProcessor.process_local(fixture_path)
    end

    test "finds the bundle when it is wrapped in a non-.xcresult directory (per-scheme xcodebuild output)" do
      # Xcode 26 no longer creates the `result-bundle` → `result-bundle.xcresult`
      # symlink for `-resultBundlePath` targets without an extension. Combined
      # with the CLI's per-scheme naming (`schemeResultBundlePath/1`), a
      # multi-scheme test run archives the bundle as `result-bundle-<Scheme>/`
      # instead of `<name>.xcresult/`. The bundle inside is a valid xcresult;
      # only the wrapping directory's name differs. Reproduced from the Life360
      # run `eb0b24fc-…`: the archive extracts to `result-bundle-Life360/` with
      # `Info.plist` nested inside, and `xcresulttool` parses it happily.
      fixture_dir =
        Path.join(
          System.tmp_dir!(),
          "xcresult_per_scheme_fixture_#{:erlang.unique_integer([:positive])}"
        )

      File.mkdir_p!(fixture_dir)
      fixture_path = Path.join(fixture_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      parsed_data = %{"tests" => [%{"name" => "testPerScheme", "status" => "passed"}]}

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        bundle_dir = Path.join(temp_dir, "result-bundle-Life360")
        File.mkdir_p!(bundle_dir)
        File.write!(Path.join(bundle_dir, "Info.plist"), "fake-plist")
        File.mkdir_p!(Path.join(bundle_dir, "Data"))
        :ok
      end)

      expect(XCResultParser, :parse, fn xcresult_path, _root ->
        assert String.ends_with?(xcresult_path, "result-bundle-Life360")
        assert File.exists?(Path.join(xcresult_path, "Info.plist"))
        {:ok, parsed_data}
      end)

      assert {:ok, ^parsed_data} = XCResultProcessor.process_local(fixture_path)
    end

    @tag :tmp_dir
    test "removes what the parser exports for every archive shape, and keeps it apart from the upload", %{
      tmp_dir: tmp_dir
    } do
      for {shape, prefix} <- [root: "", wrapped: "Test.xcresult/", nested: "result-bundle-App/"] do
        {:ok, fixture_zip} =
          :zip.create(~c"#{Path.join(tmp_dir, "#{shape}.zip")}", [
            {~c"#{prefix}Info.plist", "fake-plist"},
            {~c"tuist_coverage.ndjson", "uploaded"}
          ])

        export_name = "xcresult-attachments-#{shape}-#{System.unique_integer([:positive])}"
        on_exit(fn -> File.rm_rf(Path.join(System.tmp_dir!(), export_name)) end)

        expect(XCResultParser, :parse, fn xcresult_path, output_dir ->
          assert File.exists?(Path.join(xcresult_path, "Info.plist"))
          refute File.exists?(Path.join(output_dir, "tuist_coverage.ndjson")), "#{shape} shares the upload's directory"

          export_dir = Path.join(output_dir, export_name)
          File.mkdir_p!(export_dir)
          File.write!(Path.join(export_dir, "screenshot.png"), "attachment")
          send(self(), {:export_dir, export_dir})
          {:ok, %{"test_modules" => []}}
        end)

        assert {:ok, _} = XCResultProcessor.process_local(to_string(fixture_zip))
        assert_received {:export_dir, export_dir}
        refute File.exists?(export_dir), "#{shape} left its attachments at #{export_dir}"
      end
    end

    @tag :tmp_dir
    test "logs temp_dir contents when extraction yields no recognizable bundle", %{tmp_dir: tmp_dir} do
      fixture_path = Path.join(tmp_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        File.write!(Path.join(temp_dir, "stray.txt"), "no plist, no xcresult")
        :ok
      end)

      log =
        capture_log(fn ->
          assert {:error, :xcresult_not_found} = XCResultProcessor.process_local(fixture_path)
        end)

      assert log =~ "xcresult bundle not found after extraction"
      assert log =~ "stray.txt"
    end

    test "surfaces decompression failures for AppleArchive payloads" do
      fixture_dir =
        Path.join(
          System.tmp_dir!(),
          "xcresult_aar_failure_#{:erlang.unique_integer([:positive])}"
        )

      File.mkdir_p!(fixture_dir)
      fixture_path = Path.join(fixture_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)
      on_exit(fn -> File.rm_rf(fixture_dir) end)

      expect(XCResultParser, :decompress_archive, fn _archive_path, _temp_dir, _max_bytes, _max_entries ->
        {:error, "decompression failed"}
      end)

      assert {:error, "decompression failed"} = XCResultProcessor.process_local(fixture_path)
    end

    @tag :tmp_dir
    test "returns :bundle_invalid when the .xcresult bundle has no Info.plist", %{tmp_dir: tmp_dir} do
      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [{~c"Test.xcresult/quarantined_tests.json", "[]"}]
        )

      reject(&XCResultParser.parse/2)

      assert {:error, :bundle_invalid} = XCResultProcessor.process_local(to_string(fixture_zip))
    end

    # A bundle named to break out of shell quoting never reaches the parser,
    # and the error is one the worker does not retry.
    @tag :tmp_dir
    test "returns :bundle_invalid when an entry name holds shell metacharacters", %{tmp_dir: tmp_dir} do
      {:ok, fixture_zip} =
        :zip.create(
          ~c"#{Path.join(tmp_dir, "fixture.zip")}",
          [{~c"x'$(id>pwned)'.xcresult/Info.plist", "plist"}]
        )

      reject(&XCResultParser.parse/2)

      assert {:error, :bundle_invalid} = XCResultProcessor.process_local(to_string(fixture_zip))
    end

    @tag :tmp_dir
    test "returns :bundle_invalid for an AppleArchive bundle named with shell metacharacters", %{tmp_dir: tmp_dir} do
      fixture_path = Path.join(tmp_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        bundle = Path.join(temp_dir, "x$(id>pwned).xcresult")
        File.mkdir_p!(bundle)
        File.write!(Path.join(bundle, "Info.plist"), "plist")
        :ok
      end)

      reject(&XCResultParser.parse/2)

      assert {:error, :bundle_invalid} = XCResultProcessor.process_local(fixture_path)
    end

    @tag :tmp_dir
    test "returns :bundle_invalid when the AppleArchive holds an entry that is not a file or directory, or a path twice",
         %{tmp_dir: tmp_dir} do
      fixture_path = Path.join(tmp_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)

      for failure <- [
            ~s({"code":"unsupported_entry","error":"archive entry b.xcresult/link is a link, not a file or directory","path":"b.xcresult/link"}),
            ~s({"code":"duplicate_entry","error":"archive entry b.xcresult/x appears more than once","path":"b.xcresult/x"})
          ] do
        expect(XCResultParser, :decompress_archive, fn _archive_path, _temp_dir, _max_bytes, _max_entries ->
          {:error, failure}
        end)

        reject(&XCResultParser.parse/2)

        assert {:error, :bundle_invalid} = XCResultProcessor.process_local(fixture_path)
      end
    end

    @tag :tmp_dir
    test "hands the worker the extraction limits and fails once when the AppleArchive passes them",
         %{tmp_dir: tmp_dir} do
      fixture_path = Path.join(tmp_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)

      expect(XCResultParser, :decompress_archive, fn _archive_path, _temp_dir, max_bytes, max_entries ->
        assert max_bytes == 16 * 1024 * 1024 * 1024
        assert max_entries == 500_000
        {:error, ~s({"code":"archive_too_large","error":"archive extracts past the size or entry limit"})}
      end)

      reject(&XCResultParser.parse/2)

      assert {:error, :archive_too_large} = XCResultProcessor.process_local(fixture_path)
    end

    @tag :tmp_dir
    test "removes its temp directory even when an entry denies its owner access", %{tmp_dir: tmp_dir} do
      fixture_path = Path.join(tmp_dir, "fixture.aar")
      File.write!(fixture_path, <<0x62, 0x76, 0x78, 0x32, "fake-aar-body">>)
      parsed_data = %{"tests" => []}

      expect(XCResultParser, :decompress_archive, fn _archive_path, temp_dir, _max_bytes, _max_entries ->
        data_dir = Path.join([temp_dir, "Test.xcresult", "Data"])
        File.mkdir_p!(data_dir)
        File.write!(Path.join([temp_dir, "Test.xcresult", "Info.plist"]), "fake-plist")
        File.write!(Path.join(data_dir, "object"), "object")
        send(self(), {:temp_dir, temp_dir})

        on_exit(fn ->
          File.chmod(data_dir, 0o755)
          File.rm_rf(temp_dir)
        end)

        :ok
      end)

      # A directory its owner cannot read keeps a plain `File.rm_rf` from emptying it.
      expect(XCResultParser, :parse, fn xcresult_path, _root ->
        File.chmod!(Path.join(xcresult_path, "Data"), 0o000)
        {:ok, parsed_data}
      end)

      assert {:ok, ^parsed_data} = XCResultProcessor.process_local(fixture_path)

      assert_received {:temp_dir, temp_dir}
      refute File.exists?(temp_dir)
    end

    test "cleans up temp directory even when processing fails" do
      missing_path = Path.join(System.tmp_dir!(), "definitely-not-an-archive-#{:erlang.unique_integer([:positive])}")

      temp_dirs_before =
        System.tmp_dir!()
        |> Path.join("tuist_xcresult_processor_*")
        |> Path.wildcard()

      assert {:error, _} = XCResultProcessor.process_local(missing_path)

      temp_dirs_after =
        System.tmp_dir!()
        |> Path.join("tuist_xcresult_processor_*")
        |> Path.wildcard()

      new_dirs = temp_dirs_after -- temp_dirs_before
      assert new_dirs == []
    end
  end
end
