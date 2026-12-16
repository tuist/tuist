defmodule TuistWeb.FlakyTestsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.IngestRepo
  alias Tuist.Tests.TestCase
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  describe "flaky tests page" do
    test "renders flaky tests page with empty state", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests")

      # Then
      assert has_element?(lv, "[data-part='flaky-tests']")
      assert has_element?(lv, "[data-part='empty-flaky-tests']")
    end

    test "Once uses the shared analytics, test links, search, and native filter labels", %{
      conn: conn,
      organization: organization
    } do
      project = ProjectsFixtures.project_fixture(account: organization.account, build_system: :once)
      base = "/#{organization.account.name}/#{project.name}/tests"

      {:ok, empty, _html} = live(conn, base <> "/flaky-tests")

      assert has_element?(
               empty,
               ~s([data-part="empty-flaky-tests"] a[href="https://tuist.dev/en/docs/guides/features/test-insights/flaky-tests/once"]),
               "Get started"
             )

      matching = create_flaky_test_case(project, "reconnects_after_timeout", module_name: "NetworkTests")
      create_flaky_test_case(project, "rejects_invalid_token", module_name: "AuthTests")
      RunsFixtures.optimize_test_case_runs()

      {:ok, lv, _html} = live(conn, base <> "/flaky-tests")
      render_async(lv)

      for id <- ["widget-flaky-test-cases", "widget-flaky-test-case-runs", "widget-flaky-test-runs"] do
        assert has_element?(lv, "##{id}")
      end

      assert has_element?(lv, ~s(a[href$="#{base}/test-cases/#{matching.id}"]), "reconnects_after_timeout")
      assert has_element?(lv, ~s([data-part="last-flaky-run-link"][href^="#{base}/test-runs/"]))

      render_click(lv, "add_filter", %{"value" => "module_name"})
      assert has_element?(lv, "[data-part='active-filters']", "Target")
      render_click(lv, "add_filter", %{"value" => "suite_name"})
      assert has_element?(lv, "[data-part='active-filters']", "Suite")

      render_change(lv, "search-flaky-tests", %{"search" => "NetworkTests"})
      assert has_element?(lv, "#flaky-tests-table", "reconnects_after_timeout")
      refute has_element?(lv, "#flaky-tests-table", "rejects_invalid_token")
    end

    test "lists flaky tests when data exists", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      create_flaky_test_case(project, "testFlakyExample", ran_at: recent)
      RunsFixtures.optimize_test_case_runs()

      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests")

      # Then
      assert has_element?(lv, "[data-part='flaky-tests-table']")
      assert has_element?(lv, "#flaky-tests-table", "testFlakyExample")
    end

    test "links the last flaky run by its UUID", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      # A leading 0x09 byte percent-encodes to `/%09` if the id leaks as raw bytes.
      test_run_id = "09f6b50d-6c85-4541-a214-f06bf12f676c"
      create_flaky_test_case(project, "testFlakyExample", test_run_id: test_run_id)
      RunsFixtures.optimize_test_case_runs()

      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests")

      # Then
      assert has_element?(
               lv,
               ~s([data-part="last-flaky-run-link"][href^="/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run_id}?from="])
             )
    end

    test "filters flaky tests by search term", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      create_flaky_test_case(project, "testFirstFlaky", ran_at: recent)
      create_flaky_test_case(project, "testSecondFlaky", ran_at: recent)
      RunsFixtures.optimize_test_case_runs()

      # When
      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests?search=First"
        )

      # Then
      assert has_element?(lv, "#flaky-tests-table", "testFirstFlaky")
      refute has_element?(lv, "#flaky-tests-table", "testSecondFlaky")
    end

    for field <- [:suite_name, :module_name],
        {operator, value, expected_names} <- [
          {"==", "CoordinatorTests", ["testExact"]},
          {"=~", "coordinator", ["testExact", "testExtended"]},
          {"!=~", "coordinator", ["testOther"]}
        ] do
      @field field
      @operator operator
      @value value
      @expected_names expected_names

      test "filters #{@field} with #{@operator}", %{
        conn: conn,
        organization: organization,
        project: project
      } do
        for {name, value} <- [
              {"testExact", "CoordinatorTests"},
              {"testExtended", "CoordinatorTestsExtended"},
              {"testOther", "OtherTests"}
            ] do
          create_flaky_test_case(project, name, [{@field, value}])
        end

        RunsFixtures.optimize_test_case_runs()

        query =
          URI.encode_query(%{
            "filter_#{@field}_op" => @operator,
            "filter_#{@field}_val" => @value
          })

        {:ok, lv, _html} =
          live(conn, "/#{organization.account.name}/#{project.name}/tests/flaky-tests?#{query}")

        for name <- ["testExact", "testExtended", "testOther"] do
          assert has_element?(lv, "#flaky-tests-table", name) == name in @expected_names
        end
      end
    end

    for field <- [:suite_name, :module_name] do
      @field field

      test "searches by #{@field} through the search box", %{
        conn: conn,
        organization: organization,
        project: project
      } do
        create_flaky_test_case(project, "testMatching", [{@field, "BackendViewsCoordinatorTests"}])
        create_flaky_test_case(project, "testOther", [{@field, "LaunchRedirectCoordinatorTests"}])
        RunsFixtures.optimize_test_case_runs()

        {:ok, lv, _html} =
          live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests")

        render_change(lv, "search-flaky-tests", %{"search" => "backendviewscoordinator"})

        assert has_element?(lv, "#flaky-tests-table", "testMatching")
        refute has_element?(lv, "#flaky-tests-table", "testOther")
      end
    end

    test "supports sorting via URL params", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests?sort_by=name&sort_order=asc"
        )

      # Then
      assert has_element?(lv, "[data-part='flaky-tests']")
    end

    test "handles invalid sort_by parameter gracefully", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # When
      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests?sort_by=invalid_field"
        )

      # Then
      assert has_element?(lv, "[data-part='flaky-tests']")
    end

    test "renders all currently-flagged tests regardless of the environment filter", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # The environment filter scopes the per-row stats (flaky_runs_count,
      # last_flaky_at), not membership — otherwise the list silently drops
      # currently-flagged tests whose flaky runs sit in the other env, and
      # the count diverges from the analytics card.
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      create_flaky_test_case(project, "testCIFlaky", is_ci: true, ran_at: recent)
      create_flaky_test_case(project, "testLocalFlaky", is_ci: false, ran_at: recent)
      RunsFixtures.optimize_test_case_runs()

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests?analytics-environment=ci"
        )

      assert has_element?(lv, "#flaky-tests-table", "testCIFlaky")
      assert has_element?(lv, "#flaky-tests-table", "testLocalFlaky")
    end

    test "renders all currently-flagged tests regardless of the time-range filter", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Same invariant: the date range scopes the stats columns; the list
      # itself shows every currently-flagged test, including ones whose
      # flaky runs predate the window.
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      create_flaky_test_case(project, "testRecentFlaky", ran_at: recent)

      old_datetime = NaiveDateTime.add(NaiveDateTime.utc_now(), -60 * 24 * 60 * 60)
      create_flaky_test_case(project, "testOldFlaky", ran_at: old_datetime)
      RunsFixtures.optimize_test_case_runs()

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests?analytics-date-range=last-30-days"
        )

      assert has_element?(lv, "#flaky-tests-table", "testRecentFlaky")
      assert has_element?(lv, "#flaky-tests-table", "testOldFlaky")
    end

    test "renders flaky test cases, test case runs, and test runs widgets", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # Given
      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      create_flaky_test_case(project, "testFlakyOne", ran_at: recent)
      create_flaky_test_case(project, "testFlakyTwo", ran_at: recent)
      RunsFixtures.optimize_test_case_runs()

      # When
      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/flaky-tests")

      # Then
      render_async(lv, 2000)
      assert has_element?(lv, "#widget-flaky-test-cases")
      assert has_element?(lv, "#widget-flaky-test-case-runs")
      assert has_element?(lv, "#widget-flaky-test-runs")
    end
  end

  defp create_flaky_test_case(project, name, opts) do
    test_case =
      RunsFixtures.test_case_fixture(
        Keyword.merge(
          [project_id: project.id, name: name, is_flaky: true],
          Keyword.take(opts, [:suite_name, :module_name])
        )
      )

    IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

    ran_at = Keyword.get(opts, :ran_at, NaiveDateTime.add(NaiveDateTime.utc_now(), -60))

    RunsFixtures.test_case_event_fixture(
      test_case_id: test_case.id,
      event_type: "marked_flaky",
      inserted_at: ran_at
    )

    RunsFixtures.test_case_run_fixture(
      Keyword.merge(
        [project_id: project.id, test_case_id: test_case.id, is_flaky: true, ran_at: ran_at],
        opts
      )
    )

    test_case
  end
end
