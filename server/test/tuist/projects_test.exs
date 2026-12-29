defmodule Tuist.ProjectsTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use TuistTestSupport.Cases.StubCase, billing: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.ProjectAccount
  alias Tuist.Automations
  alias Tuist.Base64
  alias Tuist.Kura.Workers.SeedProjectCacheDemandWorker
  alias Tuist.Projects
  alias Tuist.Projects.ProjectToken
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  describe "get_projects_count/0" do
    test "returns the right count" do
      # Given
      ProjectsFixtures.project_fixture()

      # When
      got = Projects.get_projects_count()

      # Then
      assert got == 1
    end
  end

  describe "get_project_count_for_account/1" do
    test "returns the right count for a specific account" do
      # Given
      user_one = AccountsFixtures.user_fixture()
      user_two = AccountsFixtures.user_fixture()
      account_one = Accounts.get_account_from_user(user_one)
      account_two = Accounts.get_account_from_user(user_two)

      ProjectsFixtures.project_fixture(account_id: account_one.id)
      ProjectsFixtures.project_fixture(account_id: account_one.id)
      ProjectsFixtures.project_fixture(account_id: account_two.id)

      # When
      got = Projects.get_project_count_for_account(account_one)

      # Then
      assert got == 2
    end

    test "counts only public projects when filtered by visibility" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)

      # When
      got = Projects.get_project_count_for_account(account, visibility: :public)

      # Then
      assert got == 1
    end

    test "returns 0 when account has no projects" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      got = Projects.get_project_count_for_account(account)

      # Then
      assert got == 0
    end
  end

  test "returns command average duration" do
    # Given
    organization = AccountsFixtures.organization_fixture(name: "tuist")
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(name: "tuist-project", account_id: account.id)

    # When
    {:ok, got} = Projects.get_project_by_slug("tuist/tuist-project")

    # Then
    assert got == project
  end

  test "returns all projects associated with a user" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)
    organization_two = AccountsFixtures.organization_fixture()
    account_two = Accounts.get_account_from_organization(organization_two)
    ProjectsFixtures.project_fixture(account_id: account_two.id)

    # When
    got = Projects.get_all_project_accounts(user)

    # Then
    assert [
             %ProjectAccount{
               handle: "#{account.name}/#{project.name}",
               account: account,
               project: project
             }
           ] == got
  end

  test "returns all projects associated with a user's based on a google hosted domain" do
    # Given
    domain = "tuist-#{TuistTestSupport.Utilities.unique_integer(6)}.io"

    organization =
      AccountsFixtures.organization_fixture(
        sso_provider: :google,
        sso_organization_id: domain,
        sso_automatic_enrollment: true
      )

    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    user =
      Accounts.find_or_create_user_from_oauth2(%{
        provider: :google,
        uid: System.unique_integer([:positive]),
        info: %{
          email: "tuist-#{TuistTestSupport.Utilities.unique_integer(6)}@#{domain}"
        },
        extra: %{
          raw_info: %{
            user: %{
              "hd" => domain
            }
          }
        }
      })

    # When
    got = Projects.get_all_project_accounts(user)

    # Then
    assert [
             "#{account.name}/#{project.name}"
           ] == Enum.map(got, & &1.handle)
  end

  test "returns missing handle or project name" do
    assert {:error, :invalid} == Projects.get_project_by_slug("tuist")
  end

  describe "get_project_account_by_project_id/1" do
    test "returns nil if a project does not exist" do
      assert nil == Projects.get_project_account_by_project_id(1)
    end

    test "returns project account" do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist")
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      got = Projects.get_project_account_by_project_id(project.id)

      # Then
      assert got == %ProjectAccount{account: account, project: project, handle: "#{account.name}/#{project.name}"}
    end
  end

  describe "get_project_and_account_handles_from_full_handle/1" do
    test "returns :invalid_full_handle error if full handle contains only one handle" do
      assert {:error, :invalid_full_handle} ==
               Projects.get_project_and_account_handles_from_full_handle("tuist")
    end

    test "returns :invalid_full_handle error if full handle contains only more than two handles" do
      assert {:error, :invalid_full_handle} ==
               Projects.get_project_and_account_handles_from_full_handle("tuist-org/tuist/tuist")
    end

    test "returns project and account handles" do
      assert {:ok, %{account_handle: "tuist-org", project_handle: "tuist"}} ==
               Projects.get_project_and_account_handles_from_full_handle("tuist-org/tuist")
    end
  end

  describe "create_project/2" do
    test "flags projects named in the ARTEX intent-id style" do
      account = Accounts.get_account_from_organization(AccountsFixtures.organization_fixture())

      log =
        capture_log([level: :warning], fn ->
          {:ok, project} = Projects.create_project(%{name: "i871-probe", account: %{id: account.id}})
          send(self(), {:project_id, project.id})
        end)

      assert_received {:project_id, project_id}
      assert log =~ "threat_indicator=name:intent_id"
      assert log =~ "threat_subject=project:#{project_id}"

      refute capture_log([level: :warning], fn ->
               Projects.create_project(%{name: "ios-app", account: %{id: account.id}})
             end) =~ "threat indicator observed"
    end

    test "seeds a default 'Flaky test detection' alert" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      {:ok, project} =
        Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}})

      # Then
      alerts = Automations.list_alerts(project.id)
      assert [alert] = alerts
      assert alert.name == "Flaky test detection"
      assert alert.enabled == true
      assert alert.monitor_type == "flaky_run_count"
      assert alert.trigger_actions == [%{"type" => "add_label", "label" => "flaky"}]
      assert alert.recovery_enabled == true
      assert alert.recovery_actions == [%{"type" => "remove_label", "label" => "flaky"}]

      assert [%{event: "created", source: "system", changes: %{}}] =
               Automations.list_alert_revisions(alert.id)
    end

    test "rolls back the project insert if alert seeding fails" do
      # Given: simulate a seeding failure by stubbing default_alert_attrs
      # with an invalid monitor type so the changeset is rejected. The whole
      # transaction must roll back — we don't want a project created without
      # its alert.
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      count_before = Projects.get_projects_count()

      Mimic.stub(Automations, :default_alert_attrs, fn project_id ->
        %{project_id: project_id, name: "Bad", monitor_type: "nope", trigger_actions: []}
      end)

      # When
      assert {:error, _changeset} =
               Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}})

      # Then: no new project was persisted
      assert Projects.get_projects_count() == count_before
    end

    test "enqueues a Kura cache-demand seed for the account" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      {:ok, _project} = Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}})

      # Then
      assert_enqueued(worker: SeedProjectCacheDemandWorker, args: %{"account_id" => account.id})
    end

    test "passes where the project was created from to the cache-demand seed" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      {:ok, _project} =
        Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}}, origin: "FR")

      # Then
      assert_enqueued(
        worker: SeedProjectCacheDemandWorker,
        args: %{"account_id" => account.id, "origin" => "FR"}
      )
    end

    test "does not enqueue a cache-demand seed when the project is not created" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      Mimic.stub(Automations, :default_alert_attrs, fn project_id ->
        %{project_id: project_id, name: "Bad", monitor_type: "nope", trigger_actions: []}
      end)

      # When
      assert {:error, _changeset} =
               Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}})

      # Then
      refute_enqueued(worker: SeedProjectCacheDemandWorker)
    end

    test "creates the project and logs when the cache-demand seed is rejected" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      Mimic.stub(Oban, :insert, fn _changeset -> {:error, :queue_not_running} end)

      # When
      log =
        capture_log(fn ->
          assert {:ok, %{name: "flaky-demo"}} =
                   Projects.create_project(%{name: "flaky-demo", account: %{id: account.id}})
        end)

      # Then
      assert log =~ "could not seed Kura cache demand for account #{account.id}"
      assert log =~ "queue_not_running"
    end
  end

  describe "create_project!/2" do
    test "seeds a default 'Flaky test detection' alert" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      project =
        Projects.create_project!(%{name: "flaky-demo", account: %{id: account.id}})

      # Then
      assert [_alert] = Automations.list_alerts(project.id)
    end
  end

  describe "delete_project/1" do
    test "deletes a project" do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist")
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      CommandEventsFixtures.command_event_fixture(
        name: "generate",
        project_id: project.id
      )

      # When
      Projects.delete_project(project)

      # Then
      assert nil == Projects.get_project_by_id(project.id)
      assert_enqueued(worker: Tuist.OnceEvents.Workers.DeleteDetailsWorker, args: %{project_ids: [project.id]})
    end
  end

  describe "get_all_project_accounts/1" do
    test "get all project accounts for an account" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])

      # When
      got = Projects.get_all_project_accounts(account)

      # Then
      assert [
               %ProjectAccount{
                 handle: "#{account.name}/#{project.name}",
                 account: account,
                 project: project
               }
             ] == got
    end

    test "get all project accounts for an authenticated account subject" do
      account = AccountsFixtures.account_fixture()
      project_one = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])
      project_two = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])

      got =
        Projects.get_all_project_accounts(%AuthenticatedAccount{
          account: account,
          scopes: [],
          all_projects: true
        })

      assert Enum.sort_by(got, & &1.handle) ==
               Enum.sort_by(
                 [
                   %ProjectAccount{
                     handle: "#{account.name}/#{project_one.name}",
                     account: account,
                     project: project_one
                   },
                   %ProjectAccount{
                     handle: "#{account.name}/#{project_two.name}",
                     account: account,
                     project: project_two
                   }
                 ],
                 & &1.handle
               )
    end

    test "get all project accounts for an authenticated account with all_projects only includes projects under the token account" do
      user = AccountsFixtures.user_fixture()
      user_account = Accounts.get_account_from_user(user)

      organization = AccountsFixtures.organization_fixture()
      org_account = Accounts.get_account_from_organization(organization)
      Accounts.add_user_to_organization(user, organization, role: :user)

      personal_project =
        ProjectsFixtures.project_fixture(account_id: user_account.id, preload: [:account])

      org_project =
        ProjectsFixtures.project_fixture(account_id: org_account.id, preload: [:account])

      got =
        Projects.get_all_project_accounts(%AuthenticatedAccount{
          account: user_account,
          scopes: [],
          all_projects: true
        })

      got_handles = got |> Enum.map(& &1.handle) |> Enum.sort()

      assert got_handles == ["#{user_account.name}/#{personal_project.name}"]
      refute "#{org_account.name}/#{org_project.name}" in got_handles
    end

    test "get all project accounts for an authenticated account with project_ids only includes the permitted projects" do
      account = AccountsFixtures.account_fixture()
      allowed_project = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])
      ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])

      got =
        Projects.get_all_project_accounts(%AuthenticatedAccount{
          account: account,
          scopes: [],
          all_projects: false,
          project_ids: [allowed_project.id]
        })

      assert got == [
               %ProjectAccount{
                 handle: "#{account.name}/#{allowed_project.name}",
                 account: account,
                 project: allowed_project
               }
             ]
    end

    test "get all project accounts for a project subject" do
      project = ProjectsFixtures.project_fixture()

      got = Projects.get_all_project_accounts(project)

      expected_handle = "#{project.account.name}/#{project.name}"
      assert [%ProjectAccount{handle: ^expected_handle}] = got
    end

    test "returns empty list for unsupported subjects" do
      assert [] == Projects.get_all_project_accounts(%{unexpected: :subject})
      assert [] == Projects.get_all_project_accounts(nil)
    end

    test "get all project accounts for a user" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project_one = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])
      user = AccountsFixtures.user_fixture()
      user_account = Accounts.get_account_from_user(user)
      Accounts.add_user_to_organization(user, organization, role: :user)

      project_two =
        ProjectsFixtures.project_fixture(account_id: user_account.id, preload: [:account])

      # When
      got = Projects.get_all_project_accounts(user)

      # Then
      assert Enum.sort_by(
               [
                 %ProjectAccount{
                   handle: "#{account.name}/#{project_one.name}",
                   account: account,
                   project: project_one
                 },
                 %ProjectAccount{
                   handle: "#{user_account.name}/#{project_two.name}",
                   account: user_account,
                   project: project_two
                 }
               ],
               & &1.handle
             ) == Enum.sort_by(got, & &1.handle)
    end

    test "filters to most recent projects when recent option is provided" do
      user = AccountsFixtures.user_fixture()
      user_account = Accounts.get_account_from_user(user)

      projects =
        for i <- 1..7 do
          ProjectsFixtures.project_fixture(account_id: user_account.id, name: "project-#{i}")
        end

      [p1, p2, p3, p4, p5, p6, p7] = projects

      now = DateTime.utc_now()
      CommandEventsFixtures.command_event_fixture(project_id: p1.id, created_at: DateTime.add(now, -6, :day))
      CommandEventsFixtures.command_event_fixture(project_id: p2.id, created_at: DateTime.add(now, -5, :day))
      CommandEventsFixtures.command_event_fixture(project_id: p3.id, created_at: DateTime.add(now, -4, :day))
      CommandEventsFixtures.command_event_fixture(project_id: p4.id, created_at: DateTime.add(now, -3, :day))
      CommandEventsFixtures.command_event_fixture(project_id: p5.id, created_at: DateTime.add(now, -2, :day))
      CommandEventsFixtures.command_event_fixture(project_id: p6.id, created_at: DateTime.add(now, -1, :hour))
      CommandEventsFixtures.command_event_fixture(project_id: p7.id, created_at: now)

      got = Projects.get_all_project_accounts(user, recent: 5)

      assert length(got) == 5
      handles = Enum.map(got, & &1.handle)

      assert "#{user_account.name}/#{p7.name}" in handles
      assert "#{user_account.name}/#{p6.name}" in handles
      assert "#{user_account.name}/#{p5.name}" in handles
      assert "#{user_account.name}/#{p4.name}" in handles
      assert "#{user_account.name}/#{p3.name}" in handles

      refute "#{user_account.name}/#{p2.name}" in handles
      refute "#{user_account.name}/#{p1.name}" in handles

      assert Enum.at(got, 0).handle == "#{user_account.name}/#{p7.name}"
    end
  end

  describe "get_project_by_account_and_project_handles/2" do
    test "returns the project if it exists doing a case-insensitive search" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      got =
        Projects.get_project_by_account_and_project_handles(
          String.upcase(account.name),
          String.upcase(project.name)
        )

      # Then
      assert got == project
      assert Ecto.assoc_loaded?(got.account)
      assert got.account.id == account.id
    end

    test "preloads extra associations" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      ProjectsFixtures.project_fixture(
        account_id: account.id,
        name: "tuist",
        vcs_connection: [
          provider: :github,
          repository_full_handle: "tuist/tuist"
        ]
      )

      # When
      got =
        Projects.get_project_by_account_and_project_handles(
          account.name,
          "tuist",
          preload: [:account, :vcs_connection]
        )

      # Then
      assert Ecto.assoc_loaded?(got.account)
      assert Ecto.assoc_loaded?(got.vcs_connection)
      assert got.account.id == account.id
      assert got.vcs_connection.repository_full_handle == "tuist/tuist"
    end
  end

  describe "get_projects_by_handles_for_account/2" do
    test "returns projects when all handles are found" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project1 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-one")
      project2 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-two")

      # When
      {:ok, projects} =
        Projects.get_projects_by_handles_for_account(account, ["project-one", "project-two"])

      # Then
      project_ids = projects |> Enum.map(& &1.id) |> Enum.sort()
      assert project_ids == Enum.sort([project1.id, project2.id])
    end

    test "returns error when a handle is not found" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      ProjectsFixtures.project_fixture(account_id: account.id, name: "existing-project")

      # When
      result =
        Projects.get_projects_by_handles_for_account(account, ["existing-project", "missing-project"])

      # Then
      assert {:error, :not_found, "missing-project"} = result
    end

    test "returns ok with empty list when no handles provided" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      {:ok, projects} = Projects.get_projects_by_handles_for_account(account, [])

      # Then
      assert projects == []
    end

    test "does not return projects from other accounts" do
      # Given
      organization1 = AccountsFixtures.organization_fixture()
      organization2 = AccountsFixtures.organization_fixture()
      account1 = Accounts.get_account_from_organization(organization1)
      account2 = Accounts.get_account_from_organization(organization2)
      ProjectsFixtures.project_fixture(account_id: account1.id, name: "shared-name")
      ProjectsFixtures.project_fixture(account_id: account2.id, name: "shared-name")

      # When
      result =
        Projects.get_projects_by_handles_for_account(account1, ["shared-name", "other-project"])

      # Then
      assert {:error, :not_found, "other-project"} = result
    end
  end

  describe "projects_by_full_handles/1" do
    test "returns a map of full_handle to project for multiple projects" do
      # Given
      organization1 = AccountsFixtures.organization_fixture()
      organization2 = AccountsFixtures.organization_fixture()
      account1 = Accounts.get_account_from_organization(organization1)
      account2 = Accounts.get_account_from_organization(organization2)

      project1 = ProjectsFixtures.project_fixture(account_id: account1.id, name: "project1")
      project2 = ProjectsFixtures.project_fixture(account_id: account1.id, name: "project2")
      project3 = ProjectsFixtures.project_fixture(account_id: account2.id, name: "project3")

      full_handles = [
        "#{account1.name}/project1",
        "#{account1.name}/project2",
        "#{account2.name}/project3"
      ]

      # When
      got = Projects.projects_by_full_handles(full_handles)

      # Then
      assert map_size(got) == 3
      assert got["#{account1.name}/project1"].id == project1.id
      assert got["#{account1.name}/project2"].id == project2.id
      assert got["#{account2.name}/project3"].id == project3.id
    end

    test "resolves retained account handles to their owner's projects after repeated renames" do
      account = AccountsFixtures.organization_fixture(name: "original-#{System.unique_integer([:positive])}").account
      project = ProjectsFixtures.project_fixture(account_id: account.id, name: "shared-name")
      other = ProjectsFixtures.project_fixture(name: project.name)
      {:ok, middle} = Accounts.update_account(account, %{name: "middle-#{account.id}"})
      {:ok, renamed} = Accounts.update_account(middle, %{name: "renamed-#{account.id}"})
      aliases = [account.name, middle.name, renamed.name, String.upcase(account.name)]
      full_handles = Enum.map(aliases, &"#{&1}/#{project.name}")
      other_handle = "#{other.account.name}/#{other.name}"
      missing_handle = "missing-account/#{project.name}"
      result = Projects.projects_by_full_handles(full_handles ++ [other_handle, missing_handle])
      for handle <- full_handles, do: assert(result[handle].id == project.id)
      assert result[other_handle].id == other.id
      refute Map.has_key?(result, missing_handle)
    end

    test "returns empty map when no full handles provided" do
      # When
      got = Projects.projects_by_full_handles([])

      # Then
      assert got == %{}
    end

    test "excludes non-existent projects from result" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id, name: "existing-project")

      full_handles = [
        "#{account.name}/existing-project",
        "#{account.name}/non-existent-project",
        "non-existent-account/some-project"
      ]

      # When
      got = Projects.projects_by_full_handles(full_handles)

      # Then
      assert map_size(got) == 1
      assert got["#{account.name}/existing-project"].id == project.id
      refute Map.has_key?(got, "#{account.name}/non-existent-project")
      refute Map.has_key?(got, "non-existent-account/some-project")
    end

    test "handles duplicate full handles in input" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      full_handles = [
        "#{account.name}/#{project.name}",
        "#{account.name}/#{project.name}",
        "#{account.name}/#{project.name}"
      ]

      # When
      got = Projects.projects_by_full_handles(full_handles)

      # Then
      assert map_size(got) == 1
      assert got["#{account.name}/#{project.name}"].id == project.id
    end

    test "handles malformed full handles gracefully" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      full_handles = [
        "#{account.name}/#{project.name}",
        "invalid-handle",
        "too/many/parts",
        ""
      ]

      # When
      got = Projects.projects_by_full_handles(full_handles)

      # Then
      assert map_size(got) == 1
      assert got["#{account.name}/#{project.name}"].id == project.id
    end
  end

  describe "get_project_tokens/1" do
    test "returns project's tokens" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, token_one} =
        project
        |> Projects.create_project_token()
        |> Projects.get_project_token()

      {:ok, token_two} =
        project
        |> Projects.create_project_token()
        |> Projects.get_project_token()

      _token_three = Projects.create_project_token(ProjectsFixtures.project_fixture())

      # When
      got = Projects.get_project_tokens(project)

      # Then
      assert Enum.sort_by(got, & &1.id) == Enum.sort_by([token_one, token_two], & &1.id)
    end

    test "returns empty array if there are no project's tokens" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      got = Projects.get_project_tokens(project)

      # Then
      assert [] == got
    end
  end

  describe "get_project_token/1" do
    test "returns project token" do
      # Given
      project = ProjectsFixtures.project_fixture()

      token = Projects.create_project_token(project)

      # When
      {:ok, got} = Projects.get_project_token(token)

      # Then
      [_audience, token_id, _token_hash] = String.split(token, "_")
      assert got.id == token_id
    end

    test "returns invalid if the token is invalid" do
      # When
      got = Projects.get_project_token("invalid-token")

      # Then
      assert {:error, :invalid_token} == got
    end

    test "returns not found if the token does not exist" do
      # When
      got = Projects.get_project_token("tuist_0fcc7a05-4f0d-490d-8545-1fe3171a2880_some-hash")

      # Then
      assert {:error, :not_found} == got
    end
  end

  describe "get_project_by_full_token/1" do
    test "returns project with a token" do
      # Given
      project = ProjectsFixtures.project_fixture()
      token = Projects.create_project_token(project)

      # When
      got = Projects.get_project_by_full_token(token)

      # Then
      assert got == project
    end

    test "returns nil when the token does not exist" do
      # When
      got = Projects.get_project_by_full_token("some-non-existing-token")

      # Then
      assert got == nil
    end
  end

  describe "get_project_token_by_id/2" do
    test "returns project token" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, token} =
        project
        |> Projects.create_project_token()
        |> Projects.get_project_token()

      # When
      got = Projects.get_project_token_by_id(project, token.id)

      # Then
      assert got == token
    end

    test "returns nil if the token does not exist" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      got = Projects.get_project_token_by_id(project, "01909854-f9d1-7f9d-8956-b59155b0d8cc")

      # Then
      assert got == nil
    end
  end

  describe "create_project_token/1" do
    test "creates project token" do
      # Given
      project = ProjectsFixtures.project_fixture()

      expect(Base64, :encode, fn _ -> "generated-hash" end)

      # When
      got = Projects.create_project_token(project)

      # Then
      %{id: token_id} = Repo.one(ProjectToken)
      assert "tuist_#{token_id}_generated-hash" == got
    end
  end

  describe "revoke_project_token/1" do
    test "revokes project token" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, token} =
        project
        |> Projects.create_project_token()
        |> Projects.get_project_token()

      # When
      assert {:ok, _} = Projects.revoke_project_token(token)
      assert {:ok, _} = Projects.revoke_project_token(token)

      # Then
      assert [] == Projects.get_project_tokens(project)
    end
  end

  describe "get_repository_url/1" do
    test "returns the repository URL" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            provider: :github,
            repository_full_handle: "tuist/tuist"
          ]
        )

      # When
      got = Projects.get_repository_url(project)

      # Then
      assert got == "https://github.com/tuist/tuist"
    end

    test "returns nil if the project does not have a vcs" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      got = Projects.get_repository_url(project)

      # Then
      assert got == nil
    end
  end

  describe "platforms/1" do
    test "returns the platforms for a project" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App",
        supported_platforms: [:ios]
      )

      # Then
      assert Projects.platforms(project) == [:ios]
    end
  end

  describe "platforms/2" do
    test "returns all platforms when device_platforms_only? is false (default)" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App",
        supported_platforms: [:ios, :ios_simulator, :tvos, :tvos_simulator]
      )

      # When
      platforms_with_simulators = Projects.platforms(project, device_platforms_only?: false)
      platforms_default = Projects.platforms(project)

      # Then
      assert Enum.sort(platforms_with_simulators) == [:ios, :ios_simulator, :tvos, :tvos_simulator]
      assert Enum.sort(platforms_default) == [:ios, :ios_simulator, :tvos, :tvos_simulator]
    end

    test "maps simulators to devices when device_platforms_only? is true" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App",
        supported_platforms: [
          :ios,
          :ios_simulator,
          :tvos,
          :tvos_simulator,
          :watchos,
          :watchos_simulator,
          :visionos,
          :visionos_simulator,
          :macos
        ]
      )

      # When
      platforms_device_only = Projects.platforms(project, device_platforms_only?: true)

      # Then
      assert Enum.sort(platforms_device_only) == [:ios, :macos, :tvos, :visionos, :watchos]
    end

    test "returns empty list when project has no platforms" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      platforms_with_simulators = Projects.platforms(project, device_platforms_only?: false)
      platforms_device_only = Projects.platforms(project, device_platforms_only?: true)

      # Then
      assert platforms_with_simulators == []
      assert platforms_device_only == []
    end

    test "maps simulator platforms to device platforms when project has only simulators" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App",
        supported_platforms: [:ios_simulator, :tvos_simulator, :watchos_simulator, :visionos_simulator]
      )

      # When
      platforms_with_simulators = Projects.platforms(project, device_platforms_only?: false)
      platforms_device_only = Projects.platforms(project, device_platforms_only?: true)

      # Then
      assert Enum.sort(platforms_with_simulators) == [
               :ios_simulator,
               :tvos_simulator,
               :visionos_simulator,
               :watchos_simulator
             ]

      assert Enum.sort(platforms_device_only) == [:ios, :tvos, :visionos, :watchos]
    end

    test "returns device platforms unchanged when project has only device platforms" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App",
        supported_platforms: [:ios, :tvos, :watchos, :visionos, :macos]
      )

      # When
      platforms_with_simulators = Projects.platforms(project, device_platforms_only?: false)
      platforms_device_only = Projects.platforms(project, device_platforms_only?: true)

      # Then
      assert Enum.sort(platforms_with_simulators) == [:ios, :macos, :tvos, :visionos, :watchos]
      assert Enum.sort(platforms_device_only) == [:ios, :macos, :tvos, :visionos, :watchos]
    end

    test "handles multiple previews with different platforms" do
      # Given
      project = ProjectsFixtures.project_fixture()

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App iOS",
        supported_platforms: [:ios, :ios_simulator]
      )

      AppBuildsFixtures.preview_fixture(
        project: project,
        display_name: "App tvOS",
        supported_platforms: [:tvos, :tvos_simulator]
      )

      # When
      platforms_with_simulators = Projects.platforms(project, device_platforms_only?: false)
      platforms_device_only = Projects.platforms(project, device_platforms_only?: true)

      # Then
      assert Enum.sort(platforms_with_simulators) == [:ios, :ios_simulator, :tvos, :tvos_simulator]
      assert Enum.sort(platforms_device_only) == [:ios, :tvos]
    end
  end

  describe "list_sorted_with_interaction_data/1" do
    test "sorts projects with interactions first, by most recent interaction" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # Create projects
      project_a = ProjectsFixtures.project_fixture(name: "project-a", account_id: account.id)
      project_b = ProjectsFixtures.project_fixture(name: "project-b", account_id: account.id)
      project_c = ProjectsFixtures.project_fixture(name: "project-c", account_id: account.id)

      # Add interactions with different ran_at times
      CommandEventsFixtures.command_event_fixture(
        project_id: project_a.id,
        # oldest interaction
        ran_at: ~N[2025-06-05 10:00:00]
      )

      CommandEventsFixtures.command_event_fixture(
        project_id: project_b.id,
        # newest interaction
        ran_at: ~N[2025-06-05 15:00:00]
      )

      CommandEventsFixtures.command_event_fixture(
        project_id: project_c.id,
        # middle interaction
        ran_at: ~N[2025-06-05 12:00:00]
      )

      projects = [project_a, project_b, project_c]
      sorted_projects = Projects.list_sorted_with_interaction_data(projects)
      project_names = Enum.map(sorted_projects, & &1.name)

      # Should be sorted by most recent interaction first: B (15:00), C (12:00), A (10:00)
      assert project_names == ["project-b", "project-c", "project-a"]
    end

    test "sorts projects without interactions by creation date (newest first)" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # Create projects at different times (no interactions)
      old_project =
        ProjectsFixtures.project_fixture(
          name: "old-project",
          account_id: account.id,
          created_at: ~N[2025-01-01 10:00:00]
        )

      recent_project =
        ProjectsFixtures.project_fixture(
          name: "recent-project",
          account_id: account.id,
          created_at: ~N[2025-06-01 10:00:00]
        )

      projects = [old_project, recent_project]
      sorted_projects = Projects.list_sorted_with_interaction_data(projects)
      project_names = Enum.map(sorted_projects, & &1.name)

      # Should be sorted by creation date (newest first)
      assert project_names == ["recent-project", "old-project"]
    end

    test "places projects with interactions before projects without interactions" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # Create a recently created project (no interactions)
      recent_no_interaction =
        ProjectsFixtures.project_fixture(
          name: "recent-no-interaction",
          account_id: account.id,
          created_at: ~N[2025-06-05 10:00:00]
        )

      # Create an old project with an old interaction
      old_with_interaction =
        ProjectsFixtures.project_fixture(
          name: "old-with-interaction",
          account_id: account.id,
          created_at: ~N[2025-01-01 10:00:00]
        )

      # Add an old interaction to the old project
      CommandEventsFixtures.command_event_fixture(
        project_id: old_with_interaction.id,
        # very old interaction
        ran_at: ~N[2025-01-02 10:00:00]
      )

      projects = [recent_no_interaction, old_with_interaction]
      sorted_projects = Projects.list_sorted_with_interaction_data(projects)
      project_names = Enum.map(sorted_projects, & &1.name)

      # Project with interaction (even old) should appear before project without interaction (even recent)
      assert project_names == ["old-with-interaction", "recent-no-interaction"]
    end

    test "handles empty project list" do
      assert Projects.list_sorted_with_interaction_data([]) == []
    end

    test "uses most recent interaction for projects with multiple command events" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      project_a = ProjectsFixtures.project_fixture(name: "project-a", account_id: account.id)
      project_b = ProjectsFixtures.project_fixture(name: "project-b", account_id: account.id)

      # Project A: old and recent interactions - most recent should be used for sorting
      CommandEventsFixtures.command_event_fixture(
        project_id: project_a.id,
        # old interaction
        ran_at: ~N[2025-06-01 10:00:00]
      )

      CommandEventsFixtures.command_event_fixture(
        project_id: project_a.id,
        # most recent interaction
        ran_at: ~N[2025-06-05 15:00:00]
      )

      # Project B: single interaction in between
      CommandEventsFixtures.command_event_fixture(
        project_id: project_b.id,
        ran_at: ~N[2025-06-05 12:00:00]
      )

      projects = [project_a, project_b]
      sorted_projects = Projects.list_sorted_with_interaction_data(projects)
      project_names = Enum.map(sorted_projects, & &1.name)

      # Project A should come first (most recent interaction at 15:00)
      # Project B should come second (interaction at 12:00)
      assert project_names == ["project-a", "project-b"]
    end
  end

  describe "list_accessible_projects/2 visibility filtering" do
    test "project credentials follow visibility changes without widening their scope" do
      account = AccountsFixtures.account_fixture()
      project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)
      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
      token = %AuthenticatedAccount{account: account, scopes: [], all_projects: false, project_ids: [project.id]}

      Enum.reduce([:private, :public, :private], project, fn visibility, previous ->
        {:ok, current} = Projects.update_project(previous, %{visibility: visibility})

        for subject <- [token, project], filter <- [:private, :public] do
          projects = Projects.list_accessible_projects(subject, visibility: filter)
          assert Enum.map(projects, & &1.id) == if(filter == visibility, do: [project.id], else: [])
        end

        current
      end)

      other = AccountsFixtures.account_fixture()
      Repo.update!(Ecto.Changeset.change(project, account_id: other.id))
      assert Projects.list_accessible_projects(token) == []
      assert Projects.list_accessible_projects(project) == []
    end

    test "returns only public projects when filtered" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      public_project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)

      # When
      got = Projects.list_accessible_projects(account, visibility: :public)

      # Then
      assert Enum.map(got, & &1.id) == [public_project.id]
    end

    test "returns every project when unfiltered" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
      ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)

      # When
      got = Projects.list_accessible_projects(account)

      # Then
      assert length(got) == 2
    end
  end

  describe "get_recent_projects_for_account/2" do
    test "returns the most recently interacted projects for an account" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # Create projects
      project1 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-1")
      project2 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-2")
      project3 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-3")
      _project4 = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-4")

      # Add interactions with different timestamps
      CommandEventsFixtures.command_event_fixture(
        project_id: project1.id,
        ran_at: ~N[2025-06-05 10:00:00]
      )

      CommandEventsFixtures.command_event_fixture(
        project_id: project2.id,
        ran_at: ~N[2025-06-05 14:00:00]
      )

      CommandEventsFixtures.command_event_fixture(
        project_id: project3.id,
        ran_at: ~N[2025-06-05 12:00:00]
      )

      # project4 has no interactions

      # When
      recent_projects = Projects.get_recent_projects_for_account(account, 3)

      # Then
      assert length(recent_projects) == 3
      project_names = Enum.map(recent_projects, & &1.name)
      # Should be ordered by most recent interaction
      assert project_names == ["project-2", "project-3", "project-1"]
    end

    test "respects the limit parameter" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # Create 5 projects with interactions
      for i <- 1..5 do
        project = ProjectsFixtures.project_fixture(account_id: account.id, name: "project-#{i}")

        CommandEventsFixtures.command_event_fixture(
          project_id: project.id,
          ran_at: NaiveDateTime.add(~N[2025-06-05 10:00:00], i * 3600)
        )
      end

      # When
      recent_projects = Projects.get_recent_projects_for_account(account, 2)

      # Then
      assert length(recent_projects) == 2
    end

    test "only returns projects with interactions" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # Create projects
      project_with_interaction = ProjectsFixtures.project_fixture(account_id: account.id, name: "with-interaction")
      _project_without_interaction = ProjectsFixtures.project_fixture(account_id: account.id, name: "without-interaction")

      # Add interaction only to one project
      CommandEventsFixtures.command_event_fixture(
        project_id: project_with_interaction.id,
        ran_at: ~N[2025-06-05 10:00:00]
      )

      # When
      recent_projects = Projects.get_recent_projects_for_account(account)

      # Then
      assert length(recent_projects) == 1
      assert hd(recent_projects).name == "with-interaction"
    end

    test "includes previews in preload" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      project = ProjectsFixtures.project_fixture(account_id: account.id)
      AppBuildsFixtures.preview_fixture(project: project)

      CommandEventsFixtures.command_event_fixture(
        project_id: project.id,
        ran_at: ~N[2025-06-05 10:00:00]
      )

      # When
      recent_projects = Projects.get_recent_projects_for_account(account, 1)

      # Then
      project_with_previews = hd(recent_projects)
      assert Ecto.assoc_loaded?(project_with_previews.previews)
      assert length(project_with_previews.previews) == 1
    end

    test "returns empty list when account has no projects with interactions" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # Create project without interaction
      ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      recent_projects = Projects.get_recent_projects_for_account(account)

      # Then
      assert recent_projects == []
    end
  end

  describe "projects_by_vcs_repository_full_handle/1" do
    test "returns empty list when no projects found" do
      # Given
      vcs_handle = "nonexistent/project"

      # When
      projects = Projects.projects_by_vcs_repository_full_handle(vcs_handle)

      # Then
      assert [] == projects
    end

    test "returns single project when one project connected to repository" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      vcs_handle = "tuist/tuist"

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      # When
      projects = Projects.projects_by_vcs_repository_full_handle(vcs_handle)

      # Then
      assert length(projects) == 1
      assert List.first(projects).id == project.id
    end

    test "returns multiple projects for monorepo" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      vcs_handle = "tuist/monorepo"

      project_one =
        ProjectsFixtures.project_fixture(
          name: "mobile-app",
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      project_two =
        ProjectsFixtures.project_fixture(
          name: "admin-panel",
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      # When
      projects = Projects.projects_by_vcs_repository_full_handle(vcs_handle)

      # Then
      assert projects |> Enum.map(& &1.id) |> Enum.sort() == [project_one.id, project_two.id]
    end

    test "matches the repository handle case-insensitively" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: "Tuist/Tuist",
            provider: :github
          ]
        )

      # When
      projects = Projects.projects_by_vcs_repository_full_handle("tuist/tuist")

      # Then
      assert Enum.map(projects, & &1.id) == [project.id]
    end

    test "returns projects with preloaded associations" do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "test-org")
      account = Accounts.get_account_from_organization(organization)
      vcs_handle = "test-org/test-project"

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      # When
      [got_project] = Projects.projects_by_vcs_repository_full_handle(vcs_handle, preload: [:account])

      # Then
      assert got_project.id == project.id
    end
  end

  describe "project_by_name_and_vcs_repository_full_handle/2" do
    test "returns project when found" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      vcs_handle = "tuist/monorepo"
      project_name = "mobile-app"

      project =
        ProjectsFixtures.project_fixture(
          name: project_name,
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      # When
      {:ok, got_project} = Projects.project_by_name_and_vcs_repository_full_handle(project_name, vcs_handle)

      # Then
      assert got_project.id == project.id
    end

    test "returns error when project not found" do
      # Given
      vcs_handle = "tuist/monorepo"
      project_name = "nonexistent"

      # When
      result = Projects.project_by_name_and_vcs_repository_full_handle(project_name, vcs_handle)

      # Then
      assert {:error, :not_found} == result
    end

    test "returns correct project when multiple projects in monorepo" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      vcs_handle = "tuist/monorepo"

      project_one =
        ProjectsFixtures.project_fixture(
          name: "mobile-app",
          account_id: account.id,
          vcs_connection: [
            repository_full_handle: vcs_handle,
            provider: :github
          ]
        )

      ProjectsFixtures.project_fixture(
        name: "admin-panel",
        account_id: account.id,
        vcs_connection: [
          repository_full_handle: vcs_handle,
          provider: :github
        ]
      )

      # When
      {:ok, got_project} = Projects.project_by_name_and_vcs_repository_full_handle("mobile-app", vcs_handle)

      # Then
      assert got_project.id == project_one.id
    end
  end

  describe "create_vcs_connection/1" do
    test "creates a new VCS connection" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = Repo.preload(project, :account).account

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "test-installation-123"
        })

      attrs = %{
        project_id: project.id,
        provider: :github,
        repository_full_handle: "tuist/tuist",
        github_app_installation_id: github_app_installation.id
      }

      # When
      {:ok, vcs_connection} = Projects.create_vcs_connection(attrs)

      # Then
      assert vcs_connection.project_id == project.id
      assert vcs_connection.provider == :github
      assert vcs_connection.repository_full_handle == "tuist/tuist"
      assert vcs_connection.github_app_installation_id == github_app_installation.id
    end

    test "returns error with invalid attrs" do
      # Given
      attrs = %{
        provider: :github,
        repository_full_handle: "tuist/tuist"
      }

      # When
      {:error, changeset} = Projects.create_vcs_connection(attrs)

      # Then
      assert %{project_id: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "delete_vcs_connection/1" do
    test "deletes a VCS connection" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = Repo.preload(project, :account).account

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "test-installation-456"
        })

      {:ok, vcs_connection} =
        Projects.create_vcs_connection(%{
          project_id: project.id,
          provider: :github,
          repository_full_handle: "tuist/tuist",
          github_app_installation_id: github_app_installation.id
        })

      # When
      {:ok, _} = Projects.delete_vcs_connection(vcs_connection)

      # Then
      assert Projects.get_vcs_connection(vcs_connection.id) == {:error, :not_found}
    end
  end

  describe "get_vcs_connection/1" do
    test "returns VCS connection when it exists" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = Repo.preload(project, :account).account

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "test-installation-789"
        })

      {:ok, vcs_connection} =
        Projects.create_vcs_connection(%{
          project_id: project.id,
          provider: :github,
          repository_full_handle: "tuist/tuist",
          github_app_installation_id: github_app_installation.id
        })

      # When
      {:ok, got} = Projects.get_vcs_connection(vcs_connection.id)

      # Then
      assert got.id == vcs_connection.id
      assert got.repository_full_handle == "tuist/tuist"
    end

    test "returns error when VCS connection does not exist" do
      # When
      got = Projects.get_vcs_connection("01909854-f9d1-7f9d-8956-b59155b0d8cc")

      # Then
      assert got == {:error, :not_found}
    end
  end

  describe "has_vcs_connection?/1" do
    test "returns true when project has VCS connection with GitHub app installation" do
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "org/repo",
            provider: :github
          ]
        )

      project = Repo.preload(project, vcs_connection: :github_app_installation)

      assert Projects.has_vcs_connection?(project)
    end

    test "returns false when project has no VCS connection" do
      project = ProjectsFixtures.project_fixture()
      project = Repo.preload(project, vcs_connection: :github_app_installation)

      refute Projects.has_vcs_connection?(project)
    end

    test "returns false when VCS connection has no GitHub app installation" do
      project = ProjectsFixtures.project_fixture()

      Projects.create_vcs_connection(%{
        project_id: project.id,
        provider: :github,
        repository_full_handle: "org/repo",
        github_app_installation_id: nil
      })

      project = Repo.preload(project, vcs_connection: :github_app_installation)

      refute Projects.has_vcs_connection?(project)
    end
  end

  describe "set_project_logo/3" do
    test "stores the binary and persists the storage key on the project" do
      project = ProjectsFixtures.project_fixture()
      binary = "png-bytes"

      expect(Tuist.Storage, :put_object, fn key, ^binary, :project_logos ->
        assert String.starts_with?(key, "project-logos/#{project.id}/")
        assert String.ends_with?(key, ".png")
        :ok
      end)

      assert {:ok, updated} = Projects.set_project_logo(project, binary, "image/png")
      assert String.starts_with?(updated.logo_storage_key, "project-logos/#{project.id}/")
      assert String.ends_with?(updated.logo_storage_key, ".png")

      reloaded = Projects.get_project_by_id(project.id)
      assert reloaded.logo_storage_key == updated.logo_storage_key
    end

    test "replacing a logo deletes the previous object" do
      project = ProjectsFixtures.project_fixture()
      stub(Tuist.Storage, :put_object, fn _key, _binary, _actor -> :ok end)

      {:ok, first} = Projects.set_project_logo(project, "first", "image/png")
      previous_key = first.logo_storage_key

      expect(Tuist.Storage, :put_object, fn _key, _binary, _actor -> :ok end)
      expect(Tuist.Storage, :delete_object, fn ^previous_key, :project_logos -> :ok end)

      assert {:ok, second} = Projects.set_project_logo(first, "second", "image/jpeg")
      assert second.logo_storage_key != previous_key
      assert String.ends_with?(second.logo_storage_key, ".jpg")
    end

    test "rejects unsupported content types without writing to storage" do
      project = ProjectsFixtures.project_fixture()
      reject(&Tuist.Storage.put_object/3)

      assert {:error, :unsupported_logo_content_type} =
               Projects.set_project_logo(project, "gif-bytes", "image/gif")

      assert is_nil(Projects.get_project_by_id(project.id).logo_storage_key)
    end
  end

  describe "prepare_project_logo_upload/2 + finalize_project_logo_upload/2" do
    test "finalizing commits the storage_key returned by prepare" do
      project = ProjectsFixtures.project_fixture()

      stub(Tuist.Storage, :generate_upload_url, fn key, :project_logos, _opts ->
        assert String.starts_with?(key, "project-logos/#{project.id}/")
        assert String.ends_with?(key, ".webp")
        "https://storage.example.com/#{key}"
      end)

      assert {:ok, prepared} = Projects.prepare_project_logo_upload(project, "image/webp")
      assert String.starts_with?(prepared.upload_url, "https://storage.example.com/")
      assert is_binary(prepared.upload_token)
      assert prepared.method == "PUT"
      assert prepared.content_type == "image/webp"

      stub(Tuist.Storage, :object_exists?, fn key, :project_logos ->
        assert key == prepared.storage_key
        true
      end)

      reject(&Tuist.Storage.delete_object/2)

      assert {:ok, updated} = Projects.finalize_project_logo_upload(project, prepared.upload_token)
      assert updated.logo_storage_key == prepared.storage_key
    end

    test "finalizing rejects unsupported content type at prepare time" do
      project = ProjectsFixtures.project_fixture()
      reject(&Tuist.Storage.generate_upload_url/3)

      assert {:error, :unsupported_logo_content_type} =
               Projects.prepare_project_logo_upload(project, "image/gif")
    end

    test "finalizing errors when the object is missing" do
      project = ProjectsFixtures.project_fixture()
      stub(Tuist.Storage, :generate_upload_url, fn _key, _actor, _opts -> "https://x/y" end)

      {:ok, prepared} = Projects.prepare_project_logo_upload(project, "image/png")

      stub(Tuist.Storage, :object_exists?, fn _key, _actor -> false end)

      assert {:error, :logo_object_not_found} =
               Projects.finalize_project_logo_upload(project, prepared.upload_token)

      assert is_nil(Projects.get_project_by_id(project.id).logo_storage_key)
    end

    test "finalizing refuses a token issued for another project" do
      project_a = ProjectsFixtures.project_fixture()
      project_b = ProjectsFixtures.project_fixture()
      stub(Tuist.Storage, :generate_upload_url, fn _key, _actor, _opts -> "https://x/y" end)

      {:ok, prepared} = Projects.prepare_project_logo_upload(project_b, "image/png")

      assert {:error, :logo_upload_token_project_mismatch} =
               Projects.finalize_project_logo_upload(project_a, prepared.upload_token)
    end

    test "finalizing refuses garbage tokens" do
      project = ProjectsFixtures.project_fixture()

      assert {:error, :invalid_logo_upload_token} =
               Projects.finalize_project_logo_upload(project, "not-a-token")
    end
  end

  describe "clear_project_logo/1" do
    test "clears the key and deletes the object" do
      project = ProjectsFixtures.project_fixture()
      stub(Tuist.Storage, :put_object, fn _key, _binary, _actor -> :ok end)

      {:ok, with_logo} = Projects.set_project_logo(project, "bytes", "image/webp")
      key = with_logo.logo_storage_key

      expect(Tuist.Storage, :delete_object, fn ^key, :project_logos -> :ok end)

      assert {:ok, cleared} = Projects.clear_project_logo(with_logo)
      assert is_nil(cleared.logo_storage_key)
      assert is_nil(Projects.get_project_by_id(project.id).logo_storage_key)
    end

    test "is a no-op when the project has no logo" do
      project = ProjectsFixtures.project_fixture()
      reject(&Tuist.Storage.delete_object/2)

      assert {:ok, unchanged} = Projects.clear_project_logo(project)
      assert unchanged.id == project.id
      assert is_nil(unchanged.logo_storage_key)
    end
  end
end
