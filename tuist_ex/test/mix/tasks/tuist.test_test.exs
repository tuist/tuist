defmodule Mix.Tasks.Tuist.TestTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Tuist.Test, as: Task
  alias TuistEx.Analytics.Coverage

  test "takes the same command line as mix test, keeping only its own options" do
    assert {[url: "https://tuist.example", retries: 2],
            ["test/a_test.exs:12", "--trace", "--only", "slow"]} =
             Task.split_args([
               "test/a_test.exs:12",
               "--url",
               "https://tuist.example",
               "--trace",
               "--retries=2",
               "--only",
               "slow"
             ])
  end

  test "separates shard preparation, prepared-build and variant options" do
    assert {[prepare_only: true, scheme: "clickhouse-current"], ["--trace"]} =
             Task.split_args(["--prepare-only", "--scheme", "clickhouse-current", "--trace"])

    assert {[no_download: true], ["test/a_test.exs"]} =
             Task.split_args(["--no-download", "test/a_test.exs"])
  end

  test "a shard records at the scope its plan's branch rules chose, unless the run set one itself" do
    strategy = [tuist: [selective_testing: [strategy: :coverage]]]
    unset = fn _name -> nil end
    shard = &%{"test_impact_run_id" => "run", "coverage_scope" => &1}

    # The project's own scope would be `test`: the shard read's wins.
    assert Task.shard_selection([], shard.("run"), strategy, unset)[:coverage_scope] == :run
    assert Task.shard_selection([], shard.("test"), [tuist: []], unset)[:coverage_scope] == :test
    assert Task.shard_selection([], shard.(nil), strategy, unset)[:coverage_scope] == :test
    # A scope a newer server adds is ignored, as if there were none.
    assert Task.shard_selection([], shard.("file"), strategy, unset)[:coverage_scope] == :test

    explicit = fn
      "TUIST_TEST_COVERAGE_SCOPE" -> "test"
      _name -> nil
    end

    assert Task.shard_selection([], shard.("run"), strategy, explicit)[:coverage_scope] == :test
  end

  test "preparation and prepared-build execution require a shard and cannot be combined" do
    assert :ok = Task.validate_shard_options([], nil)
    assert :ok = Task.validate_shard_options([prepare_only: true], 0)
    assert :ok = Task.validate_shard_options([no_download: true], 0)

    for options <- [[prepare_only: true], [no_download: true]] do
      assert_raise Mix.Error, ~r/require a shard index/, fn ->
        Task.validate_shard_options(options, nil)
      end
    end

    assert_raise Mix.Error, ~r/cannot be combined/, fn ->
      Task.validate_shard_options([prepare_only: true, no_download: true], 0)
    end
  end

  test "still accepts the `--` separator older versions required" do
    assert {[url: "https://tuist.example"], ["--trace"]} =
             Task.split_args(["--url", "https://tuist.example", "--", "--trace"])
  end

  test "parses --project when no forwarded args are given" do
    assert {[project: "acme/widgets"], []} = Task.split_args(["--project", "acme/widgets"])
  end

  test "rejects an own option without a usable value" do
    assert_raise Mix.Error, ~r/--retries expects a number/, fn ->
      Task.split_args(["--retries", "many"])
    end

    assert_raise Mix.Error, ~r/--project expects a value/, fn ->
      Task.split_args(["--project"])
    end
  end

  test "retries are off unless asked for, by flag first and then the environment" do
    assert Task.retries([], fn _ -> nil end) == 0
    assert Task.retries([retries: 2], fn _ -> "5" end) == 2
    assert Task.retries([], fn "TUIST_TEST_RETRIES" -> "3" end) == 3
    assert Task.retries([], fn "TUIST_TEST_RETRIES" -> "nope" end) == 0
  end

  test "adds the analytics formatter to the configured ones, once" do
    formatter = TuistEx.Analytics.ExUnitFormatter

    assert Task.formatters([ExUnit.CLIFormatter]) == [ExUnit.CLIFormatter, formatter]
    assert Task.formatters([ExUnit.CLIFormatter, formatter]) == [ExUnit.CLIFormatter, formatter]
  end

  test "unsigned CI and coverage runs never collect or upload Git history" do
    script = ~S"""
    Mix.start()
    Mix.env(:test)

    # Keep coverage local to the fixture without instrumenting shared build files.
    Mix.Project.in_project(:tuist_ex, File.cwd!(), [test_coverage: [tool: :custom]], fn _ ->
      {:ok, _} = Application.ensure_all_started(:mimic)
      Code.require_file("test/test_helper.exs")
      ExUnit.configure(autorun: false)

      defmodule UnsignedHistoryRegression do
        use ExUnit.Case, async: false

        test "the task skips history work" do
          Mimic.set_mimic_global()
          owner = self()

          Mimic.stub(TuistEx.Auth, :network_publishing?, fn _ -> true end)
          Mimic.stub(TuistEx.Analytics.GitHistory, :enabled?, fn _ -> true end)
          Mimic.stub(TuistEx.Analytics.GitHistory, :collect, fn _, _, _, _ ->
            send(owner, :history_attempted)
            %{history: nil}
          end)

          for function <- [:publish, :upload_listing] do
            Mimic.stub(TuistEx.Analytics.GitHistory, function, fn _, _ ->
              send(owner, :history_attempted)
              []
            end)
          end

          Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, _ ->
            send(owner, :tests_ran)
            :ok
          end)

          for args <- [[], ["--cover"], ["--retries", "1"]] do
            Mix.Tasks.Tuist.Test.run(args)
            receive do
              :tests_ran -> :ok
            after
              0 -> raise "the test task did not run"
            end
          end

          receive do
            :history_attempted -> raise "unsigned reporting attempted Git history work"
          after
            0 -> IO.puts("unsigned history isolation verified")
          end
        end
      end

      if ExUnit.run().failures != 0, do: System.halt(1)
    end)
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    {output, status} =
      System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
        stderr_to_stdout: true,
        env: [{"TUIST_SHARD_INDEX", ""}, {"TUIST_EX_RETRY_RESULTS", ""}]
      )

    assert status == 0, output
    assert output =~ "unsigned history isolation verified"
  end

  test "invalid configuration, raised probes and slow probes never prevent local tests" do
    script = ~S"""
    Mix.start()
    Mix.env(:test)

    Mix.Project.in_project(:tuist_ex, File.cwd!(), [test_coverage: [tool: :custom]], fn _ ->
      {:ok, _} = Application.ensure_all_started(:mimic)
      Code.require_file("test/test_helper.exs")
      ExUnit.configure(autorun: false)

      defmodule ReportingProbeIsolationRegression do
        use ExUnit.Case, async: false

        test "mode detection is isolated and bounded once per invocation" do
          Mimic.set_mimic_global()
          owner = self()
          Mimic.stub(TuistEx.Analytics.GitHistory, :enabled?, fn _ -> false end)
          Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, _ ->
            send(owner, :tests_ran)
            :ok
          end)

          for args <- [["--cover"], ["--retries", "1"]] do
            Mix.Tasks.Tuist.Test.run(["--url", "not-a-url"] ++ args)
            assert_received :tests_ran
          end

          for behavior <- [:raise, :timeout] do
            Mimic.stub(TuistEx.Auth, :network_publishing?, fn _ ->
              send(owner, {:probe, behavior})
              case behavior do
                :raise -> raise File.Error, reason: :eacces, action: "read", path: "credentials"
                :timeout -> Process.sleep(:infinity)
              end
            end)

            args = if behavior == :raise, do: ["--cover"], else: ["--retries", "1"]
            Mix.Tasks.Tuist.Test.run(args)
            assert_received {:probe, ^behavior}
            refute_received {:probe, ^behavior}
            assert_received :tests_ran
          end
          IO.puts("reporting probe isolation verified")
        end
      end

      if ExUnit.run().failures != 0, do: System.halt(1)
    end)
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    {output, status} =
      System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
        stderr_to_stdout: true,
        env: [
          {"TUIST_SHARD_INDEX", ""},
          {"TUIST_EX_RETRY_RESULTS", ""},
          {"CI", "true"},
          {"TUIST_URL", nil}
        ]
      )

    assert status == 0, output
    assert output =~ "reporting probe isolation verified"
  end

  test "does not retry a run whose failed tests all timed out" do
    script = ~S"""
    Mix.start()
    Mix.env(:test)

    Mix.Project.in_project(:tuist_ex, File.cwd!(), [test_coverage: [tool: :custom]], fn _ ->
      {:ok, _} = Application.ensure_all_started(:mimic)
      Code.require_file("test/test_helper.exs")
      Mimic.copy(TuistEx.Analytics.Subprocess)
      ExUnit.configure(autorun: false)

      defmodule TimedOutRetryRegression do
        use ExUnit.Case, async: false

        test "the task retries only failures that did not time out" do
          Mimic.set_mimic_global()
          owner = self()

          Mimic.stub(TuistEx.Auth, :network_publishing?, fn _ -> true end)
          Mimic.stub(TuistEx.Analytics.GitHistory, :enabled?, fn _ -> false end)

          Mimic.stub(TuistEx.Analytics.HTTP, :submit_test_run, fn payload, _opts ->
            send(owner, {:submitted, payload})
            :ok
          end)

          Mimic.stub(TuistEx.Analytics.Subprocess, :run, fn _mix, _args, _env ->
            send(owner, :retried)
            1
          end)

          for {timed_out?, retried?} <- [{true, false}, {false, true}] do
            Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, _ ->
              run = %{test_modules: [], status: "failure"}
              payload = if timed_out?, do: Map.put(run, :timed_out, true), else: run
              send(self(), {:deferred_test_run, {payload, [], false}})
              Mix.raise(~s("mix test" failed))
            end)

            output =
              ExUnit.CaptureIO.capture_io(fn ->
                assert_raise Mix.Error, fn -> Mix.Tasks.Tuist.Test.run(["--retries", "1", "--raise"]) end
              end)

            assert output =~ "every one of them timed out" == timed_out?
            assert_received {:submitted, payload}
            refute Map.has_key?(payload, :timed_out)

            if retried?, do: assert_received(:retried), else: refute_received(:retried)
          end

          IO.puts("timed out retry skip verified")
        end
      end

      if ExUnit.run().failures != 0, do: System.halt(1)
    end)
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    {output, status} =
      System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
        stderr_to_stdout: true,
        env: [{"TUIST_SHARD_INDEX", ""}, {"TUIST_EX_RETRY_RESULTS", ""}]
      )

    assert status == 0, output
    assert output =~ "timed out retry skip verified"
  end

  test "passes a run whose only failures are muted tests, and leaves skipped tests out" do
    script = ~S"""
    Mix.start()
    Mix.env(:test)

    Mix.Project.in_project(:tuist_ex, File.cwd!(), [test_coverage: [tool: :custom]], fn _ ->
      {:ok, _} = Application.ensure_all_started(:mimic)
      Code.require_file("test/test_helper.exs")
      Mimic.copy(TuistEx.Analytics.Subprocess)
      ExUnit.configure(autorun: false)

      defmodule QuarantineRegression do
        use ExUnit.Case, async: false

        test "the task applies the project's quarantine" do
          Mimic.set_mimic_global()
          owner = self()

          Mimic.stub(TuistEx.Auth, :network_publishing?, fn _ -> false end)
          Mimic.stub(TuistEx.Analytics.GitHistory, :enabled?, fn _ -> false end)

          Mimic.stub(TuistEx.Analytics.Quarantine, :fetch, fn _ ->
            {:ok,
             %TuistEx.Analytics.Quarantine{
               muted: MapSet.new([{"CartTest", "", "flakes"}]),
               skipped: MapSet.new([{"CartTest", "add/2", "hangs"}])
             }}
          end)

          Mimic.stub(TuistEx.Analytics.HTTP, :submit_test_run, fn payload, _opts ->
            send(owner, {:submitted, payload})
            :ok
          end)

          Mimic.stub(TuistEx.Analytics.Subprocess, :run, fn _mix, args, _env ->
            send(owner, {:retried, args})
            1
          end)

          # A module that failed outside its tests, such as an `on_exit` from
          # `setup_all` raising, fails the run whatever the muted tests did.
          for {failed, module_failed?, passes?} <- [
                {["flakes"], false, true},
                {["flakes", "breaks"], false, false},
                {[], true, false},
                {["flakes"], true, false}
              ] do
            Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, args ->
              send(owner, {:args, args})
              cases = Enum.map(failed, &%{name: &1, status: "failure", duration: 1})
              status = if failed == [], do: "success", else: "failure"
              module = %{name: "CartTest", status: status, duration: 2, test_suites: [], test_cases: cases}
              run = %{test_modules: [module], status: status}
              send(self(), {:deferred_test_run, {run, [], module_failed?}})
              Mix.raise(~s("mix test" failed))
            end)

            output =
              ExUnit.CaptureIO.capture_io(fn ->
                if passes? do
                  assert :ok = Mix.Tasks.Tuist.Test.run(["--raise"])
                else
                  assert_raise Mix.Error, fn ->
                    Mix.Tasks.Tuist.Test.run(["--raise", "--retries", "1"])
                  end
                end
              end)

            assert output =~ "CartTest: add/2 hangs"
            assert output =~ "only muted tests failed" == passes?
            assert_received {:args, args}
            assert ["--exclude", "test:test add/2 hangs"] -- args == []
            assert_received {:submitted, payload}
            # The run's status is its tests'.
            assert payload.status == if(passes? or failed == [], do: "success", else: "failure")
          end

          # ExUnit keeps a failure on record until the test passes, so
          # `--failed` would rerun a test that failed before it was skipped.
          assert_received {:retried, ["tuist.test", "--failed" | retry_args]}
          assert ["--exclude", "test:test add/2 hangs"] -- retry_args == []

          Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, args ->
            send(owner, {:args, args})
            :ok
          end)

          ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Tuist.Test.run(["--no-quarantine"]) end)
          assert_received {:args, []}

          IO.puts("quarantine verified")
        end
      end

      if ExUnit.run().failures != 0, do: System.halt(1)
    end)
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    {output, status} =
      System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
        stderr_to_stdout: true,
        env: [{"TUIST_SHARD_INDEX", ""}, {"TUIST_EX_RETRY_RESULTS", ""}]
      )

    assert status == 0, output
    assert output =~ "quarantine verified"
  end

  test "applies coverage-based test selection beside quarantine, and runs everything when it can't" do
    script = ~S"""
    Mix.start()
    Mix.env(:test)

    config = [
      tuist: [selective_testing: [strategy: :coverage, local: true]],
      test_coverage: [tool: :custom]
    ]

    Mix.Project.in_project(:tuist_ex, File.cwd!(), config, fn _ ->
      {:ok, _} = Application.ensure_all_started(:mimic)
      Code.require_file("test/test_helper.exs")
      Mimic.copy(TuistEx.Analytics.Subprocess)
      Mimic.copy(TuistEx.Analytics.TestSelection)
      ExUnit.configure(autorun: false)

      defmodule SelectionRegression do
        use ExUnit.Case, async: false

        test "the task applies the selection" do
          Mimic.set_mimic_global()
          owner = self()

          Mimic.stub(TuistEx.Auth, :network_publishing?, fn options ->
            send(owner, {:publishing_url, options[:url]})
            false
          end)

          Mimic.stub(TuistEx.Analytics.GitHistory, :enabled?, fn _ -> false end)

          Mimic.stub(TuistEx.Analytics.Quarantine, :fetch, fn _ ->
            {:ok, %TuistEx.Analytics.Quarantine{skipped: MapSet.new([{"CartTest", "", "hangs"}])}}
          end)

          Mimic.stub(TuistEx.Analytics.HTTP, :submit_test_run, fn _payload, _opts -> :ok end)

          outcome = fn outcome ->
            Mimic.stub(TuistEx.Analytics.TestSelection, :decide, fn _index, options ->
              send(owner, {:decided, options})
              outcome
            end)
          end

          Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, args ->
            send(owner, {:args, args, Application.get_env(:tuist_ex, :analytics_options)})
            :ok
          end)

          run = fn args ->
            ExUnit.CaptureIO.capture_io(fn -> assert :ok = Mix.Tasks.Tuist.Test.run(args) end)
          end

          outcome.(
            {:selected,
             %{
               run_id: "run-1",
               counts: %{"requested" => 3, "selected" => 1, "skipped" => 2},
               skipped_tests: [%{module: "PairOneTest", suite: "", name: nil}]
             }}
          )

          output = run.(["--cover", "--scheme", "postgres", "--url", "https://tuist.example"])
          assert output =~ "coverage-based test selection: 1 of 3 tests selected, 2 skipped"
          assert_received {:decided, decided}
          assert decided[:scheme] == "postgres"
          # The Git history, read before the task configures analytics, is
          # read against the run's own server.
          assert_received {:publishing_url, "https://tuist.example"}
          refute_received {:publishing_url, nil}
          assert_received {:args, args, options}
          # The skip list is left out by the replaced ExUnit filter, not by
          # arguments; quarantine keeps its own.
          assert ["--exclude", "test:test hangs"] -- args == []
          refute Enum.any?(args, &String.starts_with?(&1, "module:"))
          assert function_exported?(ExUnit.Filters, :__tuist_ex_selection__, 0)
          assert options[:selection_skipped] == [%{module: "PairOneTest", suite: "", name: nil}]
          assert options[:test_impact_run_id] == "run-1"
          # Leaving tests out makes the run's coverage partial, without
          # naming them among what its own arguments left out.
          assert options[:coverage_partial] == true
          # A partial run's total isn't the suite's: no threshold to fail on.
          assert options[:coverage_summary] == false

          # A run with a reason runs everything and reports its impact run.
          outcome.({:fallback, %{run_id: "run-2", reason: "no_baseline", matched_path: nil}})
          assert run.(["--cover"]) =~ "not applied: no_baseline, so every test runs."
          assert_received {:decided, _options}
          assert_received {:args, _args, options}
          refute Keyword.has_key?(options, :selection_skipped)
          assert options[:test_impact_run_id] == "run-2"
          assert options[:coverage_partial] == false
          refute options[:coverage_summary] == false

          # A failed request runs everything, with a warning, and reports no impact run.
          outcome.({:failed, :timeout})
          assert run.(["--cover"]) =~ "warning: Tuist coverage-based test selection is unavailable (:timeout)"
          assert_received {:decided, _options}
          assert_received {:args, _args, options}
          refute Keyword.has_key?(options, :test_impact_run_id)

          # A run without coverage asks too; one that turns selection off doesn't.
          run.([])
          assert_received {:decided, _options}
          run.(["--cover", "--no-selective-testing"])
          refute_received {:decided, _}
          assert_received {:args, args, _options}
          refute "--no-selective-testing" in args

          # The retries leave the skip list out too, read from a file.
          outcome.(
            {:selected,
             %{run_id: "run-3", counts: %{}, skipped_tests: [%{module: "PairOneTest", suite: "", name: nil}]}}
          )

          Mimic.stub(TuistEx.Analytics.Args, :run_wrapped, fn "test", Mix.Tasks.Test, _args ->
            run = %{test_modules: [%{name: "CartTest", status: "failure", duration: 1, test_suites: [],
              test_cases: [%{name: "breaks", status: "failure", duration: 1}]}], status: "failure"}
            send(self(), {:deferred_test_run, {run, [], false}})
            Mix.raise(~s("mix test" failed))
          end)

          Mimic.stub(TuistEx.Analytics.Subprocess, :run, fn _mix, _args, env ->
            {_, file} = List.keyfind(env, "TUIST_EX_RETRY_SELECTION", 0)
            send(owner, {:retry_selection, :erlang.binary_to_term(File.read!(file))})
            1
          end)

          ExUnit.CaptureIO.capture_io(fn ->
            assert_raise Mix.Error, fn -> Mix.Tasks.Tuist.Test.run(["--cover", "--raise", "--retries", "1"]) end
          end)

          assert_received {:retry_selection, [%{module: "PairOneTest", suite: "", name: nil}]}
          IO.puts("selection verified")
        end
      end

      if ExUnit.run().failures != 0, do: System.halt(1)
    end)
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

    {output, status} =
      System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
        stderr_to_stdout: true,
        env: [
          {"TUIST_SHARD_INDEX", ""},
          {"TUIST_EX_RETRY_RESULTS", ""},
          {"TUIST_EX_RETRY_SELECTION", ""}
        ]
      )

    assert status == 0, output
    assert output =~ "selection verified"
  end

  test "selects in an opted-in run with or without --cover until selection is turned off" do
    config = [tuist: [selective_testing: [strategy: :coverage]]]

    unset = fn
      "CI" -> "true"
      _name -> nil
    end

    assert Task.selects?([coverage: true], config, unset)
    assert Task.selects?([coverage: false], config, unset)
    assert Task.selects?([], config, unset)
    refute Task.selects?([coverage: true, no_selective_testing: true], config, unset)

    refute Task.selects?([], config, fn
             "TUIST_TEST_SELECTIVE_TESTING" -> "0"
             "CI" -> "true"
             _name -> nil
           end)

    refute Task.selects?([coverage: true], [tuist: []], unset)
  end

  test "a local run selects only when the project or TUIST_TEST_SELECTIVE_TESTING_LOCAL allows it" do
    config = [tuist: [selective_testing: [strategy: :coverage]]]
    local = [tuist: [selective_testing: [strategy: :coverage, local: true]]]
    environment = fn variables -> &Map.get(variables, &1) end

    refute Task.selects?([], config, environment.(%{}))
    assert Task.selects?([], config, environment.(%{"GITHUB_ACTIONS" => "true"}))
    assert Task.selects?([], local, environment.(%{}))
    assert Task.selects?([], config, environment.(%{"TUIST_TEST_SELECTIVE_TESTING_LOCAL" => "1"}))
    refute Task.selects?([], local, environment.(%{"TUIST_TEST_SELECTIVE_TESTING_LOCAL" => "0"}))
    # The variable only governs local runs: CI selects whatever it says.
    assert Task.selects?(
             [],
             config,
             environment.(%{"CI" => "true", "TUIST_TEST_SELECTIVE_TESTING_LOCAL" => "0"})
           )
  end

  test "coverage and its scope come from the project, which TUIST_TEST_COVERAGE and TUIST_TEST_COVERAGE_SCOPE override" do
    unset = fn _name -> nil end
    on = [tuist: [coverage: [enabled: true, scope: :test]]]

    assert Coverage.with_configured(["--trace"], [tuist: []], unset) == ["--trace"]
    assert Coverage.with_configured(["--trace"], on, unset) == ["--trace", "--cover"]
    assert Coverage.with_configured([], on, fn "TUIST_TEST_COVERAGE" -> "0" end) == []

    assert Coverage.with_configured([], [tuist: []], fn "TUIST_TEST_COVERAGE" -> "1" end) == [
             "--cover"
           ]

    assert Coverage.with_configured(["--cover"], on, fn "TUIST_TEST_COVERAGE" -> "0" end) == [
             "--cover"
           ]

    assert Coverage.coverage_scope([tuist: []], unset) == :run
    # The coverage strategy makes the scope test unless the project or the environment says run.
    strategy = [tuist: [selective_testing: [strategy: :coverage]]]
    assert Coverage.coverage_scope(strategy, unset) == :test

    assert Coverage.coverage_scope(
             [tuist: [selective_testing: [strategy: :coverage], coverage: [scope: :run]]],
             unset
           ) == :run

    assert Coverage.coverage_scope(strategy, fn "TUIST_TEST_COVERAGE_SCOPE" -> "run" end) == :run
    assert Coverage.coverage_scope(on, unset) == :test
    assert Coverage.coverage_scope(on, fn "TUIST_TEST_COVERAGE_SCOPE" -> "run" end) == :run

    assert Coverage.coverage_scope([tuist: []], fn "TUIST_TEST_COVERAGE_SCOPE" -> "test" end) ==
             :test
  end

  test "keeps --no-selective-testing to itself" do
    assert {[no_selective_testing: true], ["--trace"]} =
             Task.split_args(["--no-selective-testing", "--trace"])
  end

  test "declares :test as the preferred CLI env" do
    # The attribute prevents `mix tuist.test` from picking up whatever env
    # the invoker happened to be in (usually :dev), which otherwise breaks
    # `mix test` before any tests run.
    attrs = Task.__info__(:attributes)
    assert Keyword.get(attrs, :preferred_cli_env) == [:test]
  end
end
