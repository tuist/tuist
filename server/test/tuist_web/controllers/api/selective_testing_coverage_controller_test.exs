defmodule TuistWeb.API.SelectiveTestingCoverageControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import OpenApiSpex.TestAssertions, only: [assert_schema: 3]

  alias Tuist.TestImpactAnalysis.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures
  alias TuistWeb.API.Spec
  alias TuistWeb.Authentication

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    %{conn: conn, user: user, project: project}
  end

  # A full run at `base` on iOS, which its fold makes the baseline: each test
  # `{module, suite, name, files}` passes with evidence over its files.
  defp baseline_run(user, project, tests, attrs \\ %{}) do
    paths = tests |> Enum.flat_map(&elem(&1, 3)) |> Enum.uniq()
    index = paths |> Enum.with_index() |> Map.new()

    modules =
      tests
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {module, module_tests} ->
        %{
          name: module,
          status: "success",
          duration: 1,
          test_cases:
            Enum.map(module_tests, fn {_, suite, name, _} ->
              %{name: name, test_suite_name: suite, status: "success", duration: 1}
            end)
        }
      end)

    scopes =
      Enum.map(tests, fn {module, suite, name, files} ->
        %{
          kind: "test",
          module: module,
          suite: suite,
          name: name,
          files: Enum.map(files, &index[&1]),
          lines: Enum.map(files, fn _ -> [1, 1] end)
        }
      end)

    CoverageFixtures.run_with_coverage(
      project,
      user.account,
      Enum.map(paths, &CoverageFixtures.file(&1, [1])),
      Map.merge(
        %{
          git_commit_sha: "base",
          platform: "ios",
          test_modules: modules,
          coverage_evidence: %{paths: paths, scopes: scopes}
        },
        attrs
      )
    )
  end

  describe "POST /api/projects/:account_handle/:project_handle/tests/selective-testing/coverage/baseline" do
    test "answers not_enabled for an unsupported build system", %{
      conn: conn,
      user: user,
      project: project
    } do
      {:ok, project} = Tuist.Projects.update_project(project, %{build_system: :bazel})

      response =
        conn
        |> post(~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline", %{
          build_system: "xcode",
          commit_sha: "merge",
          parent_shas: ["head", "base"],
          platform: "ios",
          xcode: %{scheme: "App", test_plan: "AppTests", destination: "platform=iOS Simulator,name=iPhone 17"}
        })
        |> json_response(:ok)

      assert response == %{"baseline_sha" => nil, "reason" => "not_enabled", "diff_cached" => false}
      assert_schema(response, "TestImpactBaseline", Spec.spec())
    end

    test "returns the nearest full run on the platform and never a cached diff", %{
      conn: conn,
      user: user,
      project: project
    } do
      stub(Tuist.Environment, :env, fn -> :prod end)

      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("main", ["base"], 1),
          CoverageFixtures.commit("head", ["base"], 2)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base"
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline"

      params = %{
        build_system: "xcode",
        commit_sha: "merge",
        parent_shas: ["head", "main"],
        platform: "ios",
        xcode: %{scheme: "App"}
      }

      response = conn |> post(path, params) |> json_response(:ok)

      assert response == %{"baseline_sha" => "base", "diff_cached" => false}
      assert_schema(response, "TestImpactBaseline", Spec.spec())

      # A stored diff isn't offered: the runs request decides from the one the
      # client sends.
      :ok = Storage.put_diff(%{project_id: project.id, commit_sha: "merge", baseline_sha: "base", changed_files: []})

      assert conn |> post(path, params) |> json_response(:ok) == %{"baseline_sha" => "base", "diff_cached" => false}
    end

    test "scopes a Mix request's baseline to its block's scheme", %{conn: conn, user: user, project: project} do
      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("head", ["base"], 1)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base",
        scheme: "postgres-16",
        platform: ""
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline"
      params = &%{build_system: "mix", commit_sha: "head", mix: %{scheme: &1, app: "my_app"}}

      assert conn |> post(path, params.("postgres-16")) |> json_response(:ok) ==
               %{"baseline_sha" => "base", "diff_cached" => false}

      assert conn |> post(path, params.("postgres-17")) |> json_response(:ok) ==
               %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}

      assert conn |> post(path, %{build_system: "mix", commit_sha: "head"}) |> json_response(:ok) ==
               %{"baseline_sha" => "base", "diff_cached" => false}
    end

    test "scopes a Gradle request's baseline to its block's scheme", %{conn: conn, user: user, project: project} do
      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("head", ["base"], 1)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base",
        scheme: "jadx",
        platform: ""
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline"
      params = &%{build_system: "gradle", commit_sha: "head", gradle: %{scheme: &1}}

      assert conn |> post(path, params.("jadx")) |> json_response(:ok) ==
               %{"baseline_sha" => "base", "diff_cached" => false}

      assert conn |> post(path, params.("other")) |> json_response(:ok) ==
               %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}
    end

    test "returns the reason there's no baseline", %{conn: conn, user: user, project: project} do
      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("head", ["base"], 1)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base",
        platform: "macos"
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline"

      assert conn |> post(path, %{build_system: "xcode", commit_sha: "base", platform: "tvos"}) |> json_response(:ok) ==
               %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}

      assert conn |> post(path, %{build_system: "xcode", commit_sha: "unknown", platform: "ios"}) |> json_response(:ok) ==
               %{"baseline_sha" => nil, "reason" => "history_unknown", "diff_cached" => false}
    end

    test "resolves a generic scope without borrowing another scope's baseline", %{
      conn: conn,
      user: user,
      project: project
    } do
      {:ok, project} = Tuist.Projects.update_project(project, %{build_system: :once})

      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("head", ["base"], 1)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base",
        scheme: "workspace-tests",
        platform: "linux"
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline"
      params = %{build_system: "once", commit_sha: "head", scope: "workspace-tests", platform: "linux"}

      assert conn |> post(path, params) |> json_response(:ok) == %{"baseline_sha" => "base", "diff_cached" => false}

      assert conn
             |> post(path, Map.put(params, :xcode, %{scheme: "other-tests"}))
             |> json_response(:ok) == %{"baseline_sha" => "base", "diff_cached" => false}

      assert conn |> post(path, %{params | scope: "other-tests"}) |> json_response(:ok) ==
               %{"baseline_sha" => nil, "reason" => "no_baseline", "diff_cached" => false}
    end

    test "requires the build system and the checked-out commit", %{conn: conn, user: user, project: project} do
      conn =
        post(conn, ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/baseline", %{
          build_system: "xcode"
        })

      assert json_response(conn, :bad_request)
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/tests/selective-testing/coverage/runs" do
    @run_params %{
      build_system: "xcode",
      head_sha: "head",
      commit_sha: "merge",
      parent_shas: ["head", "base"],
      baseline_sha: "baseline",
      changed_files: [
        %{path: "App/Sources/Login.swift", status: "M", blob: "b1", affected_modules: ["AppTests"]},
        %{path: "README.md", status: "M", blob: "b2", affected_modules: []},
        %{path: "App/Sources/Old.swift", status: "D"}
      ],
      changed_files_count: 3,
      dirty: false,
      modules: [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}],
      platform: "ios",
      git_branch: "feature",
      xcode: %{scheme: "App"}
    }

    test "is not found for an unsupported build system", %{
      conn: conn,
      user: user,
      project: project
    } do
      {:ok, project} = Tuist.Projects.update_project(project, %{build_system: :bazel})

      conn =
        post(
          conn,
          ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs",
          @run_params
        )

      assert json_response(conn, :not_found)["message"] == "Test impact analysis isn't enabled for this project."
    end

    test "rejects more, or longer, client globs than it matches", %{conn: conn, user: user, project: project} do
      url = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs"

      for {key, patterns} <- [
            paths: Enum.map(1..1001, &"Module#{&1}/**"),
            tracked_files: Enum.map(1..1001, &"Module#{&1}/**"),
            paths: [String.duplicate("a", 255) <> "**"],
            tracked_files: [String.duplicate("a", 255) <> "**"]
          ] do
        assert conn |> post(url, Map.put(@run_params, key, patterns)) |> json_response(:bad_request), "#{key}"
      end

      # A large umbrella's generated paths, two per path dependency, stay accepted.
      umbrella = for i <- 1..300, sub <- ["lib", "priv"], do: "apps/app_#{i}/#{sub}/**"

      assert %{"outcome" => _} =
               conn
               |> post(url, @run_params |> Map.put(:paths, umbrella) |> Map.put(:tracked_files, umbrella))
               |> json_response(:ok)
    end

    test "records a fallback without a baseline", %{conn: conn, user: user, project: project} do
      stub(Tuist.Environment, :env, fn -> :can end)

      response =
        conn
        |> post(~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs", %{
          build_system: "xcode",
          head_sha: "head",
          modules: [%{name: "AppTests"}],
          fallback_reason: "history_unavailable"
        })
        |> json_response(:ok)

      assert %{"id" => id, "outcome" => "fallback", "reason" => "history_unavailable"} = response
      refute Map.has_key?(response, "skipped_tests")
      assert_schema(response, "TestImpactRun", Spec.spec())
      assert {:ok, %{outcome: "fallback", baseline_sha: nil}} = Storage.get_run(project.id, id)
    end

    test "records who created a dirty run and keeps at most 100 of its uncommitted files", %{
      conn: conn,
      user: user,
      project: project
    } do
      uncommitted =
        for index <- 1..101, do: %{path: "Docs/#{index}.md", status: "M", blob: "w#{index}", head_blob: "h#{index}"}

      response =
        conn
        |> post(~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs", %{
          build_system: "xcode",
          head_sha: "head",
          modules: [%{name: "AppTests"}],
          dirty: true,
          uncommitted_files: uncommitted
        })
        |> json_response(:ok)

      assert {:ok, run} = Storage.get_run(project.id, response["id"])
      assert {run.auth_subject, run.actor_account_id, run.auth_token_id} == {"user", user.account.id, ""}
      assert run.actor_user_id == user.id
      assert %{complete: false, files: files} = Storage.checkouts(project.id, [run.id])[run.id]
      assert length(files) == 100
    end

    test "refuses uncommitted files with a path longer than a file system allows", %{
      conn: conn,
      user: user,
      project: project
    } do
      conn =
        post(conn, ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs", %{
          build_system: "xcode",
          head_sha: "head",
          modules: [%{name: "AppTests"}],
          dirty: true,
          uncommitted_files: [%{path: String.duplicate("a", 4_097), status: "M", blob: "w", head_blob: "h"}]
        })

      assert json_response(conn, :bad_request)
    end

    test "falls back with the client's reason when it can't diff the stored files itself", %{
      conn: conn,
      user: user,
      project: project
    } do
      repository_id =
        CoverageFixtures.seed_history(user.account, [
          CoverageFixtures.commit("base", [], 0),
          CoverageFixtures.commit("head", ["base"], 1)
        ])

      TestSelectionFixtures.baseline_record_fixture(
        project_id: project.id,
        repository_id: repository_id,
        commit_sha: "base"
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs"

      params =
        %{
          @run_params
          | head_sha: "head",
            commit_sha: "head"
        }
        |> Map.drop([:baseline_sha, :changed_files, :changed_files_count, :parent_shas])
        |> Map.put(:resolve_baseline, true)

      response = conn |> post(path, params) |> json_response(:ok)

      assert %{"id" => id, "outcome" => "fallback", "reason" => "diff_unavailable"} = response
      assert_schema(response, "TestImpactRun", Spec.spec())
      assert {:ok, %{baseline_sha: "base"}} = Storage.get_run(project.id, id)

      response =
        conn
        |> post(path, Map.put(params, :fallback_reason, "commit_files_pending"))
        |> json_response(:ok)

      assert %{"outcome" => "fallback", "reason" => "commit_files_pending"} = response
    end

    test "records a selection against the baseline with its counts and skip list", %{
      conn: conn,
      user: user,
      project: project
    } do
      CoverageFixtures.seed_history(user.account, [
        CoverageFixtures.commit("base", [], 0),
        CoverageFixtures.commit("head", ["base"], 1)
      ])

      %{id: baseline_run_id} =
        baseline_run(user, project, [
          {"AppTests", "LoginTests", "testLogin", ["App/Sources/Login.swift"]},
          {"AppTests", "LoginTests", "testLogout", ["App/Sources/Logout.swift"]},
          {"CoreTests", "CoreSuite", "testCore", ["Core/Sources/Core.swift"]}
        ])

      response =
        conn
        |> post(~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs", %{
          @run_params
          | head_sha: "head",
            commit_sha: "head",
            baseline_sha: "base",
            git_branch: "feature"
        })
        |> json_response(:ok)

      assert %{
               "id" => id,
               "outcome" => "selected",
               # CoreTests' test counts as skipped by hash, never listed.
               "counts" => %{"requested" => 3, "selected" => 1, "skipped" => 2},
               "skipped_tests" => [%{"module" => "AppTests", "suite" => "LoginTests", "name" => "testLogout"}]
             } = response

      # Only a Mix project with the run policy's flag gets a coverage scope.
      refute Map.has_key?(response, "coverage_scope")
      assert_schema(response, "TestImpactRun", Spec.spec())

      assert {:ok, %{baseline_run_ids: [^baseline_run_id], requested_modules: ["AppTests"]}} =
               Storage.get_run(project.id, id)

      assert {:ok, %{changed_files_count: 3}} = Storage.get_diff(project.id, "head", "base")
    end

    test "records a full run's module-hash skips as the CLI's version keeps or undoes them", %{
      conn: conn,
      user: user,
      project: project
    } do
      FunWithFlags.enable(:test_selection_run_policy, for_actor: project)

      CoverageFixtures.seed_history(user.account, [
        CoverageFixtures.commit("base", [], 0),
        CoverageFixtures.commit("head", ["base"], 1)
      ])

      baseline_run(user, project, [
        {"AppTests", "LoginTests", "testLogin", ["App/Sources/Login.swift"]},
        {"AppTests", "LoginTests", "testLogout", ["App/Sources/Logout.swift"]},
        {"CoreTests", "CoreSuite", "testCore", ["Core/Sources/Core.swift"]}
      ])

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs"

      record = fn version, modules, baseline_sha ->
        conn = if version, do: put_req_header(conn, "x-tuist-cli-version", version), else: conn

        params = %{
          @run_params
          | head_sha: "head",
            commit_sha: "head",
            baseline_sha: baseline_sha,
            git_branch: project.default_branch,
            modules: modules
        }

        params = if baseline_sha, do: params, else: Map.delete(params, :baseline_sha)

        assert %{"id" => id, "outcome" => "fallback", "reason" => "run_policy_all_tests"} =
                 conn |> post(path, params) |> json_response(:ok)

        {:ok, run} = Storage.get_run(project.id, id)
        counts = {run.requested_count, run.selected_count, run.skipped_count}
        {Enum.sort(run.requested_modules), run.skipped_modules, counts}
      end

      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]

      for version <- ["4.220.0-rc.1", "4.220.1", "4.221.0-canary.108"] do
        assert {version, record.(version, modules, "base")} ==
                 {version, {["AppTests"], %{"CoreTests" => 1}, {3, 2, 1}}}
      end

      # Without a version (another client) or with one that doesn't parse (a
      # development build), the client counts as current.
      for version <- ["4.221.0-canary.109", "4.221.0-rc.1", "4.221.0", "x.y.z", nil] do
        assert {version, record.(version, modules, "base")} ==
                 {version, {["AppTests", "CoreTests"], %{}, {3, 3, 0}}}
      end

      # Hashing skipped every module, so nothing ran.
      all_skipped = Enum.map(modules, &%{&1 | skipped: true})

      assert record.("4.220.0-rc.1", all_skipped, "base") ==
               {[], %{"AppTests" => 2, "CoreTests" => 1}, {3, 0, 3}}

      # Without a baseline there's nothing to count the tests from.
      assert record.("4.220.0-rc.1", modules, nil) == {["AppTests"], %{"CoreTests" => 0}, {0, 0, 0}}
    end

    test "falls back when a changed file matches a project's tracked pattern", %{
      conn: conn,
      user: user,
      project: project
    } do
      CoverageFixtures.seed_history(user.account, [
        CoverageFixtures.commit("base", [], 0),
        CoverageFixtures.commit("head", ["base"], 1)
      ])

      baseline_run(user, project, [{"AppTests", "LoginTests", "testLogin", ["App/Sources/Login.swift"]}])

      response =
        conn
        |> post(
          ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs",
          Map.put(
            %{
              @run_params
              | head_sha: "head",
                commit_sha: "head",
                baseline_sha: "base",
                changed_files: [%{path: "Fixtures/users.json", status: "M", blob: "b1", affected_modules: []}],
                changed_files_count: 1
            },
            :tracked_files,
            ["Fixtures/**", "!Fixtures/README.md"]
          )
        )
        |> json_response(:ok)

      assert %{
               "id" => id,
               "outcome" => "fallback",
               "reason" => "tracked_file_changed",
               "matched_path" => "Fixtures/users.json",
               "matched_pattern" => "Fixtures/**",
               "matched_pattern_default" => false
             } = response

      assert_schema(response, "TestImpactRun", Spec.spec())

      assert {:ok, %{tracked_files: ["Fixtures/**", "!Fixtures/README.md"], matched_pattern: "Fixtures/**"}} =
               Storage.get_run(project.id, id)
    end

    test "uses and retains the generic scope when deciding a run", %{conn: conn, user: user, project: project} do
      {:ok, project} = Tuist.Projects.update_project(project, %{build_system: :once})

      CoverageFixtures.seed_history(user.account, [
        CoverageFixtures.commit("base", [], 0),
        CoverageFixtures.commit("head", ["base"], 1)
      ])

      baseline_run(
        user,
        project,
        [{"tests", "math", "adds", ["src/add.go"]}, {"tests", "math", "subtracts", ["src/subtract.go"]}],
        %{scheme: "workspace-tests", platform: "linux"}
      )

      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs"

      params = %{
        build_system: "once",
        head_sha: "head",
        baseline_sha: "base",
        scope: "workspace-tests",
        coverage_policy: "instrumented",
        platform: "linux",
        modules: [%{name: "tests"}],
        changed_files: [%{path: "src/add.go", status: "M", blob: "new-add", affected_modules: ["tests"]}]
      }

      response = conn |> post(path, params) |> json_response(:ok)

      assert %{
               "id" => id,
               "outcome" => "selected",
               "counts" => %{"requested" => 2, "selected" => 1, "skipped" => 1},
               "skipped_tests" => [%{"module" => "tests", "suite" => "math", "name" => "subtracts"}]
             } = response

      assert {:ok,
              %{
                build_context: %{"scheme" => "workspace-tests", "coverage_policy" => "instrumented"},
                build_system: "once"
              }} =
               Storage.get_run(project.id, id)

      assert conn |> post(path, %{params | scope: "other-tests"}) |> json_response(:ok) |> Map.take(["outcome", "reason"]) ==
               %{"outcome" => "fallback", "reason" => "no_baseline"}
    end

    test "rejects a changed file without a path or status", %{conn: conn, user: user, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs",
          %{@run_params | changed_files: [%{path: "App/Sources/Login.swift"}]}
        )

      assert json_response(conn, :bad_request)
    end

    test "requires the build system, the head commit and the modules", %{conn: conn, user: user, project: project} do
      path = ~p"/api/projects/#{user.account.name}/#{project.name}/tests/selective-testing/coverage/runs"

      assert conn |> post(path, %{build_system: "xcode"}) |> json_response(:bad_request)
      assert conn |> post(path, %{build_system: "xcode", head_sha: "head"}) |> json_response(:bad_request)

      assert conn
             |> post(path, %{build_system: "xcode", head_sha: "head", modules: [%{skipped: true}]})
             |> json_response(:bad_request)
    end
  end

  describe "TestImpactRun" do
    test "describes a selection with its skip list and a fallback with its reason" do
      assert_schema(
        %{
          "id" => UUIDv7.generate(),
          "outcome" => "selected",
          "counts" => %{"requested" => 10, "skipped" => 7, "selected" => 3},
          "skipped_tests" => [
            %{"module" => "AppTests", "suite" => "LoginTests", "name" => "testLogout"},
            %{"module" => "CoreTests"}
          ]
        },
        "TestImpactRun",
        Spec.spec()
      )

      assert_schema(
        %{
          "id" => UUIDv7.generate(),
          "outcome" => "fallback",
          "reason" => "tracked_file_changed",
          "matched_path" => "Package.resolved",
          "matched_pattern" => "**/Package.resolved",
          "matched_pattern_default" => true
        },
        "TestImpactRun",
        Spec.spec()
      )
    end
  end
end
