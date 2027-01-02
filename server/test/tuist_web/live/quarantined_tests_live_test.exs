defmodule TuistWeb.QuarantinedTestsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.IngestRepo
  alias Tuist.Tests.TestCase
  alias TuistTestSupport.Fixtures.RunsFixtures

  describe "quarantined tests page" do
    test "renders quarantined tests page with empty state", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests")

      # Then
      assert has_element?(lv, "[data-part='quarantined-tests']")
      assert has_element?(lv, "[data-part='empty-quarantined-tests']")
    end

    test "lists quarantined tests when data exists", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      create_quarantined_test_case(project, "testQuarantinedExample")

      # When
      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests")

      # Then
      assert has_element?(lv, "[data-part='quarantined-tests-table']")
      assert has_element?(lv, "#quarantined-tests-table", "testQuarantinedExample")
    end

    test "filters quarantined tests by search term", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      create_quarantined_test_case(project, "testFirstQuarantined")
      create_quarantined_test_case(project, "testSecondQuarantined")

      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests?search=First")

      # Then
      assert has_element?(lv, "#quarantined-tests-table", "testFirstQuarantined")
      refute has_element?(lv, "#quarantined-tests-table", "testSecondQuarantined")
    end

    test "supports sorting via URL params", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests?sort_by=name&sort_order=asc")

      # Then
      assert has_element?(lv, "[data-part='quarantined-tests']")
    end

    test "handles invalid sort_by parameter gracefully", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests?sort_by=invalid_field")

      # Then
      assert has_element?(lv, "[data-part='quarantined-tests']")
    end

    test "shows quarantined_by column with Tuist label for automatic quarantine", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given: Create a test quarantined by Tuist (no actor)
      tuist_test_case = create_quarantined_test_case(project, "tuistQuarantinedTest")

      RunsFixtures.test_case_event_fixture(
        test_case_id: tuist_test_case.id,
        event_type: "muted",
        actor_id: nil
      )

      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests")

      # Then
      assert has_element?(lv, "#quarantined-tests-table", "tuistQuarantinedTest")
      assert has_element?(lv, "#quarantined-tests-table", "Tuist")
    end

    test "quarantine and history follow the verified actor after detachment", %{
      conn: conn,
      organization: org,
      project: project
    } do
      actor = TuistTestSupport.Fixtures.AccountsFixtures.user_fixture(preload: [:account])
      test_case = create_quarantined_test_case(project, "testCheckout")

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        actor_id: actor.account.id,
        actor_user_id: actor.id
      )

      path = ~p"/#{org.account.name}/#{project.name}/tests/quarantined-tests"
      automatic = create_quarantined_test_case(project, "autoCheck")
      RunsFixtures.test_case_event_fixture(test_case_id: automatic.id, project_id: project.id)

      {:ok, linked, _} = live(conn, path)
      assert has_element?(linked, "#quarantined-tests-table", "@#{actor.account.name}")
      Tuist.Repo.update!(Ecto.Changeset.change(actor.account, user_id: nil, name: "renamed-team"))
      {:ok, detached, _} = live(conn, path)
      assert has_element?(detached, "#quarantined-tests-table", "user:#{actor.id}")
      refute has_element?(detached, "#quarantined-tests-table", "renamed-team")
      assert Tuist.Tests.get_quarantine_actors(project.id) == [%{id: "user:#{actor.id}", name: "user:#{actor.id}"}]

      for op <- ["==", "!="] do
        params = %{filter_quarantined_by_op: op, filter_quarantined_by_val: actor.account.id}
        {:ok, bookmarked, _} = live(conn, path <> "?" <> URI.encode_query(params))
        assert has_element?(bookmarked, "#quarantined-tests-table", "testCheckout") == (op == "==")
        assert has_element?(bookmarked, "#quarantined-tests-table", "autoCheck") == (op == "!=")
      end

      legacy = create_quarantined_test_case(project, "legacyAction")
      RunsFixtures.test_case_event_fixture(test_case_id: legacy.id, project_id: project.id, actor_id: actor.account.id)

      for {value, expected} <- [{"user:#{actor.id}", true}, {actor.account.id, false}], op <- ["==", "!="] do
        params = %{filter_quarantined_by_op: op, filter_quarantined_by_val: value}
        {:ok, filtered, _} = live(conn, path <> "?" <> URI.encode_query(params))
        assert has_element?(filtered, "#quarantined-tests-table", "testCheckout") == (expected == (op == "=="))
        assert has_element?(filtered, "#quarantined-tests-table", "legacyAction") == (expected != (op == "=="))
      end

      {:ok, _, html} = live(conn, ~p"/#{org.account.name}/#{project.name}/tests/test-cases/#{test_case.id}?tab=history")
      assert html =~ "Manually by user:#{actor.id}"
      refute html =~ "@renamed-team"
    end

    test "quarantine filters distinguish a detached user from an account with the same ID", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      id = organization.account.id

      for {name, actor} <- [{"byPerson", [actor_user_id: id]}, {"byAccount", [actor_id: id]}, {"byAutomation", []}] do
        test_case = create_quarantined_test_case(project, name)
        RunsFixtures.test_case_event_fixture([test_case_id: test_case.id, project_id: project.id] ++ actor)
      end

      for op <- ["==", "!="] do
        params = %{filter_quarantined_by_op: op, filter_quarantined_by_val: "user:#{id}"}
        {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests?#{params}")
        assert has_element?(lv, "#filter-quarantined_by-value-dropdown [data-part='items']", "user:#{id}")
        assert has_element?(lv, "#quarantined-tests-table", "byPerson") == (op == "==")
        assert has_element?(lv, "#quarantined-tests-table", "byAccount") == (op == "!=")
        assert has_element?(lv, "#quarantined-tests-table", "byAutomation") == (op == "!=")
      end
    end

    test "renders a Mode badge for muted vs skipped tests", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      create_test_case_with_state(project, "mutedExample", "muted")
      create_test_case_with_state(project, "skippedExample", "skipped")

      {:ok, lv, html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests")

      assert has_element?(lv, "#quarantined-tests-table", "mutedExample")
      assert has_element?(lv, "#quarantined-tests-table", "skippedExample")
      assert html =~ "Muted"
      assert html =~ "Skipped"
    end

    test "filters quarantined tests by Mode", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      create_test_case_with_state(project, "mutedExample", "muted")
      create_test_case_with_state(project, "skippedExample", "skipped")

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/quarantined-tests?filter_state_op===&filter_state_val=skipped"
        )

      assert has_element?(lv, "#quarantined-tests-table", "skippedExample")
      refute has_element?(lv, "#quarantined-tests-table", "mutedExample")
    end
  end

  defp create_quarantined_test_case(project, name) do
    create_test_case_with_state(project, name, "muted")
  end

  defp create_test_case_with_state(project, name, state) do
    test_case = RunsFixtures.test_case_fixture(project_id: project.id, name: name, state: state)

    IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

    test_case
  end
end
