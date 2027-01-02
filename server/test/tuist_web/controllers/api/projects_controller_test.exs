defmodule TuistWeb.API.ProjectsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.StubCase, billing: true
  use Mimic

  import OpenApiSpex.TestAssertions, only: [assert_schema: 3]

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Kura.Workers.SeedProjectCacheDemandWorker
  alias Tuist.Projects
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.API.Spec
  alias TuistWeb.Authentication
  alias TuistWeb.RateLimit.Authorization

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{user: user}
  end

  describe "POST /api/projects" do
    test "requires a workspace even with a single membership when detached", %{conn: conn, user: user} do
      Tuist.Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))

      conn =
        conn
        |> Authentication.put_current_user(Accounts.get_user_by_id(user.id))
        |> put_req_header("content-type", "application/json")

      assert json_response(post(conn, ~p"/api/projects", name: "my-project"), 400)
      assert json_response(post(conn, ~p"/api/projects", name: "my-project", organization: user.account.name), 200)
    end

    test "returns newly created personal project", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "#{user.account.name}/my-project")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "#{user.account.name}/my-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "seeds the account's cache from where the project was created", %{conn: conn, user: user} do
      # Given
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("x-forwarded-for", "203.0.113.10, 173.245.48.10")
        |> put_req_header("cf-ipcountry", "FR")

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "#{user.account.name}/my-project")

      # Then
      assert json_response(conn, :ok)

      assert_enqueued(
        worker: SeedProjectCacheDemandWorker,
        args: %{"account_id" => user.account.id, "origin" => "FR"}
      )
    end

    test "returns newly created personal project using just project_name", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", name: "my-project")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "#{user.account.name}/my-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "returns newly created project for a given organization",
         %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      {:ok, organization} = Accounts.create_organization(%{name: "tuist-org", creator: user})
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "tuist-org/my-project")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "tuist-org/my-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "returns newly created project for a given organization using project and organization names",
         %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      {:ok, organization} = Accounts.create_organization(%{name: "tuist-org", creator: user})
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", name: "my-project", organization: "tuist-org")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "tuist-org/my-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "returns newly created project with gradle build system",
         %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects",
          full_handle: "#{user.account.name}/my-gradle-project",
          build_system: "gradle"
        )

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "#{user.account.name}/my-gradle-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "gradle",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "returns newly created project with Bazel build system", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects",
          full_handle: "#{user.account.name}/my-bazel-project",
          build_system: "bazel"
        )

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "#{user.account.name}/my-bazel-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "bazel",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "creates Struo and legacy Once projects with the same build-system identity", %{conn: conn, user: user} do
      for build_system <- ["struo", "once"] do
        response =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects",
            full_handle: "#{user.account.name}/my-#{build_system}-project",
            build_system: build_system
          )
          |> json_response(:ok)

        refute Map.has_key?(response, "build_system")

        assert {:ok, %{build_system: :once}} =
                 Projects.get_project_by_slug("#{user.account.name}/my-#{build_system}-project")
      end
    end

    test "creates a Mix project", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects",
          full_handle: "#{user.account.name}/my-mix-project",
          build_system: "mix"
        )

      response = json_response(conn, :ok)
      refute Map.has_key?(response, "build_system")

      assert {:ok, %{build_system: :mix}} =
               Projects.get_project_by_slug("#{user.account.name}/my-mix-project")
    end

    test "creates a Cargo project without exposing an unsupported enum to shipped clients", %{conn: conn, user: user} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects",
          full_handle: "#{user.account.name}/my-cargo-project",
          build_system: "cargo"
        )

      response = json_response(conn, :ok)

      assert response == %{
               "id" => response["id"],
               "full_name" => "#{user.account.name}/my-cargo-project",
               "default_branch" => "main",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "token" => ""
             }

      assert {:ok, %{build_system: :cargo}} =
               Projects.get_project_by_slug("#{user.account.name}/my-cargo-project")
    end

    test "returns an error if the provided account doesn't exist", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "non-existing-org/my-project")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{
               "message" => "The account non-existing-org was not found"
             }
    end

    test "tells someone who deleted their organization to pick another", %{conn: conn, user: user} do
      {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
      Accounts.delete_organization!(organization)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "#{user.account.name}/my-project")

      assert json_response(conn, :forbidden)["message"] =~ "The organization #{user.account.name} was deleted"
    end

    test "returns an error if a user can't create projects for a given organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org")

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "tuist-org/my-project")

      # Then
      response = json_response(conn, :forbidden)

      assert response == %{
               "message" => "You don't have permission to create projects for the tuist-org account."
             }
    end

    test "returns bad request when organization contains a dot", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "tuist-org/my.project")

      # Then
      response = json_response(conn, :bad_request)

      assert response == %{
               "message" => "Project name can't contain a dot. Please use a different name, such as my-project."
             }
    end

    test "returns bad request when the full handle contains only a project or an account name", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "tuist-org")

      # Then
      response = json_response(conn, :bad_request)

      assert response == %{
               "message" => "The project full handle tuist-org is not in the format of account-handle/project-handle."
             }
    end

    test "returns bad request when the full handle contains extra handles", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "tuist-org/my-project/extra-handle")

      # Then
      response = json_response(conn, :bad_request)

      assert response == %{
               "message" =>
                 "The project full handle tuist-org/my-project/extra-handle is not in the format of account-handle/project-handle."
             }
    end

    test "returns project exists error", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)

      Projects.create_project(%{name: "my-project", account: account})

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects", full_handle: "#{account.name}/my-project")

      # Then
      response = json_response(conn, :bad_request)

      assert response == %{
               "message" => "Project already exists."
             }
    end
  end

  describe "GET /api/projects" do
    test "includes deprecated empty token field for backward compatibility with older clients", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)
      ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = get(conn, "/api/projects")

      response = json_response(conn, :ok)
      project = hd(response["projects"])
      assert Map.has_key?(project, "token")
      assert project["token"] == ""
    end

    test "omits build systems that shipped clients can't decode", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)
      ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :once)
      ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :cargo)

      conn = get(conn, "/api/projects")

      response = json_response(conn, :ok)
      assert length(response["projects"]) == 2

      for project <- response["projects"] do
        refute Map.has_key?(project, "build_system")
        assert_schema(project, "Project", Spec.spec())
      end
    end

    test "lists all user projects", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      user_account = Accounts.get_account_from_user(user)

      {:ok, organization} = Accounts.create_organization(%{name: "tuist-org", creator: user})
      organization_account = Accounts.get_account_from_organization(organization)
      Accounts.add_user_to_organization(user, organization)

      project_one = ProjectsFixtures.project_fixture(account_id: organization_account.id)
      project_two = ProjectsFixtures.project_fixture(account_id: user_account.id)

      # When
      conn = get(conn, "/api/projects")

      # Then
      response = json_response(conn, :ok)

      assert Enum.find_value(response["projects"], fn value ->
               value == %{
                 "id" => project_one.id,
                 "full_name" => "tuist-org/#{project_one.name}",
                 "default_branch" => project_one.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(project_one.visibility),
                 "build_system" => Atom.to_string(project_one.build_system),
                 "token" => ""
               }
             end)

      assert Enum.find_value(response["projects"], fn value ->
               value == %{
                 "id" => project_two.id,
                 "full_name" => "#{user_account.name}/#{project_two.name}",
                 "default_branch" => project_two.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(project_two.visibility),
                 "build_system" => Atom.to_string(project_two.build_system),
                 "token" => ""
               }
             end)

      assert length(response["projects"]) == 2
      assert Enum.all?(response["projects"], &(&1["token"] == ""))
    end

    test "lists all user projects when associated with a google hosted domain", %{conn: conn} do
      # Given
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      user_account = Accounts.get_account_from_user(user)

      {:ok, organization} = Accounts.create_organization(%{name: "tuist-org", creator: user})

      Accounts.update_organization(organization, %{
        sso_provider: :google,
        sso_organization_id: domain
      })

      organization_account = Accounts.get_account_from_organization(organization)

      project_one = ProjectsFixtures.project_fixture(account_id: organization_account.id)
      project_two = ProjectsFixtures.project_fixture(account_id: user_account.id)

      # When
      conn = get(conn, "/api/projects")

      # Then
      response = json_response(conn, :ok)

      assert Enum.find_value(response["projects"], fn value ->
               value == %{
                 "id" => project_one.id,
                 "full_name" => "tuist-org/#{project_one.name}",
                 "default_branch" => project_one.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(project_one.visibility),
                 "build_system" => Atom.to_string(project_one.build_system),
                 "token" => ""
               }
             end)

      assert Enum.find_value(response["projects"], fn value ->
               value == %{
                 "id" => project_two.id,
                 "full_name" => "#{user_account.name}/#{project_two.name}",
                 "default_branch" => project_two.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(project_two.visibility),
                 "build_system" => Atom.to_string(project_two.build_system),
                 "token" => ""
               }
             end)

      assert length(response["projects"]) == 2
      assert Enum.all?(response["projects"], &(&1["token"] == ""))
    end

    test "lists all projects for an authenticated account subject", %{conn: conn} do
      account = AccountsFixtures.account_fixture()
      project_one = ProjectsFixtures.project_fixture(account_id: account.id)
      project_two = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: [], all_projects: true})
        |> get(~p"/api/projects")

      response = json_response(conn, :ok)

      handles = Enum.map(response["projects"], & &1["full_name"])

      assert Enum.sort(handles) ==
               Enum.sort([
                 "#{account.name}/#{project_one.name}",
                 "#{account.name}/#{project_two.name}"
               ])

      assert Enum.all?(response["projects"], &(&1["token"] == ""))
    end

    test "lists only the permitted projects for a restricted authenticated account subject", %{conn: conn} do
      account = AccountsFixtures.account_fixture()
      allowed_project = ProjectsFixtures.project_fixture(account_id: account.id)
      blocked_project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: [],
          all_projects: false,
          project_ids: [allowed_project.id]
        })
        |> get(~p"/api/projects")

      response = json_response(conn, :ok)

      assert response["projects"] == [
               %{
                 "id" => allowed_project.id,
                 "full_name" => "#{account.name}/#{allowed_project.name}",
                 "default_branch" => allowed_project.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(allowed_project.visibility),
                 "build_system" => Atom.to_string(allowed_project.build_system),
                 "token" => ""
               }
             ]

      refute Enum.any?(response["projects"], &(&1["id"] == blocked_project.id))
    end

    test "lists the current project for a project token subject", %{conn: conn} do
      project = ProjectsFixtures.project_fixture()

      conn =
        conn
        |> Authentication.put_current_project(project)
        |> get(~p"/api/projects")

      response = json_response(conn, :ok)

      assert response["projects"] == [
               %{
                 "id" => project.id,
                 "full_name" => "#{project.account.name}/#{project.name}",
                 "default_branch" => project.default_branch,
                 "sandbox_prebuild_interval_hours" => nil,
                 "visibility" => Atom.to_string(project.visibility),
                 "build_system" => Atom.to_string(project.build_system),
                 "token" => ""
               }
             ]
    end

    test "requires authentication", %{conn: conn} do
      conn = get(conn, ~p"/api/projects")
      response = json_response(conn, :unauthorized)
      assert response["message"] == "You need to be authenticated to access this resource."
    end
  end

  describe "GET /api/projects/{account_name}/{project_name}" do
    test "Returns a user's project by its handle", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn = get(conn, "/api/projects/#{account.name}/#{project.name}")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => project.id,
               "full_name" => "#{account.name}/#{project.name}",
               "default_branch" => project.default_branch,
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    for build_system <- [:once, :cargo] do
      @build_system build_system

      test "omits #{@build_system} from the enum that shipped clients can't decode", %{conn: conn, user: user} do
        conn = Authentication.put_current_user(conn, user)
        project = ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: @build_system)

        conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}")

        response = json_response(conn, :ok)
        refute Map.has_key?(response, "build_system")
        assert response["full_name"] == "#{user.account.name}/#{project.name}"
      end
    end

    test "Returns an organization's project by its handle", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      Accounts.add_user_to_organization(user, organization)

      # When
      conn = get(conn, "/api/projects/#{account.name}/#{project.name}")

      # Then
      response = json_response(conn, :ok)

      assert response == %{
               "id" => project.id,
               "full_name" => "#{account.name}/#{project.name}",
               "default_branch" => project.default_branch,
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "build_system" => "xcode",
               "token" => ""
             }

      assert response["token"] == ""
    end

    test "Returns a not found error if an account does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, "/api/projects/non-existing-account/non-existing-project")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{
               "message" => "Account non-existing-account not found."
             }
    end

    test "Returns a not found error if a project does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)

      # When
      conn = get(conn, "/api/projects/#{account.name}/non-existing-project")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{
               "message" => "Project #{account.name}/non-existing-project not found."
             }
    end

    test "Returns a not found error if a project does not exist under another user's account", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      # When
      conn = get(conn, "/api/projects/#{account.name}/non-existing-project")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{
               "message" => "Project #{account.name}/non-existing-project not found."
             }
    end

    test "Returns an unauthenticated error if a user doesn't have a permission to read the project",
         %{
           conn: conn,
           user: user
         } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn = get(conn, "/api/projects/#{account.name}/#{project.name}")

      # Then
      response = json_response(conn, :forbidden)

      assert response == %{
               "message" => "You don't have permission to read the #{project.name} project."
             }
    end
  end

  describe "PUT /api/projects/:account_handle/:project_handle" do
    test "sets, preserves, and disables the prebuild schedule", %{conn: conn, user: user} do
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)
      url = ~p"/api/projects/#{user.account.name}/#{project.name}"

      for hours <- [6, 24, 168] do
        response =
          conn |> put_req_header("content-type", "application/json") |> put(url, sandbox_prebuild_interval_hours: hours)

        assert json_response(response, :ok)["sandbox_prebuild_interval_hours"] == hours
        assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == hours
      end

      response = conn |> put_req_header("content-type", "application/json") |> put(url, default_branch: "trunk")
      assert json_response(response, :ok)["sandbox_prebuild_interval_hours"] == 168

      response =
        conn |> put_req_header("content-type", "application/json") |> put(url, sandbox_prebuild_interval_hours: 0)

      assert json_response(response, :ok)["sandbox_prebuild_interval_hours"] == nil
      assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == nil
      assert Projects.get_project_by_id(project.id).default_branch == "trunk"
    end

    test "rejects invalid schedules and unauthorized schedule updates", %{conn: conn, user: user} do
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      {:ok, project} = Projects.update_project(project, %{sandbox_prebuild_interval_hours: 24})
      url = ~p"/api/projects/#{user.account.name}/#{project.name}"

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(url, sandbox_prebuild_interval_hours: 12)

      assert json_response(response, :bad_request)

      stranger = AccountsFixtures.user_fixture(preload: [:account])

      response =
        conn
        |> Authentication.put_current_user(stranger)
        |> put_req_header("content-type", "application/json")
        |> put(url, sandbox_prebuild_interval_hours: 0)

      assert json_response(response, :forbidden)
      assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == 24
    end

    test "updates a Cargo project without exposing an unsupported enum to shipped clients", %{conn: conn, user: user} do
      project = ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :cargo)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{user.account.name}/#{project.name}", default_branch: "develop")

      response = json_response(conn, :ok)

      assert response == %{
               "id" => project.id,
               "full_name" => "#{user.account.name}/#{project.name}",
               "default_branch" => "develop",
               "sandbox_prebuild_interval_hours" => nil,
               "repository_url" => nil,
               "visibility" => "private",
               "token" => ""
             }

      assert {:ok, %{build_system: :cargo}} = Projects.get_project_by_slug("#{user.account.name}/#{project.name}")
    end

    test "updates a project with a default branch", %{conn: conn, user: user} do
      # Given

      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account.name}/#{project.name}",
          default_branch: "new-default-branch"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["default_branch"] == "new-default-branch"
    end

    test "updates a project with public visibility", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account.name}/#{project.name}",
          visibility: "public"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["visibility"] == "public"
      assert Projects.get_project_by_id(project.id).visibility == :public
    end

    test "updates a project's default branch and visibility", %{
      conn: conn
    } do
      # Given
      user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :github,
          uid: System.unique_integer([:positive]),
          info: %{
            email: AccountsFixtures.unique_user_email()
          }
        })

      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account.name}/#{project.name}",
          default_branch: "develop",
          visibility: "public"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["default_branch"] == "develop"
      assert response["visibility"] == "public"
    end

    test "returns :forbidden when user is not an admin of an organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account.name}/#{project.name}",
          default_branch: "new-default-branch"
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action."
    end

    test "returns :not_found when project does not exist", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{user.account.name}/non-existing-project",
          default_branch: "new-default-branch"
        )

      response = json_response(conn, :not_found)
      assert response["message"] == "Project #{user.account.name}/non-existing-project was not found."
    end
  end

  describe "DELETE /api/projects/{id}" do
    test "Deletes a given project", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn = delete(conn, "/api/projects/#{project.id}")

      # Then
      response = response(conn, :no_content)

      assert response == ""

      refute Projects.get_project_by_id(project.id)
    end

    test "Returns a not found error if a project does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = delete(conn, "/api/projects/1")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{
               "message" => "Project not found."
             }
    end

    test "answers another tenant's project exactly like a missing one", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      missing_id = project.id + 1_000_000

      # When
      other_tenant_conn = delete(conn, "/api/projects/#{project.id}")
      missing_conn = delete(conn, "/api/projects/#{missing_id}")

      # Then
      assert json_response(other_tenant_conn, :not_found) == %{"message" => "Project not found."}
      assert other_tenant_conn.resp_body == missing_conn.resp_body
      assert missing_conn.status == 404
      refute other_tenant_conn.resp_body =~ account.name
      assert Projects.get_project_by_id(project.id)
    end

    test "returns a forbidden error to a member who can read but not delete the project", %{
      conn: conn,
      user: user
    } do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      Accounts.add_user_to_organization(user, organization, role: :user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn = conn |> Authentication.put_current_user(user) |> delete("/api/projects/#{project.id}")

      # Then
      assert json_response(conn, :forbidden) == %{"message" => "You don't have permission to delete this project."}
      assert Projects.get_project_by_id(project.id)
    end

    test "throttles a member's forbidden deletes through the authorization rate limiter", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Authorization, :hit, fn _conn -> {:deny, 30_000} end)
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)
      project = ProjectsFixtures.project_fixture(account_id: Accounts.get_account_from_organization(organization).id)

      # When
      conn = conn |> Authentication.put_current_user(user) |> delete("/api/projects/#{project.id}")

      # Then
      assert json_response(conn, :too_many_requests)
      assert get_resp_header(conn, "retry-after") == ["30"]
      assert Projects.get_project_by_id(project.id)
    end

    test "throttles denials through the authorization rate limiter, missing ids included", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Authorization, :hit, fn _conn -> {:deny, 30_000} end)
      conn = Authentication.put_current_user(conn, user)

      project =
        ProjectsFixtures.project_fixture(
          account_id: AccountsFixtures.organization_fixture(preload: [:account]).account.id
        )

      # When
      other_tenant_conn = delete(conn, "/api/projects/#{project.id}")
      missing_conn = delete(conn, "/api/projects/#{project.id + 1_000_000}")

      # Then
      for denied_conn <- [other_tenant_conn, missing_conn] do
        assert json_response(denied_conn, :too_many_requests)
        assert get_resp_header(denied_conn, "retry-after") == ["30"]
        assert get_resp_header(denied_conn, "x-tuist-throttle-reason") == ["authorization"]
      end

      assert other_tenant_conn.resp_body == missing_conn.resp_body
      assert Projects.get_project_by_id(project.id)
    end

    test "doesn't count an owner's delete as a denial", %{conn: conn, user: user} do
      # Given
      reject(&Authorization.hit/1)
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      # When
      conn = conn |> Authentication.put_current_user(user) |> delete("/api/projects/#{project.id}")

      # Then
      assert response(conn, :no_content) == ""
      refute Projects.get_project_by_id(project.id)
    end
  end

  describe "with an account token" do
    setup %{user: user} do
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      other_project = ProjectsFixtures.project_fixture(preload: [:account])

      %{account: organization.account, project: project, other_project: other_project}
    end

    test "reads a project of the token's account with project:admin:read", %{
      conn: conn,
      account: account,
      project: project
    } do
      conn =
        conn |> bearer(account, ["project:admin:read"]) |> get("/api/projects/#{account.name}/#{project.name}")

      assert json_response(conn, :ok)["full_name"] == "#{account.name}/#{project.name}"
    end

    test "cannot read a project of another account", %{conn: conn, account: account, other_project: other_project} do
      conn =
        conn
        |> bearer(account, ["project:admin:read"])
        |> get("/api/projects/#{other_project.account.name}/#{other_project.name}")

      assert json_response(conn, :forbidden)
    end

    test "cannot read a project outside the token's project list", %{conn: conn, account: account, project: project} do
      restricted_to = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> bearer(account, ["project:admin:read"], all_projects: false, project_ids: [restricted_to.id])
        |> get("/api/projects/#{account.name}/#{project.name}")

      assert json_response(conn, :forbidden)
    end

    test "creates a project in the token's account with project:admin:write", %{conn: conn, account: account} do
      conn =
        conn
        |> bearer(account, ["project:admin:write"])
        |> post("/api/projects", %{full_handle: "#{account.name}/created-by-token"})

      assert json_response(conn, :ok)["full_name"] == "#{account.name}/created-by-token"
    end

    test "creates a project in the token's account when no account is given", %{conn: conn, account: account} do
      conn =
        conn
        |> bearer(account, ["project:admin:write"])
        |> post("/api/projects", %{name: "created-by-token"})

      assert json_response(conn, :ok)["full_name"] == "#{account.name}/created-by-token"
    end

    test "cannot create a project in another account", %{conn: conn, account: account, other_project: other_project} do
      conn =
        conn
        |> bearer(account, ["project:admin:write"])
        |> post("/api/projects", %{full_handle: "#{other_project.account.name}/created-by-token"})

      assert json_response(conn, :forbidden)
    end

    test "cannot create a project when restricted to some projects", %{conn: conn, account: account, project: project} do
      conn =
        conn
        |> bearer(account, ["project:admin:write"], all_projects: false, project_ids: [project.id])
        |> post("/api/projects", %{full_handle: "#{account.name}/created-by-token"})

      assert json_response(conn, :forbidden)
    end

    test "updates a project with project:admin:write", %{conn: conn, account: account, project: project} do
      conn =
        conn
        |> bearer(account, ["project:admin:write"])
        |> put("/api/projects/#{account.name}/#{project.name}", %{default_branch: "trunk"})

      assert json_response(conn, :ok)["default_branch"] == "trunk"
    end

    test "cannot update a project with project:admin:read", %{conn: conn, account: account, project: project} do
      conn =
        conn
        |> bearer(account, ["project:admin:read"])
        |> put("/api/projects/#{account.name}/#{project.name}", %{default_branch: "trunk"})

      assert json_response(conn, :forbidden)
      assert Projects.get_project_by_id(project.id).default_branch == project.default_branch
    end

    test "deletes a project with project:admin:write", %{conn: conn, account: account, project: project} do
      conn = conn |> bearer(account, ["project:admin:write"]) |> delete("/api/projects/#{project.id}")

      assert response(conn, :no_content) == ""
      refute Projects.get_project_by_id(project.id)
    end

    test "cannot delete a project of another account", %{conn: conn, account: account, other_project: other_project} do
      conn = conn |> bearer(account, ["project:admin:write"]) |> delete("/api/projects/#{other_project.id}")

      assert json_response(conn, :not_found) == %{"message" => "Project not found."}
      assert Projects.get_project_by_id(other_project.id)
    end
  end

  defp bearer(conn, account, scopes, opts \\ []) do
    {:ok, {_account_token, token}} =
      Accounts.create_account_token(%{
        account: account,
        scopes: scopes,
        name: "token-#{TuistTestSupport.Utilities.unique_integer()}",
        all_projects: Keyword.get(opts, :all_projects, true),
        project_ids: Keyword.get(opts, :project_ids, [])
      })

    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
  end

  defp unique_sso_domain do
    "tuist-#{TuistTestSupport.Utilities.unique_integer(6)}.io"
  end

  defp google_oauth_identity(domain) do
    %{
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
    }
  end
end
