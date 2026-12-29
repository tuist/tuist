defmodule TuistEx.Analytics.TestSelectionTest do
  use ExUnit.Case, async: true

  alias TuistEx.Analytics.TestSelection

  @cart """
  defmodule CartTest do
    use ExUnit.Case, async: true

    test "totals the cart" do
      :ok
    end

    describe "add/2" do
      test "adds an item" do
        :ok
      end

      test "same name" do
        :ok
      end
    end

    test "built \#{1 + 1}" do
      :ok
    end
  end
  """

  @checkout """
  defmodule CheckoutTest do
    use ExUnit.Case

    describe "add/2" do
      test "same name" do
        :ok
      end
    end

    property "never charges twice" do
      :ok
    end
  end
  """

  @pair """
  defmodule PairOneTest do
    use ExUnit.Case
    test "one", do: :ok
  end

  defmodule PairTwoTest do
    use ExUnit.Case
    test "two", do: :ok
  end
  """

  setup do
    repo =
      Path.join(System.tmp_dir!(), "tuist-ex-selection-#{System.unique_integer([:positive])}")

    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(repo) end)
    git!(repo, ["init", "--quiet", "--initial-branch=main"])

    # The project lives in a directory of the repository, as in a monorepo.
    app = Path.join(repo, "app")
    write!(app, "lib/cart.ex", "defmodule Cart do\nend\n")
    write!(app, "test/cart_test.exs", @cart)
    write!(app, "test/checkout_test.exs", @checkout)
    write!(app, "test/pair_test.exs", @pair)
    write!(app, "test/support/factory.ex", "defmodule Factory do\nend\n")
    write!(app, "README.md", "# App\n")
    write!(repo, "other/lib/other.ex", "defmodule Other do\nend\n")
    baseline = commit!(repo, "baseline")

    files =
      Enum.map(~w(cart_test.exs checkout_test.exs pair_test.exs), &Path.join([app, "test", &1]))

    %{
      repo: repo,
      app: app,
      baseline: baseline,
      index: TestSelection.index(files),
      config: [
        app: :shop,
        elixirc_paths: ["lib", "test/support"],
        test_paths: ["test"],
        tuist: [
          selective_testing: [
            strategy: :coverage,
            tracked_files: ["priv/gettext/*.pot", "!lib/generated/**"]
          ]
        ]
      ]
    }
  end

  defp git!(dir, args) do
    env = [
      {"GIT_AUTHOR_NAME", "Test"},
      {"GIT_AUTHOR_EMAIL", "test@tuist.dev"},
      {"GIT_COMMITTER_NAME", "Test"},
      {"GIT_COMMITTER_EMAIL", "test@tuist.dev"},
      {"GIT_CONFIG_GLOBAL", "/dev/null"}
    ]

    {output, 0} =
      System.cmd("git", ["-C", dir, "-c", "commit.gpgsign=false" | args],
        env: env,
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  defp write!(dir, path, contents) do
    path = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end

  defp commit!(dir, message) do
    git!(dir, ["add", "-A"])
    git!(dir, ["commit", "--quiet", "-m", message])
    git!(dir, ["rev-parse", "HEAD"])
  end

  # A server without the files endpoints, answering the baseline request with
  # `baseline` (a response or a function of the request body) and the runs
  # request with `run`, telling the test what it was asked.
  defp server(baseline, run) do
    test_pid = self()

    fn :post, suffix, body, _options ->
      send(test_pid, {:request, suffix, body})

      case suffix do
        "/tests/git-history/files/missing" -> {:error, {:http, 404, %{}}}
        "/tests/selective-testing/coverage/baseline" when is_function(baseline) -> baseline.(body)
        "/tests/selective-testing/coverage/baseline" -> baseline
        "/tests/selective-testing/coverage/runs" -> run
      end
    end
  end

  defp decide(context, request, environment \\ %{}, options \\ []) do
    head = context[:head] || git!(context.repo, ["rev-parse", "HEAD"])

    environment =
      Map.merge(
        %{
          "GIT_COMMIT" => head,
          "GIT_BRANCH" => "feature",
          "GIT_REMOTE_URL" => "https://github.com/tuist/shop"
        },
        environment
      )

    TestSelection.decide(
      context.index,
      [
        request: request,
        dir: context.app,
        config: context.config,
        scheme: "postgres",
        environment: &Map.get(environment, &1)
      ] ++ options
    )
  end

  defp requests do
    receive do
      {:request, suffix, body} -> [{Path.basename(suffix), body} | requests()]
    after
      0 -> []
    end
  end

  # What a server without the files endpoints was asked, after them.
  defp legacy_requests do
    assert [{"missing", _} | rest] = requests()
    rest
  end

  describe "decide/2" do
    test "lets a server that stores the checkout's files resolve the baseline and diff it",
         context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 0\nend\n")
      head = commit!(context.repo, "change")
      test_pid = self()

      request = fn :post, suffix, body, _options ->
        send(test_pid, {:request, suffix, body})

        case suffix do
          "/tests/git-history/files/missing" ->
            {:ok, %{"missing" => []}}

          "/tests/selective-testing/coverage/runs" ->
            {:ok, %{"id" => "run-1", "outcome" => "selected", "skipped_tests" => []}}
        end
      end

      assert {:selected, %{run_id: "run-1", files_stored: ^head}} =
               decide(Map.put(context, :head, head), request, %{
                 "GIT_REMOTE_URL" => "https://github.com/tuist/shop"
               })

      assert [
               {"missing",
                %{
                  shas: [^head],
                  parent_shas: [_],
                  repository_url: "https://github.com/tuist/shop"
                }},
               {"runs", run}
             ] = requests()

      assert run.resolve_baseline
      refute Map.has_key?(run, :baseline_sha)
      refute Map.has_key?(run, :changed_files)
      refute run.dirty
    end

    test "records at the coverage scope the branch rules chose, asking nothing extra", context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 3\nend\n")
      head = commit!(context.repo, "change")

      request =
        server(
          nil,
          {:ok,
           %{
             "id" => "run-1",
             "outcome" => "fallback",
             "reason" => "run_policy_all_tests",
             "coverage_scope" => "run"
           }}
        )

      outcome =
        decide(Map.put(context, :head, head), request, %{"CI" => "true"}, files_stored: head)

      assert {:fallback, %{reason: "run_policy_all_tests", coverage_scope: :run}} = outcome
      assert [{"runs", body}] = requests()
      refute Map.has_key?(body, :run_policy)

      # The coverage strategy alone would record at `test`.
      strategy = [tuist: [selective_testing: [strategy: :coverage]]]
      unset = fn _name -> nil end
      assert TestSelection.coverage_scope(outcome, strategy, unset) == :run
    end

    test "a scope the run set itself wins over the branch rules', and a server without them leaves the project's" do
      strategy = [tuist: [selective_testing: [strategy: :coverage]]]
      unset = fn _name -> nil end
      chose_run = {:selected, %{coverage_scope: :run}}

      assert TestSelection.coverage_scope(chose_run, strategy, fn
               "TUIST_TEST_COVERAGE_SCOPE" -> "test"
               _name -> nil
             end) == :test

      configured = [tuist: [selective_testing: [strategy: :coverage], coverage: [scope: :test]]]
      assert TestSelection.coverage_scope(chose_run, configured, unset) == :test

      assert TestSelection.coverage_scope({:selected, %{coverage_scope: nil}}, strategy, unset) ==
               :test

      assert TestSelection.coverage_scope(
               {:selected, %{coverage_scope: :test}},
               [tuist: []],
               unset
             ) == :test
    end

    test "doesn't ask about files the Git history upload already stored", context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 2\nend\n")
      head = commit!(context.repo, "change")
      test_pid = self()

      request = fn :post, suffix, body, _options ->
        send(test_pid, {:request, suffix, body})
        {:ok, %{"id" => "run-1", "outcome" => "selected", "skipped_tests" => []}}
      end

      assert {:selected, _} =
               decide(
                 Map.put(context, :head, head),
                 request,
                 %{"GIT_REMOTE_URL" => "https://github.com/tuist/shop"},
                 files_stored: head
               )

      assert [{"runs", %{resolve_baseline: true}}] = requests()
    end

    test "runs everything when the server can't diff the stored files, sending no diff",
         context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 3\nend\n")
      head = commit!(context.repo, "change")
      test_pid = self()

      request = fn :post, suffix, body, _options ->
        send(test_pid, {:request, suffix, body})

        case suffix do
          "/tests/git-history/files/missing" ->
            {:ok, %{"missing" => []}}

          "/tests/selective-testing/coverage/runs" ->
            {:ok, %{"id" => "run-1", "outcome" => "fallback", "reason" => "diff_unavailable"}}
        end
      end

      assert {:fallback, %{run_id: "run-1", reason: "diff_unavailable", files_stored: ^head}} =
               decide(Map.put(context, :head, head), request)

      assert [{"missing", _}, {"runs", run}] = requests()
      assert %{resolve_baseline: true} = run
      refute Map.has_key?(run, :fallback_reason)
      refute Map.has_key?(run, :changed_files)
    end

    test "says why the checkout's files weren't stored, and lets the server fall back", context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 4\nend\n")
      head = commit!(context.repo, "change")
      test_pid = self()

      request = fn files ->
        fn :post, suffix, body, _options ->
          send(test_pid, {:request, suffix, body})

          case suffix do
            "/tests/git-history/files/missing" ->
              files

            "/tests/selective-testing/coverage/runs" ->
              {:ok, %{"id" => "run", "outcome" => "fallback", "reason" => body.fallback_reason}}
          end
        end
      end

      for {reason, environment, files} <- [
            # Still being written.
            {"commit_files_pending", %{}, {:ok, %{"missing" => [], "pending" => [head]}}},
            # The upload failed.
            {"commit_files_unavailable", %{}, {:error, {:http, 500, %{}}}},
            # No remote URL to name the repository by: nothing is uploaded.
            {"commit_files_unavailable", %{"GIT_REMOTE_URL" => nil}, nil}
          ] do
        assert {:fallback, %{reason: ^reason} = details} =
                 decide(Map.put(context, :head, head), request.(files), environment)

        refute Map.has_key?(details, :files_stored)

        assert [{"runs", run}] = Enum.reject(requests(), &match?({"missing", _}, &1))
        assert %{resolve_baseline: true} = run
        assert run.fallback_reason == reason
        refute Map.has_key?(run, :changed_files)
      end
    end

    test "sends a dirty checkout's own changes to a server that resolves the baseline", context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def wip, do: 0\nend\n")
      test_pid = self()

      request = fn :post, suffix, body, _options ->
        send(test_pid, {:request, suffix, body})

        case suffix do
          "/tests/git-history/files/missing" ->
            {:ok, %{"missing" => []}}

          "/tests/selective-testing/coverage/runs" ->
            {:ok, %{"id" => "run-1", "outcome" => "fallback", "reason" => "dirty_checkout"}}
        end
      end

      assert {:fallback, %{reason: "dirty_checkout"}} =
               fallback =
               decide(context, request, %{"GIT_REMOTE_URL" => "https://github.com/tuist/shop"})

      assert output(fallback) =~
               "not applied: dirty_checkout (app/lib/cart.ex), so every test runs."

      assert [{"missing", _}, {"runs", %{dirty: true, resolve_baseline: true} = body}] =
               requests()

      # No diff: every uncommitted file, with HEAD's blob, which the server
      # lays over the committed diff and keeps so the run can be a baseline.
      refute Map.has_key?(body, :changed_files)
      assert %{uncommitted_files: [uncommitted]} = body

      assert uncommitted == %{
               path: "app/lib/cart.ex",
               status: "M",
               blob: git!(context.repo, ["hash-object", "app/lib/cart.ex"]),
               head_blob: git!(context.repo, ["rev-parse", "HEAD:app/lib/cart.ex"])
             }
    end

    test "asks for the baseline and sends its diff to a server that can't store the checkout's files",
         context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 1\nend\n")
      head = commit!(context.repo, "change")
      test_pid = self()

      request = fn :post, suffix, body, _options ->
        send(test_pid, {:request, suffix, body})

        case suffix do
          "/tests/git-history/files/missing" ->
            {:error, {:http, 404, %{}}}

          "/tests/selective-testing/coverage/baseline" ->
            {:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}}

          "/tests/selective-testing/coverage/runs" ->
            {:ok, %{"id" => "run-1", "outcome" => "selected", "skipped_tests" => []}}
        end
      end

      assert {:selected, _} =
               decide(Map.put(context, :head, head), request, %{
                 "GIT_REMOTE_URL" => "https://github.com/tuist/shop"
               })

      assert [{"missing", _}, {"baseline", _}, {"runs", %{baseline_sha: baseline}}] = requests()
      assert baseline == context.baseline
    end

    test "selects from a baseline, sending the diff with each file's modules", context do
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def total, do: 0\nend\n")
      write!(context.app, "test/cart_test.exs", @cart <> "\n")

      write!(
        context.app,
        "test/support/factory.ex",
        "defmodule Factory do\n  def build, do: nil\nend\n"
      )

      write!(context.app, "README.md", "# Shop\n")
      write!(context.repo, "other/lib/other.ex", "defmodule Other do\n  def x, do: 1\nend\n")
      head = commit!(context.repo, "change")

      run = %{
        "id" => "run-1",
        "outcome" => "selected",
        "counts" => %{"requested" => 6, "selected" => 2, "skipped" => 4},
        "skipped_tests" => [
          %{"module" => "PairOneTest"},
          %{"module" => "CartTest", "suite" => "add/2", "name" => "adds an item"}
        ]
      }

      assert {:selected, %{run_id: "run-1", counts: %{"selected" => 2}, skipped_tests: skipped}} =
               decide(
                 Map.put(context, :head, head),
                 server(
                   {:ok, %{"baseline_sha" => context.baseline, "diff_cached" => false}},
                   {:ok, run}
                 )
               )

      assert skipped == [
               %{module: "PairOneTest", suite: "", name: nil},
               %{module: "CartTest", suite: "add/2", name: "adds an item"}
             ]

      assert [{"baseline", baseline}, {"runs", body}] = legacy_requests()

      assert baseline == %{
               build_system: "mix",
               commit_sha: head,
               parent_shas: [context.baseline],
               mix: %{scheme: "postgres", app: "shop"}
             }

      all = ~w(CartTest CheckoutTest PairOneTest PairTwoTest)
      assert body.build_system == "mix"
      assert body.head_sha == head
      refute Map.has_key?(body, :commit_sha)
      assert body.baseline_sha == context.baseline
      assert body.dirty == false
      assert body.git_branch == "feature"
      assert body.mix == %{scheme: "postgres", app: "shop"}
      # No hashing step: every test module is in scope and none is skipped.
      assert body.modules == Enum.map(all, &%{name: &1, skipped: false})
      assert body.changed_files_count == 5
      # The project's patterns, resolved from its directory to the repository.
      assert body.tracked_files == ["app/priv/gettext/*.pot", "!app/lib/generated/**"]
      # No coverage paths configured: the whole repository.
      refute Map.has_key?(body, :paths)

      assert Map.new(body.changed_files, &{&1.path, &1.affected_modules}) == %{
               # A test file is the test code of the modules it defines; any
               # other file selects through evidence or a tracked pattern.
               "app/README.md" => [],
               "app/lib/cart.ex" => [],
               "app/test/cart_test.exs" => ["CartTest"],
               "app/test/support/factory.ex" => [],
               "other/lib/other.ex" => []
             }

      assert Enum.all?(
               body.changed_files,
               &(&1.status == "M" and is_binary(&1.blob) and not Map.has_key?(&1, :dirty))
             )
    end

    test "sends no diff when the server has it and the checkout is clean", context do
      head = context.baseline
      run = {:ok, %{"id" => "run-2", "outcome" => "selected", "skipped_tests" => []}}

      assert {:selected, %{skipped_tests: []}} =
               decide(
                 Map.put(context, :head, head),
                 server({:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}}, run)
               )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.baseline_sha == context.baseline
      refute Map.has_key?(body, :changed_files)

      # A dirty checkout's diff is its own, so it is sent whatever the server has.
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def dirty, do: true\nend\n")

      decide(
        Map.put(context, :head, head),
        server({:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}}, run)
      )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.dirty == true
      assert [%{path: "app/lib/cart.ex", status: "M", dirty: true}] = body.changed_files
    end

    test "untracked files don't make the checkout dirty, and aren't sent", context do
      head = context.baseline
      run = {:ok, %{"id" => "run-2", "outcome" => "selected", "skipped_tests" => []}}
      write!(context.app, "lib/scratch.ex", "defmodule Scratch do\nend\n")

      decide(
        Map.put(context, :head, head),
        server({:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}}, run)
      )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.dirty == false
      refute Map.has_key?(body, :changed_files)
    end

    test "records the reason the baseline request gave, and runs everything", context do
      fallback = {:ok, %{"id" => "run-3", "outcome" => "fallback", "reason" => "no_baseline"}}

      assert {:fallback, %{run_id: "run-3", reason: "no_baseline"}} =
               decide(
                 context,
                 server(
                   {:ok,
                    %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}},
                   fallback
                 )
               )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.fallback_reason == "no_baseline"
      refute Map.has_key?(body, :baseline_sha)
      refute Map.has_key?(body, :changed_files)
      refute Map.has_key?(body, :uncommitted_files)

      # A dirty checkout says so without a baseline too, so its run can be the first one.
      write!(context.app, "lib/cart.ex", "defmodule Cart do\n  def wip, do: 0\nend\n")

      decide(
        context,
        server(
          {:ok, %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}},
          fallback
        )
      )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.dirty == true
      assert [%{path: "app/lib/cart.ex", status: "M"}] = body.uncommitted_files
    end

    test "asks again with the checkout's ancestors when the server's history doesn't reach it",
         context do
      for n <- 1..3 do
        write!(context.app, "lib/n#{n}.ex", "#{n}")
        commit!(context.repo, "c#{n}")
      end

      fallback = {:ok, %{"id" => "run-4", "outcome" => "fallback", "reason" => "history_unknown"}}

      unknown =
        {:ok, %{"baseline_sha" => nil, "reason" => "history_unknown", "diff_cached" => false}}

      assert {:fallback, %{reason: "history_unknown"}} =
               decide(context, server(unknown, fallback))

      assert [{"baseline", first_ask}, {"baseline", retry}, {"runs", body}] = legacy_requests()
      refute Map.has_key?(first_ask, :ancestor_shas)
      ancestors = context.repo |> git!(["rev-list", "HEAD"]) |> String.split("\n") |> tl()
      assert retry.ancestor_shas == ancestors
      assert body.ancestor_shas == ancestors
      assert body.fallback_reason == "history_unknown"
    end

    test "a baseline the checkout can't reach is history_unavailable", context do
      missing = String.duplicate("a", 40)

      fallback =
        {:ok, %{"id" => "run-5", "outcome" => "fallback", "reason" => "history_unavailable"}}

      assert {:fallback, %{reason: "history_unavailable"}} =
               decide(
                 context,
                 server({:ok, %{"baseline_sha" => missing, "diff_cached" => false}}, fallback)
               )

      assert [{"baseline", _}, {"runs", body}] = legacy_requests()
      assert body.fallback_reason == "history_unavailable"
      refute Map.has_key?(body, :baseline_sha)
    end

    test "passes on the reasons the server applies no coverage for", context do
      for {reason, path} <- [
            {"tracked_file_changed", "app/mix.lock"},
            {"diff_too_large", nil},
            {"diff_unavailable", nil}
          ] do
        run =
          {:ok,
           %{"id" => "run", "outcome" => "fallback", "reason" => reason, "matched_path" => path}}

        assert {:fallback, %{reason: ^reason, matched_path: ^path}} =
                 decide(
                   context,
                   server(
                     {:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}},
                     run
                   )
                 )
      end

      # An outcome this client doesn't know runs everything.
      assert {:fallback, %{run_id: "run-6"}} =
               decide(
                 context,
                 server(
                   {:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}},
                   {:ok, %{"id" => "run-6", "outcome" => "partial"}}
                 )
               )
    end

    test "a project the server doesn't let select asks nothing more", context do
      assert :not_enabled =
               decide(
                 context,
                 server(
                   {:ok,
                    %{"baseline_sha" => nil, "reason" => "not_enabled", "diff_cached" => false}},
                   nil
                 )
               )

      assert [{"baseline", _}] = legacy_requests()
    end

    test "a request that fails is a failure, without an impact run", context do
      assert {:failed, {:http, 500, _}} =
               decide(context, server({:error, {:http, 500, %{}}}, nil))

      assert [{"baseline", _}] = legacy_requests()

      assert {:failed, :closed} =
               decide(
                 context,
                 server(
                   {:ok, %{"baseline_sha" => context.baseline, "diff_cached" => true}},
                   {:error, :closed}
                 )
               )

      assert {:failed, "No Tuist project configured"} =
               decide(context, server({:error, "No Tuist project configured"}, nil))
    end

    test "outside a repository there is nothing to diff" do
      dir = Path.join(System.tmp_dir!(), "tuist-ex-no-repo-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      assert {:failed, "the directory is not a Git repository"} =
               TestSelection.decide(%{files: %{}},
                 dir: dir,
                 config: [],
                 request: fn _, _, _, _ -> flunk("asked") end
               )
    end
  end

  describe "index/1" do
    test "reads the modules each test file defines", context do
      assert context.index.files[Path.join(context.app, "test/cart_test.exs")] == [
               %{module: "CartTest"}
             ]

      assert context.index.files[Path.join(context.app, "test/pair_test.exs")] == [
               %{module: "PairOneTest"},
               %{module: "PairTwoTest"}
             ]

      assert TestSelection.modules(context.index) ==
               ~w(CartTest CheckoutTest PairOneTest PairTwoTest)
    end
  end

  describe "selected_units/3" do
    test "keeps a file planned under one module while another of its modules has tests selected",
         context do
      # pair_test.exs is planned as PairOneTest, the first of its modules.
      {units, _concurrent} = TuistEx.Analytics.Shards.scan([Path.join(context.app, "test")])
      skip = fn modules -> Enum.map(modules, &%{module: &1, suite: "", name: nil}) end

      assert units
             |> TestSelection.selected_units(context.index, skip.(~w(CartTest PairOneTest)))
             |> Enum.sort() ==
               ~w(CheckoutTest PairOneTest)

      assert TestSelection.selected_units(
               units,
               context.index,
               skip.(~w(CartTest PairOneTest PairTwoTest))
             ) ==
               ["CheckoutTest"]
    end
  end

  describe "report/2" do
    defp output(outcome) do
      ExUnit.CaptureIO.capture_io(fn -> TestSelection.report(outcome, Mix.Shell.IO) end)
    end

    test "prints the counts and the modules with nothing selected" do
      selection = %{
        counts: %{"requested" => 6, "selected" => 0, "skipped" => 6},
        skipped_tests: [
          %{module: "B", suite: "", name: nil},
          %{module: "A", suite: "", name: nil}
        ]
      }

      assert output({:selected, selection}) ==
               "Tuist: coverage-based test selection: 0 of 6 tests selected, 6 skipped (TUIST_TEST_SELECTIVE_TESTING=0 runs every test)\n  Nothing selected in 2 modules: A, B\n"
    end

    test "prints why coverage wasn't applied, and warns only when a request failed" do
      assert output({:fallback, %{reason: "tracked_file_changed", matched_path: "mix.lock"}}) =~
               "not applied: tracked_file_changed (mix.lock), so every test runs."

      assert output({:failed, :timeout}) =~
               "warning: Tuist coverage-based test selection is unavailable (:timeout)"

      assert output({:failed, "No Tuist project configured"}) == ""
      assert output(:not_enabled) == ""
    end
  end

  describe "coverage_paths/3" do
    test "resolves patterns from the project's directory, `..` and `!` included", %{repo: repo} do
      config = [tuist: [coverage: [paths: ["**", "../shared/**", "!priv/static/**", "/mix.exs"]]]]

      assert TestSelection.coverage_paths(repo, config, Path.join(repo, "app")) ==
               ["app/**", "shared/**", "!app/priv/static/**", "app/mix.exs"]
    end

    test "is empty without configured paths, and keeps only excludes as given", %{repo: repo} do
      assert TestSelection.coverage_paths(repo, [], Path.join(repo, "app")) == []

      assert TestSelection.coverage_paths(repo, [tuist: [coverage: [paths: ["!docs/**"]]]], repo) ==
               ["!docs/**"]
    end
  end
end
