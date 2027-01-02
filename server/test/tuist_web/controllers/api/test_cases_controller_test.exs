defmodule TuistWeb.API.TestCasesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.IngestRepo
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.TestCase
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Utilities
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  describe "GET /api/projects/:account_handle/:project_handle/tests/test-cases" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "lists test cases for a project", %{conn: conn, user: user, project: project} do
      # Given
      last_ran_at = NaiveDateTime.utc_now()

      test_case_one =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample1",
          module_name: "MyTests",
          last_ran_at: last_ran_at
        )

      test_case_two =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample2",
          module_name: "OtherTests",
          is_flaky: true,
          last_ran_at: last_ran_at
        )

      stub(Tests, :list_test_cases, fn _project_id, _options ->
        {[test_case_one, test_case_two],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 2,
           total_pages: 1
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases")

      # Then
      response = json_response(conn, :ok)

      assert length(response["test_cases"]) == 2

      first_test_case = Enum.find(response["test_cases"], &(&1["name"] == "testExample1"))
      assert first_test_case["module"]["name"] == "MyTests"
      assert first_test_case["suite"]["name"] == "TestSuite"
      assert first_test_case["is_flaky"] == false
      assert first_test_case["is_quarantined"] == false
      assert first_test_case["url"] =~ test_case_one.id

      second_test_case = Enum.find(response["test_cases"], &(&1["name"] == "testExample2"))
      assert second_test_case["module"]["name"] == "OtherTests"
      assert second_test_case["is_flaky"] == true
    end

    test "names muted nested suites by their innermost suite for CLIs that parse them that way", %{
      conn: conn,
      user: user,
      project: project
    } do
      # A legacy test case whose test now has a test case under its whole path, unmuted there.
      legacy =
        RunsFixtures.test_case_fixture(
          id: Tests.generate_test_case_id(project.id, "unmuted()", "AppTests", "Inner"),
          project_id: project.id,
          module_name: "AppTests",
          suite_name: "Inner",
          name: "unmuted()",
          state: "muted"
        )

      successor =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          module_name: "AppTests",
          suite_name: "Outer/Inner",
          name: "unmuted()"
        )

      nested =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          module_name: "AppTests",
          suite_name: "Outer/Inner",
          name: "muted()",
          state: "muted"
        )

      flat =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          module_name: "AppTests",
          suite_name: "Flat",
          name: "flat()",
          state: "muted"
        )

      IngestRepo.insert_all(TestCase, Enum.map([legacy, successor, nested, flat], &Utilities.insertable_attrs/1))

      muted = fn cli_version ->
        conn
        |> Headers.put_cli_version(cli_version)
        |> get("/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?state=muted&page_size=500")
        |> json_response(:ok)
        |> Map.fetch!("test_cases")
        |> MapSet.new(&"#{&1["module"]["name"]}/#{&1["suite"]["name"]}/#{&1["name"]}")
      end

      innermost = MapSet.new(["AppTests/Inner/muted()", "AppTests/Flat/flat()"])
      whole = MapSet.new(["AppTests/Outer/Inner/muted()", "AppTests/Inner/unmuted()", "AppTests/Flat/flat()"])

      # The parser that names suites by their whole path shipped in 4.216.7,
      # 4.217.0-rc.5 and 4.218.0-canary.44, so each release line has its own cutoff.
      for version <- ~w(4.215.1 4.216.0-rc.2 4.216.6 4.217.0-canary.54 4.217.0-rc.4 4.218.0-canary.43) do
        assert {version, muted.(version)} == {version, innermost}
      end

      for version <-
            ~w(4.216.7 4.216.8 4.217.0-rc.5 4.217.0 4.217.1 4.218.0-canary.44 4.218.0-rc.1 4.218.0 4.219.0-canary.1 5.0.0) do
        assert {version, muted.(version)} == {version, whole}
      end
    end

    test "lists no test cases when there are none", %{conn: conn, user: user, project: project} do
      # Given
      stub(Tests, :list_test_cases, fn _project_id, _options ->
        {[],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 0,
           total_pages: 0
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases")

      # Then
      response = json_response(conn, :ok)

      assert response["test_cases"] == []
    end

    test "filters test cases by flaky status", %{conn: conn, user: user, project: project} do
      # Given
      last_ran_at = NaiveDateTime.utc_now()

      flaky_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "flakyTest",
          is_flaky: true,
          last_ran_at: last_ran_at
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert %{field: :is_flaky, op: :==, value: true} in options.filters

        {[flaky_test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?flaky=true")

      # Then
      response = json_response(conn, :ok)

      assert length(response["test_cases"]) == 1
      assert hd(response["test_cases"])["name"] == "flakyTest"
      assert hd(response["test_cases"])["is_flaky"] == true
    end

    test "filters test cases by quarantined status", %{conn: conn, user: user, project: project} do
      # Given
      last_ran_at = NaiveDateTime.utc_now()

      quarantined_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "quarantinedTest",
          is_quarantined: true,
          last_ran_at: last_ran_at
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert %{field: :state, op: :in, value: ["muted", "skipped"]} in options.filters

        {[quarantined_test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?quarantined=true")

      # Then
      response = json_response(conn, :ok)

      assert length(response["test_cases"]) == 1
      assert hd(response["test_cases"])["name"] == "quarantinedTest"
      assert hd(response["test_cases"])["is_quarantined"] == true
    end

    test "marks skipped test cases as quarantined in response", %{conn: conn, user: user, project: project} do
      skipped_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "skippedTest",
          state: "skipped",
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :list_test_cases, fn _project_id, _options ->
        {[skipped_test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases")

      response = json_response(conn, :ok)

      assert [result] = response["test_cases"]
      assert result["state"] == "skipped"
      assert result["is_quarantined"] == true
    end

    test "filters test cases by explicit skipped state", %{conn: conn, user: user, project: project} do
      skipped_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "skippedTest",
          state: "skipped",
          last_ran_at: NaiveDateTime.utc_now()
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert %{field: :state, op: :==, value: "skipped"} in options.filters

        {[skipped_test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?state=skipped")

      response = json_response(conn, :ok)

      assert [%{"state" => "skipped"}] = response["test_cases"]
    end

    test "supports pagination", %{conn: conn, user: user, project: project} do
      # Given
      last_ran_at = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          last_ran_at: last_ran_at
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert options.page == 2
        assert options.page_size == 10

        {[test_case],
         %{
           has_next_page?: false,
           has_previous_page?: true,
           current_page: 2,
           page_size: 10,
           total_count: 11,
           total_pages: 2
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?page=2&page_size=10")

      # Then
      response = json_response(conn, :ok)

      assert length(response["test_cases"]) == 1
      assert response["pagination_metadata"]["current_page"] == 2
      assert response["pagination_metadata"]["page_size"] == 10
      assert response["pagination_metadata"]["total_count"] == 11
      assert response["pagination_metadata"]["total_pages"] == 2
      assert response["pagination_metadata"]["has_next_page"] == false
      assert response["pagination_metadata"]["has_previous_page"] == true
    end

    test "filters test cases by module_name", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          module_name: "TargetModule",
          last_ran_at: NaiveDateTime.utc_now()
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert %{field: :module_name, op: :==, value: "TargetModule"} in options.filters

        {[test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?module_name=TargetModule")

      # Then
      response = json_response(conn, :ok)
      assert length(response["test_cases"]) == 1
    end

    test "filters test cases by name and suite_name", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testSpecific",
          suite_name: "MySuite",
          last_ran_at: NaiveDateTime.utc_now()
        )

      expect(Tests, :list_test_cases, fn _project_id, options ->
        assert %{field: :name, op: :==, value: "testSpecific"} in options.filters
        assert %{field: :suite_name, op: :==, value: "MySuite"} in options.filters

        {[test_case],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      # When
      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases?name=testSpecific&suite_name=MySuite"
        )

      # Then
      response = json_response(conn, :ok)
      assert length(response["test_cases"]) == 1
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      # Given
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      # When
      conn = get(conn, "/api/projects/#{project.account.name}/#{project.name}/tests/test-cases")

      # Then
      assert json_response(conn, :forbidden)
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/tests/test-cases/:test_case_id/events" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "a detached user's event keeps the verified ID without crediting their former account", %{
      conn: conn,
      user: user,
      project: project
    } do
      actor = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, name: "testDetached")
      IngestRepo.insert_all(TestCase, [Map.take(Map.from_struct(test_case), TestCase.__schema__(:fields))])

      RunsFixtures.test_case_event_fixture(
        project_id: project.id,
        test_case_id: test_case.id,
        actor_id: actor.account.id,
        actor_user_id: actor.id
      )

      AccountsFixtures.unlink_user(actor)
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}/events")
      assert [%{"actor" => nil, "actor_user_id" => id}] = json_response(conn, :ok)["events"]
      assert id == actor.id
    end

    test "returns paginated events for a test case", %{conn: conn, user: user, project: project} do
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      stub(Tests, :list_test_case_events, fn _test_case_id, _attrs ->
        {[
           %{
             event_type: "marked_flaky",
             inserted_at: ~N[2024-06-15 10:30:00],
             actor_user_id: 7,
             actor: %{id: 1, name: "alice"}
           },
           %{
             event_type: "first_run",
             inserted_at: ~N[2024-06-01 08:00:00],
             actor_user_id: nil,
             actor: nil
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 2,
           total_pages: 1
         }}
      end)

      conn =
        get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}/events")

      response = json_response(conn, :ok)

      assert length(response["events"]) == 2

      first_event = hd(response["events"])
      assert first_event["event_type"] == "marked_flaky"
      assert is_integer(first_event["inserted_at"])
      assert first_event["actor"]["id"] == 1
      assert first_event["actor"]["name"] == "alice"
      assert first_event["actor_user_id"] == 7

      second_event = Enum.at(response["events"], 1)
      assert second_event["event_type"] == "first_run"
      assert %{"actor" => nil, "actor_user_id" => nil} = second_event

      assert response["pagination_metadata"]["total_count"] == 2
    end

    test "supports pagination parameters", %{conn: conn, user: user, project: project} do
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      expect(Tests, :list_test_case_events, fn _test_case_id, attrs ->
        assert attrs.page == 2
        assert attrs.page_size == 5

        {[],
         %{
           has_next_page?: false,
           has_previous_page?: true,
           current_page: 2,
           page_size: 5,
           total_count: 6,
           total_pages: 2
         }}
      end)

      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}/events?page=2&page_size=5"
        )

      response = json_response(conn, :ok)

      assert response["pagination_metadata"]["current_page"] == 2
      assert response["pagination_metadata"]["page_size"] == 5
      assert response["pagination_metadata"]["has_previous_page"] == true
    end

    test "returns 404 when test case does not exist", %{conn: conn, user: user, project: project} do
      stub(Tests, :get_test_case_by_id, fn _id -> {:error, :not_found} end)

      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}/events"
        )

      assert json_response(conn, :not_found)
    end

    test "returns 404 when test case belongs to a different project", %{conn: conn, user: user, project: project} do
      other_project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: other_project.id,
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      conn =
        get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}/events")

      assert json_response(conn, :not_found)
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      conn =
        get(
          conn,
          "/api/projects/#{project.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}/events"
        )

      assert json_response(conn, :forbidden)
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/tests/test-cases/:test_case_id" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns test case details", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          module_name: "MyTests",
          suite_name: "MySuite",
          is_flaky: true,
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Analytics, :test_case_analytics_by_id, fn _project_id, _id -> %{total_count: 50, failed_count: 2} end)
      stub(Analytics, :test_case_reliability_by_id, fn _project_id, _id, _branch -> 96.0 end)
      stub(Analytics, :get_test_case_flakiness_rate, fn _tc -> 4.0 end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}")

      # Then
      response = json_response(conn, :ok)
      assert response["id"] == test_case.id
      assert response["name"] == "testExample"
      assert response["module"]["name"] == "MyTests"
      assert response["suite"]["name"] == "MySuite"
      assert response["is_flaky"] == true
      assert response["total_runs"] == 50
      assert response["failed_runs"] == 2
      assert response["reliability_rate"] == 96.0
      assert response["flakiness_rate"] == 4.0
      assert response["url"] =~ test_case.id
    end

    test "returns test case with nil suite", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          suite_name: nil,
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Analytics, :test_case_analytics_by_id, fn _project_id, _id -> %{total_count: 10, failed_count: 0} end)
      stub(Analytics, :test_case_reliability_by_id, fn _project_id, _id, _branch -> 100.0 end)
      stub(Analytics, :get_test_case_flakiness_rate, fn _tc -> 0.0 end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}")

      # Then
      response = json_response(conn, :ok)
      assert response["suite"] == nil
    end

    test "returns 404 when test case does not exist", %{conn: conn, user: user, project: project} do
      # Given
      stub(Tests, :get_test_case_by_id, fn _id -> {:error, :not_found} end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}")

      # Then
      assert json_response(conn, :not_found)
    end

    test "returns 404 when test case belongs to a different project", %{conn: conn, user: user, project: project} do
      # Given
      other_project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: other_project.id,
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}")

      # Then
      assert json_response(conn, :not_found)
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      # Given
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      # When
      conn = get(conn, "/api/projects/#{project.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}")

      # Then
      assert json_response(conn, :forbidden)
    end
  end

  describe "PATCH /api/projects/:account_handle/:project_handle/tests/test-cases/:test_case_id" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "updates state from muted to enabled", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          module_name: "MyTests",
          suite_name: "MySuite",
          state: "muted",
          last_ran_at: NaiveDateTime.utc_now()
        )

      updated = %{test_case | state: "enabled"}

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      expect(Tests, :update_test_case, fn id, attrs, opts ->
        assert id == test_case.id
        assert attrs == %{state: "enabled"}
        assert Keyword.fetch!(opts, :actor_id) == user.account.id
        {:ok, updated}
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{state: "enabled"}
        )

      # Then
      response = json_response(conn, :ok)
      assert response["id"] == test_case.id
      assert response["state"] == "enabled"
      assert response["is_quarantined"] == false
      assert response["module"]["name"] == "MyTests"
      assert response["suite"]["name"] == "MySuite"
      assert response["url"] =~ test_case.id
    end

    test "updates state from enabled to muted", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          state: "enabled",
          last_ran_at: NaiveDateTime.utc_now()
        )

      updated = %{test_case | state: "muted"}

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      expect(Tests, :update_test_case, fn _id, attrs, _opts ->
        assert attrs == %{state: "muted"}
        {:ok, updated}
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{state: "muted"}
        )

      # Then
      response = json_response(conn, :ok)
      assert response["state"] == "muted"
      assert response["is_quarantined"] == true
    end

    test "returns 404 when test case does not exist", %{conn: conn, user: user, project: project} do
      # Given
      stub(Tests, :get_test_case_by_id, fn _id -> {:error, :not_found} end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}",
          %{state: "enabled"}
        )

      # Then
      assert json_response(conn, :not_found)
    end

    test "returns 404 when test case is deleted between lookup and update", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          state: "muted",
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Tests, :update_test_case, fn _id, _attrs, _opts -> {:error, :not_found} end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{state: "enabled"}
        )

      # Then
      assert json_response(conn, :not_found)
    end

    test "returns 404 when test case belongs to a different project", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Given
      other_project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: other_project.id,
          last_ran_at: NaiveDateTime.utc_now()
        )

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{state: "enabled"}
        )

      # Then
      assert json_response(conn, :not_found)
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      # Given
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{project.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}",
          %{state: "enabled"}
        )

      # Then
      assert json_response(conn, :forbidden)
    end

    test "returns 400 when state value is invalid", %{conn: conn, user: user, project: project} do
      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}",
          %{state: "not-a-real-state"}
        )

      # Then
      assert response(conn, 400)
    end

    test "returns 400 when body omits both state and is_flaky", %{conn: conn, user: user, project: project} do
      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{UUIDv7.generate()}",
          %{}
        )

      # Then
      assert json_response(conn, :bad_request)["message"] =~ "Provide at least one"
    end

    test "marks a test case as flaky", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          is_flaky: false,
          last_ran_at: NaiveDateTime.utc_now()
        )

      updated = %{test_case | is_flaky: true}

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      expect(Tests, :update_test_case, fn _id, attrs, _opts ->
        assert attrs == %{is_flaky: true}
        {:ok, updated}
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{is_flaky: true}
        )

      # Then
      response = json_response(conn, :ok)
      assert response["is_flaky"] == true
    end

    test "updates state and is_flaky together", %{conn: conn, user: user, project: project} do
      # Given
      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "testExample",
          state: "muted",
          is_flaky: true,
          last_ran_at: NaiveDateTime.utc_now()
        )

      updated = %{test_case | state: "enabled", is_flaky: false}

      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)

      expect(Tests, :update_test_case, fn _id, attrs, _opts ->
        assert attrs == %{state: "enabled", is_flaky: false}
        {:ok, updated}
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(
          "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
          %{state: "enabled", is_flaky: false}
        )

      # Then
      response = json_response(conn, :ok)
      assert response["state"] == "enabled"
      assert response["is_flaky"] == false
    end

    test "names the account token that made the change, and no credential for a user", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Given
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled")
      IngestRepo.insert_all(TestCase, [Map.take(Map.from_struct(test_case), TestCase.__schema__(:fields))])
      path = "/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}"

      {:ok, {%{id: token_id}, token}} =
        Accounts.create_account_token(%{
          account: user.account,
          scopes: ["ci"],
          name: "release-bot",
          all_projects: true
        })

      # When
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> patch(path, %{state: "muted"})
      |> json_response(:ok)

      conn
      |> put_req_header("content-type", "application/json")
      |> patch(path, %{state: "enabled"})
      |> json_response(:ok)

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)

      assert Map.new(events, &{&1.event_type, &1.credential}) == %{
               "muted" => "account token release-bot (#{token_id})",
               "unmuted" => nil
             }
    end

    test "logs which account tokens the quarantine rule would refuse, and lets them through", %{
      user: user,
      project: project
    } do
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "muted", is_flaky: true)
      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Tests, :update_test_case, fn _id, attrs, _opts -> {:ok, Map.merge(test_case, attrs)} end)

      logged? = fn scopes, attrs ->
        {:ok, {_, token}} =
          Accounts.create_account_token(%{
            account: user.account,
            scopes: scopes,
            name: "t#{System.unique_integer([:positive])}",
            all_projects: true
          })

        capture_log(fn ->
          assert build_conn()
                 |> put_req_header("authorization", "Bearer #{token}")
                 |> put_req_header("content-type", "application/json")
                 |> patch("/api/projects/#{user.account.name}/#{project.name}/tests/test-cases/#{test_case.id}", attrs)
                 |> json_response(:ok)
        end) =~
          "test_quarantine would be refused: account_id=#{user.account.id} project_id=#{project.id} job_type=account_token"
      end

      for attrs <- [%{state: "muted"}, %{state: "skipped"}, %{is_flaky: true}, %{state: "enabled", is_flaky: true}] do
        assert {attrs, logged?.(["ci"], attrs)} == {attrs, true}
        assert {attrs, logged?.(["project:tests:write"], attrs)} == {attrs, false}
        assert {attrs, logged?.(["ci", "project:tests:write"], attrs)} == {attrs, false}
      end

      for attrs <- [%{state: "enabled"}, %{is_flaky: false}, %{state: "enabled", is_flaky: false}] do
        assert {attrs, logged?.(["ci"], attrs)} == {attrs, false}
      end
    end
  end
end
