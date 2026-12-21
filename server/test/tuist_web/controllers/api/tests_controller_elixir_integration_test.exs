defmodule TuistWeb.API.TestsControllerElixirIntegrationTest do
  # End-to-end: drives the tuist_ex ExUnit formatter with synthetic
  # ExUnit.Test lifecycle events, posts what it reports to the real /tests
  # controller (no Mimic on Tuist.Tests), and asserts that ClickHouse
  # ends up with granular test_case_run rows.
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query
  import Phoenix.ConnTest

  alias Tuist.ClickHouseRepo
  alias Tuist.Shards.ShardRun
  alias Tuist.Storage
  alias Tuist.Tests.TestCaseRun
  alias Tuist.Tests.TestCaseRunByTestRun
  alias Tuist.Tests.Workers.IngestTestReportWorker
  alias TuistEx.Analytics.ExUnitFormatter
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.TestReports
  alias TuistWeb.Authentication

  @endpoint TuistWeb.Endpoint

  setup %{conn: conn} do
    objects = TestReports.stub_storage()
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)

    conn =
      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")

    %{conn: conn, user: user, project: project, objects: objects}
  end

  defp new_test(overrides) do
    struct(
      ExUnit.Test,
      Keyword.merge(
        [
          name: :"test example",
          module: SomeModuleTest,
          state: nil,
          time: 1_000,
          tags: %{describe: nil, file: "test/some_test.exs", line: 1}
        ],
        overrides
      )
    )
  end

  # The plugin hands its report to the test, which posts it. The request is
  # then made by the process that owns the database connections, so the test
  # needs no shared state and can run next to others.
  defp report_to(test),
    do: fn payload, _opts ->
      send(test, {:report, payload})
      :ok
    end

  defp environment("GIT_BRANCH"), do: "main"
  defp environment("GIT_COMMIT"), do: "0000000000000000000000000000000000000000"
  defp environment("GIT_REMOTE_URL"), do: "https://github.com/acme/widgets.git"
  defp environment(_name), do: nil

  defp post_report(conn, user, project) do
    assert_receive {:report, payload}, 5_000
    post(conn, "/api/projects/#{user.account.name}/#{project.name}/tests", payload)
  end

  test "tells the page waiting for a Mix project that the user reached it", %{conn: conn, user: user} do
    project = ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :mix)
    Tuist.PubSub.subscribe("projects.#{project.id}")

    {:ok, pid} = GenServer.start_link(ExUnitFormatter, submit: report_to(self()), environment: &environment/1)

    for event <- [{:suite_started, []}, {:test_finished, new_test([])}, {:suite_finished, %{run: 1_000}}],
        do: GenServer.cast(pid, event)

    assert conn |> post_report(user, project) |> json_response(:ok)

    user_id = user.id
    assert_receive {:show, %{user: %{id: ^user_id}}}
  end

  test "posts an ExUnit run and lands test_case_run rows in ClickHouse with per-case granularity",
       %{
         conn: conn,
         user: user,
         project: project
       } do
    {:ok, pid} = GenServer.start_link(ExUnitFormatter, submit: report_to(self()), environment: &environment/1)

    stacktrace = [
      {GreeterTest, :"test stumbles", 1, [file: ~c"test/greeter_test.exs", line: 42]}
    ]

    events = [
      {:suite_started, [max_cases: 8]},
      {:test_finished,
       new_test(
         name: :"test greets the world",
         module: GreeterTest,
         time: 4_200,
         tags: %{describe: "greetings", file: "test/greeter_test.exs", line: 3}
       )},
      {:test_finished,
       new_test(
         name: :"test greets the world in Portuguese",
         module: GreeterTest,
         time: 500,
         tags: %{describe: "greetings", file: "test/greeter_test.exs", line: 15}
       )},
      {:test_finished,
       new_test(
         name: :"test stumbles",
         module: GreeterTest,
         state: {:failed, [{:error, %RuntimeError{message: "boom in greeter"}, stacktrace}]},
         time: 3_000,
         tags: %{describe: nil, file: "test/greeter_test.exs", line: 40}
       )},
      {:test_finished,
       new_test(
         name: :"test skipped for now",
         module: GreeterTest,
         state: {:skipped, "not ready"},
         time: 0,
         tags: %{describe: nil, file: "test/greeter_test.exs", line: 60}
       )},
      {:suite_finished, %{run: 8_000, load: 200}}
    ]

    Enum.each(events, &GenServer.cast(pid, &1))
    :ok = GenServer.stop(pid)
    assert %{status: 200} = post_report(conn, user, project)
    TestReports.write_all()

    # Query ClickHouse for the test_case_runs written by the run. The exact
    # test_run_id is opaque here (the formatter generated it), so we look up
    # by module_name — no other module runs are seeded in this test.
    test_case_runs =
      ClickHouseRepo.all(
        from(r in TestCaseRun,
          where: r.module_name == ^"GreeterTest",
          order_by: [asc: r.name]
        )
      )

    names =
      test_case_runs
      |> Enum.map(& &1.name)
      |> Enum.sort()

    assert names == [
             "greets the world",
             "greets the world in Portuguese",
             "skipped for now",
             "stumbles"
           ]

    by_name = Map.new(test_case_runs, &{&1.name, &1})

    assert by_name["greets the world"].status == "success"
    assert by_name["greets the world"].suite_name == "greetings"
    assert by_name["greets the world"].duration == 4

    assert by_name["greets the world in Portuguese"].suite_name == "greetings"

    assert by_name["stumbles"].status == "failure"
    assert by_name["stumbles"].suite_name in [nil, ""]
    assert by_name["stumbles"].duration == 3

    assert by_name["skipped for now"].status == "skipped"

    # And the per-test-run projection populates too, proving the module→case
    # granularity is written all the way down for dashboards to query.
    test_run_id = hd(test_case_runs).test_run_id

    projected =
      ClickHouseRepo.all(
        from(r in TestCaseRunByTestRun,
          where: r.test_run_id == ^test_run_id
        )
      )

    assert length(projected) == length(test_case_runs)
  end

  test "flags a failure as flaky when the same test also passed on the commit in CI", %{
    conn: conn,
    user: user,
    project: project
  } do
    environment = fn
      "CI" -> "true"
      "GIT_COMMIT" -> "5f2c1e9a7b3d4c6e8f0a1b2c3d4e5f6a7b8c9d0e"
      name -> environment(name)
    end

    run = fn state ->
      {:ok, pid} = GenServer.start_link(ExUnitFormatter, submit: report_to(self()), environment: environment)

      Enum.each(
        [
          {:suite_started, [max_cases: 8]},
          {:test_finished,
           new_test(
             name: :"test delivery retries on a timeout",
             module: FlakyDeliveryTest,
             state: state,
             time: 2_000,
             tags: %{describe: "delivery", test_type: :test, file: "test/flaky_delivery_test.exs", line: 3}
           )},
          {:suite_finished, %{run: 2_000, load: 100}}
        ],
        &GenServer.cast(pid, &1)
      )

      :ok = GenServer.stop(pid)
      assert %{status: 200} = post_report(conn, user, project)
      TestReports.write_all()
    end

    runs = fn ->
      ClickHouseRepo.all(
        from(r in TestCaseRun,
          where: r.module_name == ^"FlakyDeliveryTest",
          group_by: r.id,
          select: %{
            status: fragment("argMax(?, ?)", r.status, r.inserted_at),
            is_flaky: fragment("argMax(?, ?)", r.is_flaky, r.inserted_at)
          }
        )
      )
    end

    run.(nil)
    assert [%{is_flaky: false}] = runs.()

    # The same test fails on a rerun of the commit: a failure that does not
    # reproduce. Only the failing run is flagged. (When the failure comes
    # first, the server flags it afterwards through a background job.)
    run.({:failed, [{:error, %RuntimeError{message: "timed out"}, []}]})

    assert %{"failure" => true, "success" => false} = Map.new(runs.(), &{to_string(&1.status), &1.is_flaky})
  end

  test "merges the shards of a Mix test run into one run", %{conn: conn, user: user, project: project} do
    %{plan: plan, shard_count: 2} =
      Tuist.Shards.create_shard_plan(project, %{
        reference: "mix-shards-#{System.unique_integer([:positive])}",
        modules: ["AccountsTest", "OrdersTest"],
        shard_total: 2
      })

    report = fn shard_index, module, status ->
      post(conn, "/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: UUIDv7.generate(),
        build_system: "mix",
        duration: 100,
        # The plugin reports when the run started, with a zone.
        ran_at: "2026-10-02T07:55:49.022154Z",
        is_ci: true,
        status: status,
        shard_plan_id: plan.id,
        shard_index: shard_index,
        test_modules: [
          %{name: module, status: status, duration: 100, test_cases: [%{name: "works", status: status, duration: 100}]}
        ]
      })
    end

    assert %{status: 200} = report.(0, "AccountsTest", "success")
    assert %{status: 200} = report.(1, "OrdersTest", "failure")
    TestReports.write_all()

    shard_runs =
      ClickHouseRepo.all(
        from(r in ShardRun,
          where: r.shard_plan_id == ^plan.id,
          select: {r.shard_index, r.test_run_id}
        )
      )

    # Both shards report into the same test run.
    assert [0, 1] = shard_runs |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()
    assert [_one_run] = shard_runs |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    assert ["AccountsTest", "OrdersTest"] =
             from(r in TestCaseRun, where: r.project_id == ^project.id, select: r.module_name, distinct: true)
             |> ClickHouseRepo.all()
             |> Enum.sort()
  end

  describe "a Mix report" do
    defp post_async(conn, user, project, payload),
      do: post(conn, "/api/projects/#{user.account.name}/#{project.name}/tests", payload)

    test "is answered before the run is written, which the job then writes", %{
      conn: conn,
      user: user,
      project: project,
      objects: objects
    } do
      {:ok, pid} = GenServer.start_link(ExUnitFormatter, submit: report_to(self()), environment: &environment/1)

      for event <- [
            {:suite_started, [max_cases: 8]},
            {:test_finished, new_test(name: :"test greets", module: AsyncGreeterTest)},
            {:test_finished, new_test(name: :"test waves", module: AsyncGreeterTest)},
            {:suite_finished, %{run: 2_000, load: 100}}
          ],
          do: GenServer.cast(pid, event)

      :ok = GenServer.stop(pid)
      assert_receive {:report, payload}, 5_000

      conn = post_async(conn, user, project, payload)

      # The same `Test` body a written run is answered with, as Xcode remote
      # mode's processing reports get: the report's duration and no test case runs.
      assert %{
               "type" => "test",
               "id" => id,
               "url" => url,
               "project_id" => project_id,
               "duration" => duration,
               "actor" => %{"name" => _},
               "test_case_runs" => []
             } = json_response(conn, :ok)

      assert id == payload.id
      assert project_id == project.id
      assert duration == payload.duration
      assert url =~ "/tests/test-runs/#{id}"

      # Nothing of the run is written yet, only the report is stored.
      assert {:error, :not_found} = Tuist.Tests.get_test(id)
      assert map_size(Agent.get(objects, & &1)) == 1

      TestReports.write_all()

      assert {:ok, run} = Tuist.Tests.get_test(id, preload: [:test_case_runs])
      assert run.build_system == "mix"
      assert run.account_id == user.account.id
      assert run.test_case_runs |> Enum.map(& &1.name) |> Enum.sort() == ["greets", "waves"]
      assert Agent.get(objects, & &1) == %{}
    end

    test "a retry of the same report is answered again without a second job", %{
      conn: conn,
      user: user,
      project: project,
      objects: objects
    } do
      payload = mix_report(UUIDv7.generate(), "RetriedTest")

      assert %{"id" => id} = conn |> post_async(user, project, payload) |> json_response(:ok)
      assert %{"id" => ^id} = conn |> post_async(user, project, payload) |> json_response(:ok)
      assert [_job] = all_enqueued(worker: IngestTestReportWorker)

      TestReports.write_all()
      assert Agent.get(objects, & &1) == %{}

      # Once the run is stored, a retry that outlived the request's claim is
      # answered from it, without storing the report again.
      Tuist.Repo.delete_all(Tuist.IdempotentRequests.Claim)
      assert %{"id" => ^id} = conn |> post_async(user, project, payload) |> json_response(:ok)
      assert Agent.get(objects, & &1) == %{}
    end

    test "is refused before anything is stored when its evidence key isn't the run's own", %{
      conn: conn,
      user: user,
      project: project
    } do
      reject(&Storage.put_object/3)

      payload =
        UUIDv7.generate()
        |> mix_report("RefusedTest")
        |> Map.put(:coverage_evidence, %{storage_key: "other/project/runs/x/coverage_evidence.ndjson.deflate"})

      assert conn |> post_async(user, project, payload) |> json_response(:bad_request)
      assert all_enqueued(worker: IngestTestReportWorker) == []
    end

    test "asks to be retried, storing nothing, while its shard plan isn't visible", %{
      conn: conn,
      user: user,
      project: project
    } do
      reject(&Storage.put_object/3)
      payload = UUIDv7.generate() |> mix_report("EarlyShardTest") |> Map.put(:shard_plan_id, UUIDv7.generate())

      conn = post_async(conn, user, project, payload)

      assert json_response(conn, :service_unavailable)
      assert get_resp_header(conn, "retry-after") == ["1"]
      assert all_enqueued(worker: IngestTestReportWorker) == []
    end

    test "merges shards whose jobs run in any order into one run", %{conn: conn, user: user, project: project} do
      %{plan: plan, shard_count: 2} =
        Tuist.Shards.create_shard_plan(project, %{
          reference: "mix-async-shards-#{System.unique_integer([:positive])}",
          modules: ["AsyncAccountsTest", "AsyncOrdersTest"],
          shard_total: 2
        })

      for {module, index} <- [{"AsyncAccountsTest", 0}, {"AsyncOrdersTest", 1}] do
        payload =
          UUIDv7.generate() |> mix_report(module) |> Map.merge(%{shard_plan_id: plan.id, shard_index: index})

        assert conn |> post_async(user, project, payload) |> json_response(:ok)
      end

      TestReports.write_all(&Enum.reverse/1)

      assert [_one_run] =
               from(r in ShardRun, where: r.shard_plan_id == ^plan.id, select: r.test_run_id)
               |> ClickHouseRepo.all()
               |> Enum.uniq()

      assert ["AsyncAccountsTest", "AsyncOrdersTest"] =
               from(r in TestCaseRun, where: r.project_id == ^project.id, select: r.module_name, distinct: true)
               |> ClickHouseRepo.all()
               |> Enum.sort()
    end

    test "an Xcode report is still answered with its written test case runs", %{
      conn: conn,
      user: user,
      project: project
    } do
      payload = UUIDv7.generate() |> mix_report("XcodeTests") |> Map.put(:build_system, "xcode")

      assert %{"test_case_runs" => [%{"id" => _, "name" => "works"}]} =
               conn |> post_async(user, project, payload) |> json_response(:ok)

      assert all_enqueued(worker: IngestTestReportWorker) == []
    end
  end

  defp mix_report(id, module) do
    %{
      id: id,
      build_system: "mix",
      duration: 100,
      is_ci: true,
      status: "success",
      test_modules: [
        %{
          name: module,
          status: "success",
          duration: 100,
          test_cases: [%{name: "works", status: "success", duration: 100}]
        }
      ]
    }
  end
end
