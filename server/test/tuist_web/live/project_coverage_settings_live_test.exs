defmodule TuistWeb.ProjectCoverageSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true

  import ExUnit.CaptureLog
  import Mimic
  import Phoenix.LiveViewTest

  alias Tuist.GitHub.Client
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures

  setup %{conn: conn, organization: organization, project: project} do
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings/coverage")
    render_hook(lv, "toggle_gate", %{"checked" => true})
    %{lv: lv}
  end

  test "adds a rule for the project and one for a module, then edits and removes them", %{lv: lv, project: project} do
    render_hook(lv, "open_rule_modal", %{})

    render_hook(lv, "save_rule", %{
      "total_minimum_fail" => "75,5",
      "total_minimum_warn" => "90%",
      "patch_minimum_lines" => ""
    })

    assert_push_event(lv, "close-modal", %{id: "create-coverage-rule-modal"})

    assert [%{module: "", total_minimum_fail: 75.5, total_minimum_warn: 90.0, total_drop_fail: nil}] =
             Gates.list_rules(project)

    # With the project's taken, the next one starts as a module's.
    render_hook(lv, "open_rule_modal", %{})
    render_hook(lv, "save_rule", %{"module" => " Core ", "total_drop_warn" => "0"})
    assert [_, %{module: "Core", total_drop_warn: +0.0, id: id}] = Gates.list_rules(project)
    assert has_element?(lv, "#coverage-rules-table", "Core")

    render_hook(lv, "open_rule_modal", %{"id" => id})

    render_hook(lv, "save_rule", %{"total_drop_warn" => "", "total_drop_fail" => "2"})

    assert_push_event(lv, "close-modal", %{id: "update-coverage-rule-modal-" <> ^id})
    assert [_, %{id: ^id, module: "Core", total_drop_warn: nil, total_drop_fail: 2.0}] = Gates.list_rules(project)

    render_hook(lv, "delete_rule", %{"id" => id})
    assert [%{module: ""}] = Gates.list_rules(project)
    refute has_element?(lv, "#coverage-rules-table", "Core")
  end

  test "has no tab or page when the build system reports no coverage", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    settings = "/#{organization.account.name}/#{project.name}/settings"
    tab = "a[href='#{settings}/coverage']"
    {:ok, general, _html} = live(conn, settings)
    assert has_element?(general, tab)

    project |> Ecto.Changeset.change(build_system: :bazel) |> Tuist.Repo.update!()
    {:ok, general, _html} = live(conn, settings)
    refute has_element?(general, tab)
    assert_raise TuistWeb.Errors.NotFoundError, fn -> live(conn, settings <> "/coverage") end
  end

  test "asks for the permission GitHub refuses the App, only while the gate is on", %{
    conn: conn,
    organization: organization
  } do
    project =
      ProjectsFixtures.project_fixture(
        account_id: organization.account.id,
        default_branch: "main",
        vcs_connection: [repository_full_handle: "tuist/app"]
      )

    installation_url = "https://github.com/organizations/tuist/settings/installations/1"

    Tuist.Repo.update_all(VCS.GitHubAppInstallation, set: [html_url: installation_url])
    path = ~p"/#{organization.account.name}/#{project.name}/settings/coverage"
    alert = "#github-contents-alert"

    stub(Client, :list_matching_refs, fn %{repository_full_handle: "tuist/app"} -> {:ok, []} end)
    {:ok, lv, _html} = live(conn, path)
    render_hook(lv, "toggle_gate", %{"checked" => true})
    render_async(lv)
    refute has_element?(lv, alert)
    render_hook(lv, "toggle_gate", %{"checked" => false})

    stub(Client, :list_matching_refs, fn _params ->
      {:error, ~s(Unexpected status code: 403. Body: {"message":"Resource not accessible by integration"})}
    end)

    {:ok, lv, _html} = live(conn, path)
    render_async(lv)
    refute has_element?(lv, alert)

    render_hook(lv, "toggle_gate", %{"checked" => true})
    assert has_element?(lv, "#{alert} a[href='#{installation_url}']")
  end

  test "says the check needs GitHub only while the gate is on, without telling an Origin project to connect it", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    path = ~p"/#{organization.account.name}/#{project.name}/settings/coverage"
    {:ok, lv, _html} = live(conn, path)
    assert has_element?(lv, "#github-only-notice a", "Connect GitHub")

    render_hook(lv, "toggle_gate", %{"checked" => false})
    refute has_element?(lv, "#github-only-notice")

    VCSFixtures.origin_connection_fixture(project, "acme/rocket")
    {:ok, lv, _html} = live(conn, path)
    refute has_element?(lv, "#github-only-notice")

    render_hook(lv, "toggle_gate", %{"checked" => true})
    assert has_element?(lv, "#github-only-notice", "acme/rocket")
    refute has_element?(lv, "#github-only-notice a")
  end

  test "turning the gate off keeps the rules and hides them", %{lv: lv, project: project} do
    {:ok, _} = Gates.create_rule(project, %{module: "Core", total_minimum_fail: 75.0})
    assert Gates.enabled?(project)

    render_hook(lv, "toggle_gate", %{"checked" => false})
    refute Gates.enabled?(project)
    refute has_element?(lv, "#coverage-rules-table")

    render_hook(lv, "toggle_gate", %{"checked" => true})
    assert Gates.enabled?(project)
    assert has_element?(lv, "#coverage-rules-table")
  end

  test "logs who changed the gate", %{lv: lv, project: project, user: user} do
    Logger.put_module_level(TuistWeb.ProjectCoverageSettingsLive, :info)
    on_exit(fn -> Logger.delete_module_level(TuistWeb.ProjectCoverageSettingsLive) end)
    stub(VCS, :get_user_by_username, fn _params -> {:ok, %VCS.User{id: "583231", username: "octocat"}} end)

    log =
      capture_log([level: :info], fn ->
        render_hook(lv, "open_rule_modal", %{})
        render_hook(lv, "save_rule", %{"total_minimum_fail" => "75"})
        [%{id: id}] = Gates.list_rules(project)
        render_hook(lv, "open_rule_modal", %{"id" => id})
        render_hook(lv, "save_rule", %{"total_minimum_fail" => "10"})
        render_hook(lv, "delete_rule", %{"id" => id})
        render_hook(lv, "select_approval_policy", %{"policy" => "selected"})
        render_hook(lv, "update_approver_handle", %{"value" => "octocat"})
        render_hook(lv, "add_approver", %{})
        [%{id: approver_id}] = Gates.list_approvers(project)
        render_hook(lv, "delete_approver", %{"id" => approver_id})
        render_hook(lv, "toggle_gate", %{"checked" => false})
      end)

    assert log =~ ~r/rule set to .*total_minimum_fail: 10.0.* \(was .*total_minimum_fail: 75.0/
    assert log =~ ~r/rule .*total_minimum_fail: 10.0.* deleted/
    assert log =~ "approval policy set to selected"
    assert log =~ "approver octocat (GitHub id 583231) added"
    assert log =~ "approver octocat (GitHub id 583231) removed"
    assert log =~ "gate turned off in project #{project.id} by user #{user.id}"
  end

  test "adds an approver, and keeps an unknown username next to its error", %{lv: lv, project: project} do
    stub(VCS, :get_user_by_username, fn
      %{username: "octocat"} -> {:ok, %VCS.User{id: "583231", username: "octocat"}}
      _params -> {:error, :not_found}
    end)

    render_hook(lv, "select_approval_policy", %{"policy" => "selected"})

    render_hook(lv, "update_approver_handle", %{"value" => "nobody"})
    assert render_hook(lv, "add_approver", %{}) =~ "No GitHub user has this username."
    assert Gates.list_approvers(project) == []

    render_hook(lv, "update_approver_handle", %{"value" => "octocat"})
    render_hook(lv, "add_approver", %{})
    assert_push_event(lv, "close-modal", %{id: "add-approver-modal"})
    assert has_element?(lv, "#coverage-approvers-table", "@octocat")
  end

  test "explains a rule it can't save and keeps the dialog open", %{lv: lv, project: project} do
    {:ok, _} = Gates.create_rule(project, %{module: "Core", total_minimum_fail: 75.0})
    render_hook(lv, "open_rule_modal", %{})
    submit = &render_hook(lv, "save_rule", &1)

    assert submit.(%{}) =~ "Set at least one value."

    assert submit.(%{"total_minimum_warn" => "70", "total_minimum_fail" => "80"}) =~
             "Must be at or above the failing value."

    assert submit.(%{"total_minimum_warn" => "abc", "total_minimum_fail" => ""}) =~ "Enter a number from 0 to 100."

    render_hook(lv, "select_rule_target", %{"target" => "module"})
    assert submit.(%{"module" => " ", "total_minimum_warn" => "80"}) =~ "Enter the module&#39;s name."
    assert submit.(%{"module" => "cORE"}) =~ "This module already has a rule."
    refute_push_event(lv, "close-modal", %{id: "create-coverage-rule-modal"})
    assert [%{module: "Core", total_minimum_fail: 75.0}] = Gates.list_rules(project)
  end
end
