defmodule TuistWeb.BuildRunsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  test "lists latest build runs", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # Given
    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "App"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "AppTests"
    )

    # When
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/build-runs")

    # Then
    assert has_element?(lv, "span", "App")
    assert has_element?(lv, "span", "AppTests")
  end

  test "keeps Ran by accounts distinct from the Reported name filter", %{
    conn: conn,
    organization: organization,
    project: project,
    user: user
  } do
    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "ReportedApp",
      claimed_actor_id: "review-laptop",
      submission_auth: "token"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "VerifiedApp",
      actor_account_id: user.account.id,
      submission_auth: "token"
    )

    {:ok, view, _} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_claimed_actor_id_op===&filter_claimed_actor_id_val=review-laptop"
      )

    html = render(view)
    assert html =~ "Ran by"
    assert html =~ "Reported name"
    refute html =~ "Verified user / CI"
    refute html =~ "Reported identifier (unverified)"
    assert has_element?(view, "[data-part=build-runs-table]", "ReportedApp")
    refute has_element?(view, "[data-part=build-runs-table]", "VerifiedApp")
  end

  test "handles cursor mismatch when sort order changes", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    for i <- 1..25 do
      RunsFixtures.build_fixture(
        project_id: project.id,
        scheme: "App-#{i}",
        duration: i * 1000
      )
    end

    # Generate a cursor with inserted_at sorting
    {_builds, %{end_cursor: cursor}} =
      Tuist.Builds.list_build_runs(%{
        filters: [%{field: :project_id, op: :==, value: project.id}],
        order_by: [:inserted_at],
        order_directions: [:desc],
        first: 20
      })

    # Navigate with duration sorting but use the cursor from inserted_at sorting
    # Before the fix, this would raise Flop.InvalidParamsError
    assert {:ok, lv, _html} =
             live(
               conn,
               ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?build-runs-sort-by=duration&build-runs-sort-order=asc&after=#{cursor}"
             )

    assert has_element?(lv, "span", "App-1")
  end

  test "filters build runs by scheme", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "App"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "Framework"
    )

    {:ok, lv, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_scheme_op===&filter_scheme_val=App"
      )

    assert has_element?(lv, "[data-part='build-runs-table'] span", "App")
    refute has_element?(lv, "[data-part='build-runs-table'] span", "Framework")
  end

  test "filters build runs by ran_by user without including continuous integration runs", %{
    conn: conn,
    user: user,
    organization: organization,
    project: project
  } do
    RunsFixtures.build_fixture(
      project_id: project.id,
      user_id: user.account.id,
      scheme: "local-user-build",
      is_ci: false
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      user_id: user.account.id,
      scheme: "ci-user-build",
      is_ci: true
    )

    {:ok, lv, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_ran_by_op===&filter_ran_by_val=#{user.account.id}"
      )

    assert has_element?(lv, "[data-part='build-runs-table'] span", "local-user-build")
    refute has_element?(lv, "[data-part='build-runs-table'] span", "ci-user-build")
  end

  test "a bookmarked account no longer in Ran by options still filters historical builds", %{
    conn: conn,
    organization: organization,
    project: project,
    user: user
  } do
    former_id = user.account.id
    AccountsFixtures.unlink_user(user)

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "Historical",
      actor_account_id: former_id,
      actor_user_id: user.id,
      submission_auth: "token"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "ClaimOnly",
      actor_account_id: 0,
      claimed_actor_id: to_string(former_id),
      submission_auth: "token"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "AfterDetachment",
      actor_account_id: 0,
      actor_user_id: user.id,
      submission_auth: "token"
    )

    {:ok, view, _} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_ran_by_op===&filter_ran_by_val=#{former_id}"
      )

    assert has_element?(view, "[data-part=build-runs-table]", "Historical")
    refute has_element?(view, "[data-part=build-runs-table]", "ClaimOnly")
    refute has_element?(view, "[data-part=build-runs-table]", "AfterDetachment")

    {:ok, current, _} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_ran_by_op===&filter_ran_by_val=#{"user:#{user.id}"}"
      )

    assert has_element?(current, "[data-part=build-runs-table]", "Historical")
    assert has_element?(current, "[data-part=build-runs-table]", "AfterDetachment")
    refute has_element?(current, "[data-part=build-runs-table]", "ClaimOnly")
  end

  test "a verified user bookmark survives the member leaving the organization", %{
    conn: conn,
    organization: org,
    project: project
  } do
    actor = AccountsFixtures.unlink_user(AccountsFixtures.user_fixture())
    :ok = Tuist.Accounts.add_user_to_organization(actor, org, role: :user)

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "Verified",
      actor_user_id: actor.id,
      submission_auth: "token"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "ClaimOnly",
      claimed_actor_id: "user:#{actor.id}",
      submission_auth: "token"
    )

    :ok = Tuist.Accounts.remove_user_from_organization(actor, org, may_change_admins: true)

    for op <- ["==", "!="] do
      params = %{filter_ran_by_op: op, filter_ran_by_val: "user:#{actor.id}"}
      {:ok, view, _} = live(conn, ~p"/#{org.account.name}/#{project.name}/builds/build-runs?#{params}")
      assert has_element?(view, "[data-part=build-runs-table]", "Verified") == (op == "==")
      assert has_element?(view, "[data-part=build-runs-table]", "ClaimOnly") == (op == "!=")
    end
  end

  test "filters build runs whose branch does not contain a substring", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "Queued",
      git_branch: "gh-readonly-queue/main"
    )

    RunsFixtures.build_fixture(
      project_id: project.id,
      scheme: "Regular",
      git_branch: "feature/main"
    )

    query =
      URI.encode_query(%{
        "filter_git_branch_op" => "!=~",
        "filter_git_branch_val" => "gh-readonly-queue"
      })

    {:ok, lv, html} =
      live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs?#{query}")

    assert has_element?(lv, "[data-part='build-runs-table']")
    assert html =~ "does not contain"
    assert has_element?(lv, "[data-part='build-runs-table'] span", "Regular")
    refute has_element?(lv, "[data-part='build-runs-table'] span", "Queued")
  end

  test "filters build runs by tag without turning tags into atoms", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    nightly = "nightly_#{System.unique_integer([:positive])}"
    release = "release_#{System.unique_integer([:positive])}"
    RunsFixtures.build_fixture(project_id: project.id, scheme: "NightlyApp", custom_tags: [nightly])
    RunsFixtures.build_fixture(project_id: project.id, scheme: "ReleaseApp", custom_tags: [release])

    {:ok, lv, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs?filter_custom_tags_op=contains&filter_custom_tags_val=#{nightly}"
      )

    assert has_element?(lv, "span", "NightlyApp")
    refute has_element?(lv, "span", "ReleaseApp")

    for tag <- [nightly, release] do
      assert_raise ArgumentError, fn -> String.to_existing_atom(tag) end
    end
  end
end
