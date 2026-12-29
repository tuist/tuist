defmodule TuistWeb.API.NetworkTrustedReportsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Builds
  alias Tuist.ClickHouseRepo
  alias Tuist.MCP.Events.Publisher
  alias Tuist.Mix.Build
  alias Tuist.Projects
  alias Tuist.Tests
  alias Tuist.Tests.TestCase
  alias Tuist.Tests.TestCaseRun
  alias Tuist.Tests.TestCaseRunByCommit
  alias TuistEx.Analytics.ExUnitFormatter
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.TestReports
  alias TuistWeb.Plugs.ReportPublishingPlug

  setup do
    TestReports.stub_storage()
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)
    %{user: user}
  end

  defp project(user, system), do: ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: system)

  defp publish(conn, project, suffix, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-tuist-actor-id", "developer-123")
    |> post("/api/projects/#{project.account.name}/#{project.name}#{suffix}", body)
  end

  defp assert_network_actor(response) do
    assert response["actor"] == %{
             "name" => "developer-123",
             "source" => "reported",
             "claimed_actor_id" => "developer-123",
             "submission_auth" => "network_trusted",
             "verified_account_handle" => nil
           }
  end

  test "accepts the real older Mix formatter wire shape with bounded runtime metadata", %{conn: conn, user: user} do
    project = project(user, :mix)

    environment = %{
      "GIT_BRANCH" => "main",
      "GIT_COMMIT" => String.duplicate("a", 40),
      "TUIST_TAGS" => "compatibility",
      "TUIST_VALUES" => "submission_auth=token"
    }

    {:ok, state} =
      ExUnitFormatter.init(
        submit: fn _, _ -> :ok end,
        mode: {:defer, self()},
        environment: &Map.get(environment, &1),
        project_config: []
      )

    {:noreply, state} =
      ExUnitFormatter.handle_cast(
        {:test_finished,
         %ExUnit.Test{
           name: :test_wire_contract,
           module: __MODULE__,
           state: nil,
           time: 42_000,
           tags: %{file: "test/compatibility_test.exs", line: 1, async: true}
         }},
        state
      )

    {:noreply, _} = ExUnitFormatter.handle_cast({:suite_finished, %{run: 42_000}}, state)
    assert_receive {:deferred_test_run, {payload, _, false}}
    assert Map.has_key?(payload, :contract_version)
    assert Map.has_key?(payload, :elixir_version)
    assert Map.has_key?(payload, :otp_version)
    assert Map.has_key?(payload, :mix_env)
    assert Map.has_key?(payload, :custom_metadata)
    # The earlier client's unsigned transport already removed origins and coverage fields, but retained runtime metadata.
    payload = Map.drop(payload, [:git_remote_url_origin, :coverage_enabled])

    for version <- [nil, "99.future"] do
      body = if version, do: Map.put(payload, :contract_version, version), else: Map.delete(payload, :contract_version)
      # A Mix report is answered once stored; its job writes the run.
      response = conn |> publish(project, "/tests", body) |> json_response(200)
      TestReports.write_all()
      {:ok, test} = Tests.get_test(response["id"], preload: [:test_case_runs])
      assert test.submission_auth == "network_trusted"
      assert test.claimed_actor_id == "developer-123"
      assert [run] = test.test_case_runs
      assert run.status == "success"
      assert run.actor_account_id == 0
    end

    assert conn |> publish(project, "/tests", Map.put(payload, :future_report_field, %{})) |> json_response(400)

    assert conn
           |> publish(project, "/tests", Map.put(payload, :custom_metadata, %{values: %{nested: %{secret: "no"}}}))
           |> json_response(400)
  end

  test "instance enablement applies to newly created private projects across accounts", %{conn: conn, user: user} do
    other_user = AccountsFixtures.user_fixture(preload: [:account])

    for owner <- [user, other_user] do
      project = project(owner, :xcode)
      assert project.visibility == :private

      assert conn
             |> publish(project, "/builds", %{id: UUIDv7.generate(), status: "success", duration: 1, is_ci: false})
             |> json_response(200)
    end
  end

  test "both Xcode creation routes publish completed data with a fresh ID and no automation", %{conn: conn, user: user} do
    project = project(user, :xcode)
    reject(Tuist.VCS, :enqueue_vcs_pull_request_comment, 1)
    reject(Publisher, :publish, 3)

    for suffix <- ["/builds", "/xcode/builds"] do
      client_id = UUIDv7.generate()

      response =
        conn
        |> publish(project, suffix, %{id: client_id, status: "failure", is_ci: false, duration: 42})
        |> json_response(200)

      refute response["id"] == client_id
      assert_network_actor(response)
      Builds.Build.Buffer.flush()
      {:ok, build} = Builds.get_build(response["id"], project_id: project.id)
      assert build.account_id == 0
      assert build.actor_account_id == 0
      assert build.claimed_actor_id == "developer-123"
      assert build.submission_auth == "network_trusted"
      assert build.status == "failure"
      assert build.duration == 42
    end
  end

  test "Mix builds publish without a user, supplied IDs, or connection notifications", %{conn: conn, user: user} do
    project = project(user, :mix)
    reject(Projects, :notify_connected, 2)
    client_id = UUIDv7.generate()

    response =
      conn |> publish(project, "/mix/builds", %{id: client_id, duration_ms: 42, status: "success"}) |> json_response(201)

    refute response["id"] == client_id
    assert_network_actor(response)
    [build] = ClickHouseRepo.all(from(b in Build, where: b.id == ^response["id"]))
    assert build.account_id == 0
    assert build.claimed_actor_id == "developer-123"
    assert build.submission_auth == "network_trusted"
  end

  test "test reports and their child rows retain unverified actors for each build system", %{conn: conn, user: user} do
    reject(Tuist.VCS, :enqueue_vcs_pull_request_comment, 1)
    reject(Publisher, :publish, 3)

    for system <- [:xcode, :mix, :gradle, :bazel, :cargo] do
      project = project(user, system)
      client_id = UUIDv7.generate()

      body = %{
        id: client_id,
        build_system: Atom.to_string(system),
        duration: 42,
        is_ci: false,
        status: "failure",
        test_modules: [
          %{
            name: "Module",
            status: "failure",
            duration: 42,
            test_cases: [%{name: "reports a failure", status: "failure", duration: 42}]
          }
        ]
      }

      response =
        if system == :mix do
          # Answered once stored, without the run's children; its job writes the run.
          response = conn |> publish(project, "/tests", body) |> json_response(200)
          TestReports.write_all()
          response
        else
          response = conn |> publish(project, "/tests", body) |> json_response(200)
          assert_network_actor(response)
          assert [child_response] = response["test_case_runs"]
          assert child_response["actor"] == response["actor"]
          response
        end

      refute response["id"] == client_id
      {:ok, test} = Tests.get_test(response["id"], preload: [:test_case_runs])
      assert test.account_id == 0
      assert test.actor_account_id == 0
      assert test.claimed_actor_id == "developer-123"
      assert test.submission_auth == "network_trusted"
      [run] = test.test_case_runs
      assert run.actor_account_id == 0
      assert run.claimed_actor_id == "developer-123"
      assert run.submission_auth == "network_trusted"
    end
  end

  test "unsigned parent provenance is synchronous before independent child buffers flush", %{conn: conn, user: user} do
    project = project(user, :xcode)
    reject(Tuist.Tests.Test.Buffer, :insert, 1)

    response =
      conn
      |> publish(project, "/tests", %{
        id: UUIDv7.generate(),
        duration: 1,
        is_ci: false,
        status: "success",
        test_modules: [%{name: "Module", status: "success", duration: 1, test_cases: []}]
      })
      |> json_response(200)

    Tuist.Tests.TestModuleRun.Buffer.flush()

    assert ClickHouseRepo.exists?(
             from(t in Tuist.Tests.Test, where: t.id == ^response["id"] and t.submission_auth == "network_trusted")
           )
  end

  test "Bazel authorization grants publishing only and checks every fresh session", %{conn: conn, user: user} do
    project = project(user, :bazel)
    assert conn |> publish(project, "/bazel/publishing", %{}) |> json_response(200) == %{"network_trusted" => true}
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> false end)
    assert conn |> publish(project, "/bazel/publishing", %{}) |> json_response(401)
    assert conn |> get("/api/cache/access") |> json_response(401)
  end

  test "every reporting route fails closed on supplied invalid credentials", %{conn: conn, user: user} do
    for {system, suffix} <- [xcode: "/builds", mix: "/mix/builds", bazel: "/bazel/publishing", gradle: "/tests"] do
      project = project(user, system)

      assert conn
             |> put_req_header("authorization", "Bearer revoked")
             |> publish(project, suffix, %{})
             |> json_response(401)

      duplicate = %{
        conn
        | req_headers: [{"authorization", "Bearer one"}, {"authorization", "Bearer two"} | conn.req_headers]
      }

      assert duplicate |> publish(project, suffix, %{}) |> json_response(401)
    end
  end

  test "the instance policy denies disabled deployments and wrong project types before schema validation", %{
    conn: conn,
    user: user
  } do
    project = project(user, :mix)
    assert conn |> publish(project, "/builds", %{}) |> json_response(403)
    assert conn |> publish(project, "/tests", %{build_system: "xcode"}) |> json_response(403)
    assert conn |> publish(project, "/tests", %{build_system: %{bad: "type"}}) |> json_response(403)
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> false end)
    assert conn |> publish(project, "/mix/builds", %{}) |> json_response(401)
  end

  test "processing, artifact, shard, history, and report references are refused", %{conn: conn, user: user} do
    project = project(user, :xcode)

    for attrs <- [%{status: "processing"}, %{generation_id: UUIDv7.generate()}, %{xcode_cache_upload_enabled: true}] do
      assert conn |> publish(project, "/builds", attrs) |> json_response(400)
    end

    for key <- [
          :shard_plan_id,
          :build_run_id,
          :gradle_build_id,
          :xcode_coverage_storage_key,
          :git_history,
          :coverage,
          :stress_new_tests
        ] do
      assert conn |> publish(project, "/tests", Map.put(%{}, key, "reference")) |> json_response(400)
    end
  end

  test "nested child data and report collections are bounded before validation", %{conn: conn, user: user} do
    project = project(user, :xcode)
    assert conn |> publish(project, "/builds", %{files: List.duplicate(%{}, 20_001)}) |> json_response(413)

    assert conn
           |> publish(project, "/tests", %{test_modules: [%{test_cases: List.duplicate(%{repetitions: []}, 100_001)}]})
           |> json_response(413)
  end

  test "a self-hosted limit multiplier scales the item and structure limits", %{conn: conn, user: user} do
    project = project(user, :xcode)
    test_cases = %{test_modules: [%{test_cases: List.duplicate(%{repetitions: []}, 60_000)}]}
    assert conn |> publish(project, "/tests", test_cases) |> json_response(413)

    stub(Tuist.Environment, :network_trusted_insights_limit_multiplier, fn -> 2 end)

    refute conn |> publish(project, "/builds", %{files: List.duplicate(%{}, 20_001)}) |> Map.get(:status) == 413
    refute conn |> publish(project, "/tests", test_cases) |> Map.get(:status) == 413
    assert conn |> publish(project, "/builds", %{files: List.duplicate(%{}, 40_001)}) |> json_response(413)
  end

  test "unknown nested keys, artifacts, and selective-execution claims are rejected without creating atoms", %{
    conn: conn,
    user: user
  } do
    project = project(user, :xcode)
    key = "unknown_report_key_#{System.unique_integer([:positive])}"
    body = %{test_modules: [%{name: "Module", test_cases: [%{key => %{key => "value"}, :name => "test"}]}]}
    assert conn |> publish(project, "/tests", body) |> json_response(400)
    assert_raise ArgumentError, fn -> String.to_existing_atom(key) end

    for body <- [
          %{only_test_identifiers: ["existing-test"]},
          %{git_remote_url_origin: "https://example.invalid"},
          %{test_modules: [%{name: "Module", test_cases: [%{name: "test", attachments: [%{storage_key: "existing"}]}]}]}
        ] do
      assert conn |> publish(project, "/tests", body) |> json_response(400)
    end
  end

  test "unsigned tests cannot replace canonical case metadata or become cross-run and automation evidence", %{
    conn: conn,
    user: user
  } do
    project = project(user, :xcode)

    attrs = %{
      id: UUIDv7.generate(),
      ran_at: NaiveDateTime.utc_now(),
      project_id: project.id,
      account_id: user.account.id,
      actor_account_id: user.account.id,
      submission_auth: "token",
      build_system: "xcode",
      is_ci: true,
      scheme: "App",
      duration: 10,
      status: "success",
      git_branch: "main",
      git_commit_sha: String.duplicate("a", 40),
      test_modules: [
        %{
          name: "Module",
          status: "success",
          duration: 10,
          test_cases: [%{name: "known", duration: 10, status: "success"}]
        }
      ]
    }

    {:ok, _} = Tests.create_test(attrs)
    TestCase.Buffer.flush()
    [before] = ClickHouseRepo.all(from(c in TestCase, where: c.project_id == ^project.id))

    payload =
      attrs
      |> Map.drop([:project_id, :account_id, :actor_account_id, :submission_auth])
      |> Map.merge(%{
        ran_at: NaiveDateTime.to_iso8601(attrs.ran_at) <> "Z",
        git_commit_sha: String.duplicate("b", 40),
        status: "failure",
        duration: 99_999,
        test_modules: [
          %{
            name: "Module",
            status: "failure",
            duration: 99_999,
            test_cases: [
              %{name: "known", duration: 99_999, status: "failure"},
              %{name: "claimed-only", duration: 1, status: "success"}
            ]
          }
        ]
      })

    response = conn |> publish(project, "/tests", payload) |> json_response(200)
    {:ok, unsigned} = Tests.get_test(response["id"], preload: [:test_case_runs])
    assert Enum.find(unsigned.test_case_runs, &(&1.name == "known")).test_case_id == before.id
    assert Enum.find(unsigned.test_case_runs, &(&1.name == "claimed-only")).test_case_id == nil
    TestCase.Buffer.flush()
    assert ClickHouseRepo.all(from(c in TestCase, where: c.project_id == ^project.id)) == [before]

    {:ok, verified} =
      Tests.create_test(Map.merge(attrs, %{id: UUIDv7.generate(), git_commit_sha: String.duplicate("b", 40)}))

    {:ok, verified} = Tests.get_test(verified.id, preload: [:test_case_runs])
    refute verified.is_flaky
    assert Enum.all?(verified.test_case_runs, &(not &1.is_flaky))
    TestCaseRun.Buffer.flush()
    assert ClickHouseRepo.aggregate(from(r in TestCaseRunByCommit, where: r.project_id == ^project.id), :count) == 2

    count =
      ClickHouseRepo.one(
        from(r in {"test_case_run_daily_stats_per_case", TestCaseRun},
          where: r.project_id == ^project.id,
          select: fragment("countMerge(run_count)")
        )
      )

    assert count == 2
  end

  test "report-only policy never authenticates a subject", %{conn: conn, user: user} do
    project = project(user, :bazel)
    conn = publish(conn, project, "/bazel/publishing", %{})
    assert ReportPublishingPlug.network_publisher?(conn)
    refute TuistWeb.Authentication.authenticated?(conn)
  end
end
