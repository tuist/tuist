defmodule TuistWeb.AnalyticsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.BuildEntities
  alias Tuist.BuildEntities.Identity
  alias Tuist.ClickHouseRepo
  alias Tuist.CommandEvents
  alias Tuist.CommandEvents.Event.Buffer
  alias Tuist.Environment
  alias Tuist.Kura.OriginRollup
  alias Tuist.Repo
  alias Tuist.Storage
  alias Tuist.Tests.Workers.RecordRunSelectionWorker
  alias Tuist.Xcode.XcodeGraph
  alias Tuist.Xcode.XcodeProject
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures
  alias TuistWeb.Authentication

  setup do
    user = AccountsFixtures.user_fixture(email: "tuist@tuist.dev")

    stub(Environment, :github_app_configured?, fn -> true end)
    %{user: user}
  end

  describe "POST /api/analytics" do
    test "errors if it authentices as a project from a non-CI environment", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      ran_at_string = "2025-02-28T15:51:12Z"

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            ran_at: ran_at_string,
            params: %{
              cacheable_targets: ["target1", "target2"],
              local_cache_target_hits: ["target1"],
              remote_cache_target_hits: ["target2"]
            },
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      assert json_response(conn, :bad_request) == %{
               "message" =>
                 "Project authentication using a project-scoped token is not supported from non-CI environments. If you are running this from a CI environment, you can use the environment variable CI=1 to indicate so."
             }
    end

    test "returns not found when the project was deleted after it was cached", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      Repo.delete!(project)

      stub(Tuist.Projects, :get_project_by_slug, fn _slug, _opts -> {:ok, project} end)

      # When / Then
      assert_raise TuistWeb.Errors.NotFoundError, fn ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          }
        )
      end

      Buffer.flush()

      assert ClickHouseRepo.aggregate(from(e in CommandEvents.Event, where: e.project_id == ^project.id), :count) == 0
    end

    test "returns newly created command event when cacheable analytics are missing", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert Map.delete(response, "actor") == %{
               "name" => "generate",
               "id" => command_event.id,
               "project_id" => project.id,
               "url" => url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}"),
               "test_run_url" => nil
             }

      assert command_event.is_ci == false
      assert command_event.client_id == "client-id"
    end

    test "returns newly created command event with status failure and error message", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id",
            status: "failure",
            error_message: "An error occurred"
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert Map.delete(response, "actor") == %{
               "name" => "generate",
               "id" => response["id"],
               "project_id" => project.id,
               "url" => url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}"),
               "test_run_url" => nil
             }

      assert command_event.status == :failure
      assert command_event.error_message == "An error occurred"
      assert command_event.user_id == user.id
    end

    test "attributes the command event to the user that authorized the account token", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["project:runs:write"],
          all_projects: true,
          issued_by: user
        })
        |> assign(:selected_project, project)
        |> put_req_header("content-type", "application/json")

      # When
      conn =
        post(
          conn,
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.user_id == user.id
    end

    test "attributes the command event when the account token arrives as a bearer header", %{
      conn: conn,
      user: user
    } do
      # Drives the real pipeline rather than assigning the subject: the bug this
      # guards against was a mismatch between what AuthenticationPlug assigns and
      # what the controller reads, which a pre-assigned subject cannot surface.
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      {:ok, access_token, _claims} =
        Tuist.Authentication.encode_and_sign(
          account,
          %{
            "type" => "account",
            "scopes" => ["project:runs:write"],
            "all_projects" => true,
            "user_id" => user.id,
            "preferred_username" => account.name
          },
          token_type: :access
        )

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.user_id == user.id
    end

    test "leaves the command event unattributed when the token was minted for CI", %{
      conn: conn,
      user: user
    } do
      # A token created for CI records the account that minted it, but no person
      # authorized the runs it uploads. Attributing those to its creator would put
      # someone's name on every CI run in the account.
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["project:runs:write"],
          all_projects: true,
          token_id: Ecto.UUID.generate(),
          created_by_account_id: account.id
        })
        |> assign(:selected_project, project)
        |> put_req_header("content-type", "application/json")

      # When
      conn =
        post(
          conn,
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: true,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.user_id == nil
    end

    test "returns newly created command event when CI and authenticated as a project", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{
              cacheable_targets: ["target1", "target2"],
              local_cache_target_hits: ["target1"],
              remote_cache_target_hits: ["target2"]
            },
            is_ci: true,
            client_id: "client-id"
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert Map.delete(response, "actor") == %{
               "id" => response["id"],
               "name" => "generate",
               "project_id" => project.id,
               "url" => url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}"),
               "test_run_url" => nil
             }

      assert command_event.is_ci == true
    end

    test "counts where a cache run came from unless a private runner cache served it", %{conn: conn, user: user} do
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      stub(TuistWeb.RemoteIp, :attributed_origin, fn _conn -> {:ok, "FR"} end)

      post_cache_run = fn cache_endpoint ->
        conn
        |> Authentication.put_current_project(project)
        |> assign(:selected_project, project)
        |> put_req_header("content-type", "application/json")
        |> post("/api/analytics?project_id=#{account.name}/#{project.name}", %{
          name: "build",
          command_arguments: [],
          duration: 100,
          tuist_version: "1.0.0",
          swift_version: "5.0",
          macos_version: "10.15",
          params: %{},
          cache_endpoint: cache_endpoint,
          is_ci: true,
          client_id: "client-id"
        })
        |> json_response(:ok)
      end

      post_cache_run.("https://#{account.name}-scw-fr-par-runners.kura.tuist.dev")
      assert Repo.all(from(rollup in OriginRollup, where: rollup.account_id == ^account.id)) == []

      post_cache_run.("https://#{account.name}.cache.tuist.dev")

      assert [%OriginRollup{origin: "FR", run_count: 1}] =
               Repo.all(from(rollup in OriginRollup, where: rollup.account_id == ^account.id))
    end

    test "returns newly created command event with xcode_graph", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      FunWithFlags.enable(:build_entities, for_actor: project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id",
            xcode_graph: %{
              name: "Graph",
              binary_build_duration: 1000,
              projects: [
                %{
                  name: "ProjectA",
                  path: ".",
                  targets: [
                    %{
                      name: "TargetA",
                      binary_cache_metadata: %{hash: "hash-a", hit: "local", build_duration: 1000}
                    },
                    %{
                      name: "TargetATests",
                      selective_testing_metadata: %{hash: "hash-a-tests", hit: "remote"}
                    }
                  ]
                }
              ]
            }
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert Map.delete(response, "actor") == %{
               "name" => "generate",
               "id" => response["id"],
               "project_id" => project.id,
               "url" => url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}"),
               "test_run_url" => nil
             }

      assert command_event.cacheable_targets == ["TargetA"]
      assert command_event.local_cache_target_hits == ["TargetA"]
      assert command_event.remote_cache_target_hits == []
      assert command_event.test_targets == ["TargetATests"]
      assert command_event.local_test_target_hits == []
      assert command_event.remote_test_target_hits == ["TargetATests"]

      Tuist.Xcode.XcodeGraph.Buffer.flush()
      Tuist.Xcode.XcodeProject.Buffer.flush()
      Tuist.Xcode.XcodeTarget.Buffer.flush()

      xcode_graph =
        ClickHouseRepo.one(from(xg in XcodeGraph, where: xg.command_event_id == ^command_event.id))

      assert xcode_graph.name == "Graph"
      assert xcode_graph.binary_build_duration == 1000

      xcode_projects =
        ClickHouseRepo.all(from(xp in XcodeProject, where: xp.xcode_graph_id == ^xcode_graph.id))

      assert Enum.map(xcode_projects, & &1.name) == ["ProjectA"]

      command_event = ClickHouseRepo.preload(command_event, [:xcode_targets])
      xcode_targets = Enum.sort_by(command_event.xcode_targets, & &1.name)

      assert Enum.map(xcode_targets, & &1.name) == ["TargetA", "TargetATests"]
      assert Enum.map(xcode_targets, & &1.binary_cache_hash) == ["hash-a", nil]
      assert Enum.map(xcode_targets, & &1.binary_cache_hit) == ["local", "miss"]
      assert Enum.map(xcode_targets, & &1.binary_build_duration) == [1000, nil]
      assert Enum.map(xcode_targets, & &1.selective_testing_hash) == [nil, "hash-a-tests"]
      assert Enum.map(xcode_targets, & &1.selective_testing_hit) == ["miss", "remote"]

      entity_id = Identity.id(project.id, :xcode, "module", %{"project" => "ProjectA", "target" => "TargetA"})

      assert {[%{id: ^entity_id, name: "TargetA", observations: 1}], _meta} =
               BuildEntities.list(project.id, :xcode, "module")

      assert {[%{parent_id: parent_id, cache_status: "hit_local", status: "unknown", duration_ms: nil}], _meta} =
               BuildEntities.history(project.id, :xcode, "module", entity_id)

      assert parent_id == command_event.id
    end

    test "returns newly created command event with xcode_graph including subhashes", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            subcommand: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id",
            xcode_graph: %{
              name: "Graph",
              binary_build_duration: 1000,
              projects: [
                %{
                  name: "ProjectA",
                  path: ".",
                  targets: [
                    %{
                      name: "TargetA",
                      product: "framework",
                      bundle_id: "com.example.targeta",
                      product_name: "TargetA",
                      destinations: ["iphone", "ipad"],
                      binary_cache_metadata: %{
                        hash: "hash-a",
                        hit: "local",
                        build_duration: 1000,
                        subhashes: %{
                          sources: "abc123sources",
                          destinations: ["iPhone"],
                          embedded_product_references: "embedded-hash",
                          foreign_build: "foreign-hash",
                          test_device: "",
                          test_runtime: "",
                          resources: "def456resources",
                          dependencies: "ghi789dependencies",
                          environment: "jkl012environment",
                          deployment_target: "mno345deployment",
                          project_settings: "pqr678projectsettings",
                          target_settings: "stu901targetsettings",
                          additional_hashing_inputs: "vwx234additionalinputs",
                          additional_strings: ["CUSTOM_FLAG_1", "CUSTOM_FLAG_2"]
                        }
                      }
                    },
                    %{
                      name: "ExternalTarget",
                      product: "static_library",
                      bundle_id: "",
                      product_name: "ExternalTarget",
                      destinations: ["mac"],
                      binary_cache_metadata: %{
                        hash: "hash-external",
                        hit: "remote",
                        build_duration: 500,
                        subhashes: %{
                          external: "external123hash"
                        }
                      }
                    }
                  ]
                }
              ]
            }
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      Tuist.Xcode.XcodeGraph.Buffer.flush()
      Tuist.Xcode.XcodeProject.Buffer.flush()
      Tuist.Xcode.XcodeTarget.Buffer.flush()

      command_event = ClickHouseRepo.preload(command_event, [:xcode_targets])
      xcode_targets = Enum.sort_by(command_event.xcode_targets, & &1.name)

      # Verify target names
      assert Enum.map(xcode_targets, & &1.name) == ["ExternalTarget", "TargetA"]

      # Find each target
      target_a = Enum.find(xcode_targets, &(&1.name == "TargetA"))
      external_target = Enum.find(xcode_targets, &(&1.name == "ExternalTarget"))

      # Verify TargetA metadata
      assert target_a.product == "framework"
      assert target_a.bundle_id == "com.example.targeta"
      assert target_a.product_name == "TargetA"
      assert target_a.destinations == ["iphone", "ipad"]

      # Verify TargetA subhashes
      assert target_a.sources_hash == "abc123sources"
      assert target_a.resources_hash == "def456resources"
      assert target_a.dependencies_hash == "ghi789dependencies"
      assert target_a.environment_hash == "jkl012environment"
      assert target_a.deployment_target_hash == "mno345deployment"
      assert target_a.project_settings_hash == "pqr678projectsettings"
      assert target_a.target_settings_hash == "stu901targetsettings"
      assert target_a.additional_hashing_inputs_hash == "vwx234additionalinputs"
      assert target_a.additional_strings == ["CUSTOM_FLAG_1", "CUSTOM_FLAG_2"]
      assert target_a.external_hash == ""
      assert target_a.hashed_destinations == ["iPhone"]
      assert target_a.embedded_product_references_hash == "embedded-hash"
      assert target_a.foreign_build_hash == "foreign-hash"
      assert target_a.test_device == ""
      assert target_a.test_runtime == ""

      # Verify ExternalTarget metadata
      assert external_target.product == "static_library"
      assert external_target.destinations == ["mac"]

      # Verify ExternalTarget has only external_hash set
      assert external_target.external_hash == "external123hash"
      assert external_target.sources_hash == ""
      assert external_target.resources_hash == ""
    end

    test "returns newly created command event with selective_testing_metadata subhashes", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "test",
            subcommand: "test",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id",
            xcode_graph: %{
              name: "Graph",
              projects: [
                %{
                  name: "ProjectA",
                  path: ".",
                  targets: [
                    %{
                      name: "AppTests",
                      product: "unit_tests",
                      bundle_id: "com.example.apptests",
                      product_name: "AppTests",
                      destinations: ["iphone"],
                      selective_testing_metadata: %{
                        hash: "tests-hash-a",
                        hit: "miss",
                        subhashes: %{
                          sources: "tests-sources-hash",
                          destinations: ["iPhone"],
                          embedded_product_references: "",
                          foreign_build: "foreign-hash",
                          test_device: "",
                          test_runtime: "",
                          dependencies: "tests-deps-hash",
                          environment: "tests-env-hash",
                          project_settings: "tests-project-settings",
                          additional_hashing_inputs: "tests-additional-inputs-hash"
                        }
                      }
                    }
                  ]
                }
              ]
            }
          }
        )

      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      Tuist.Xcode.XcodeGraph.Buffer.flush()
      Tuist.Xcode.XcodeProject.Buffer.flush()
      Tuist.Xcode.XcodeTarget.Buffer.flush()

      command_event = ClickHouseRepo.preload(command_event, [:xcode_targets])
      [target] = command_event.xcode_targets

      assert target.name == "AppTests"
      assert target.selective_testing_hash == "tests-hash-a"
      assert target.selective_testing_hit == "miss"
      assert target.sources_hash == "tests-sources-hash"
      assert target.dependencies_hash == "tests-deps-hash"
      assert target.environment_hash == "tests-env-hash"
      assert target.project_settings_hash == "tests-project-settings"
      assert target.additional_hashing_inputs_hash == "tests-additional-inputs-hash"
      assert target.hashed_destinations == ["iPhone"]
      assert target.embedded_product_references_hash == ""
      assert target.foreign_build_hash == "foreign-hash"
      assert target.test_device == ""
      assert target.test_runtime == ""
    end

    test "returns command event URL with runs route when build_run_id is not provided", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "build",
            subcommand: "build",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "1.0.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          }
        )

      response = json_response(conn, :ok)

      # Flush ingestion buffers to ensure the event is available
      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert response["url"] == url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}")
    end

    test "returns command event URL with runs route when build_run_id is provided", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      build_run_id = UUIDv7.generate()

      # When a test execution reuses the build phase's build_run_id to link its
      # report back to the build.
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-tuist-cli-version", "4.203.4")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "test",
            command_arguments: ["test", "--without-building"],
            duration: 100,
            tuist_version: "4.203.4",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: true,
            client_id: "client-id",
            build_run_id: build_run_id
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.build_run_id == build_run_id
      assert response["url"] == url(~p"/#{account.name}/#{project.name}/runs/#{command_event.id}")
    end

    test "returns UUID as id", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-tuist-cli-version", "4.56.0")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "4.56.0",
            swift_version: "5.0",
            macos_version: "10.15",
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      assert %{
               "id" => id,
               "name" => "generate",
               "project_id" => project_id,
               "url" => url
             } = response

      assert Tuist.UUIDv7.valid?(id)
      assert project_id == project.id
      assert String.contains?(url, "/runs/")
    end

    test "returns id when CLI version header is missing but tuist_version is new", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            command_arguments: ["App"],
            duration: 100,
            tuist_version: "4.56.0",
            swift_version: "5.0",
            macos_version: "10.15",
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      assert %{
               "id" => id,
               "name" => "generate",
               "project_id" => project_id,
               "url" => url
             } = response

      assert is_binary(id)
      assert Tuist.UUIDv7.valid?(id)
      assert project_id == project.id
      assert String.contains?(url, "/runs/")
    end

    test "creates test run automatically when command is test and no test_run_id provided", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "test",
            command_arguments: ["test", "MyScheme"],
            duration: 5000,
            tuist_version: "4.56.0",
            swift_version: "5.9",
            macos_version: "14.0",
            is_ci: true,
            client_id: "client-id",
            status: "success"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.name == "test"
      assert command_event.test_run_id

      # Verify the test run was created
      {:ok, test_run} = Tuist.Tests.get_test(command_event.test_run_id)
      assert test_run.duration == 5000
      assert test_run.macos_version == "14.0"
      assert test_run.xcode_version == "5.9"
      assert test_run.is_ci == true
      assert test_run.project_id == project.id
      assert test_run.account_id == account.id
      assert test_run.scheme == "MyScheme"
      assert test_run.status == "success"

      assert response["test_run_url"] ==
               url(~p"/#{account.name}/#{project.name}/tests/test-runs/#{command_event.test_run_id}")
    end

    test "uses provided test_run_id when test command includes test_run_id", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # Create a test run first
      {:ok, existing_test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: account.id,
          status: "success"
        )

      # When - send test command with existing test_run_id
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "test",
            command_arguments: ["test", "MyScheme"],
            duration: 3000,
            tuist_version: "4.56.0",
            swift_version: "5.9",
            macos_version: "14.0",
            is_ci: true,
            client_id: "client-id",
            test_run_id: existing_test_run.id
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.test_run_id == existing_test_run.id

      assert response["test_run_url"] ==
               url(~p"/#{account.name}/#{project.name}/tests/test-runs/#{existing_test_run.id}")

      # It hashed no test target, so it selected nothing.
      refute_enqueued(worker: RecordRunSelectionWorker)
    end

    test "queues the selection of the test run a test command hashed test targets for", %{conn: conn, user: user} do
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      conn = Authentication.put_current_user(conn, user)
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      test_run_id = UUIDv7.generate()

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/analytics?project_id=#{account.name}/#{project.name}", %{
        name: "test",
        command_arguments: ["test", "App"],
        duration: 3000,
        tuist_version: "4.120.0",
        swift_version: "5.9",
        macos_version: "14.0",
        is_ci: true,
        client_id: "client-id",
        test_run_id: test_run_id,
        xcode_graph: %{
          name: "Graph",
          projects: [
            %{
              name: "App",
              path: ".",
              targets: [%{name: "AppTests", selective_testing_metadata: %{hash: "hash-app-tests", hit: "local"}}]
            }
          ]
        }
      })
      |> json_response(:ok)

      assert_enqueued(
        worker: RecordRunSelectionWorker,
        args: %{project_id: project.id, test_run_id: test_run_id}
      )
    end

    test "does not store or show the secrets on a reported command line", %{conn: conn, user: user} do
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)

      commands = [
        {"auth", ["auth", "login", "--email", "a@tuist.dev", "--password", "S3CRET one"], ""},
        {"sandbox", ["sandbox", "exec", "id", "--env", "NPM_TOKEN=S3CRET", "--", "curl", "-H", "S3CRET"], ""},
        {"xcodebuild", ["xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET"],
         "The command '/usr/bin/xcrun xcodebuild build -scheme App API_KEY=S3CRET' terminated with the code 65:\nS3CRET"}
      ]

      ids =
        for {name, arguments, error_message} <- commands do
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post("/api/analytics?project_id=#{account.name}/#{project.name}", %{
            name: name,
            command_arguments: arguments,
            error_message: error_message,
            status: if(error_message == "", do: "success", else: "failure"),
            duration: 100,
            tuist_version: "4.200.0",
            swift_version: "5.0",
            macos_version: "10.15",
            params: %{},
            is_ci: false,
            client_id: "client-id"
          })
          |> json_response(:ok)
          |> Map.fetch!("id")
        end

      Buffer.flush()

      stored =
        ClickHouseRepo.all(
          from(e in CommandEvents.Event,
            where: e.project_id == ^project.id,
            select: {e.command_arguments, e.error_message}
          )
        )

      assert length(stored) == 3
      refute inspect(stored) =~ "S3CRET"
      assert Enum.any?(stored, fn {arguments, _} -> arguments =~ "xcodebuild build -scheme App API_KEY=" end)

      for id <- ids do
        page = build_conn() |> get("/#{account.name}/#{project.name}/runs/#{id}") |> html_response(200)
        refute page =~ "S3CRET"
      end
    end

    test "keeps a run's plausible date and replaces any other with the time it was received", %{conn: conn, user: user} do
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      now = DateTime.utc_now(:second)

      report = fn ran_at ->
        id =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post("/api/analytics?project_id=#{account.name}/#{project.name}", %{
            name: "generate",
            command_arguments: ["generate"],
            duration: 100,
            tuist_version: "4.200.0",
            swift_version: "5.0",
            macos_version: "10.15",
            is_ci: false,
            client_id: "client-id",
            ran_at: ran_at
          })
          |> json_response(:ok)
          |> Map.fetch!("id")

        ClickHouseRepo.one!(from(e in CommandEvents.Event, where: e.id == ^id, select: e.ran_at))
      end

      for offset_in_days <- [-364, -30, 0] do
        ran_at = DateTime.add(now, offset_in_days, :day)
        stored = ran_at |> DateTime.to_iso8601() |> report.()
        assert NaiveDateTime.diff(stored, DateTime.to_naive(ran_at)) == 0
      end

      for ran_at <- [DateTime.add(now, -366, :day), DateTime.add(now, 2, :day), ~U[1970-01-01 00:00:00Z]] do
        stored = ran_at |> DateTime.to_iso8601() |> report.()
        assert NaiveDateTime.diff(stored, DateTime.to_naive(now)) in 0..60
      end
    end

    test "strips credentials from the remote URL before enqueuing the VCS comment", %{conn: conn, user: user} do
      test_pid = self()

      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn args ->
        send(test_pid, {:vcs_comment_enqueued, args})
        :ok
      end)

      conn = Authentication.put_current_user(conn, user)
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        "/api/analytics?project_id=#{account.name}/#{project.name}",
        %{
          name: "share",
          command_arguments: ["share"],
          duration: 3000,
          tuist_version: "4.56.0",
          swift_version: "5.9",
          macos_version: "14.0",
          is_ci: true,
          client_id: "client-id",
          git_ref: "refs/pull/42/merge",
          git_remote_url_origin: "https://x-access-token:fake-token@github.com/tuist/tuist.git"
        }
      )
      |> json_response(:ok)

      assert_received {:vcs_comment_enqueued, args}
      assert args.git_remote_url_origin == "https://github.com/tuist/tuist.git"
    end

    test "does not create test run when CLI version is 4.110.0 or higher", %{
      conn: conn,
      user: user
    } do
      # Given
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When - send test command with CLI version >= 4.110.0
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-tuist-cli-version", "4.110.0")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "test",
            command_arguments: ["test", "MyScheme"],
            duration: 5000,
            tuist_version: "4.110.0",
            swift_version: "5.9",
            macos_version: "14.0",
            is_ci: true,
            client_id: "client-id",
            status: "success"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      # Test run should NOT be created for CLI version >= 4.110.0
      assert command_event.test_run_id == nil
      assert response["test_run_url"] == nil
    end

    test "does not create test run for non-test commands when test_run_id not provided", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When - send generate command without test_run_id
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/analytics?project_id=#{account.name}/#{project.name}",
          %{
            name: "generate",
            command_arguments: ["generate", "App"],
            duration: 1000,
            tuist_version: "4.56.0",
            swift_version: "5.9",
            macos_version: "14.0",
            is_ci: false,
            client_id: "client-id"
          }
        )

      # Then
      response = json_response(conn, :ok)

      Buffer.flush()

      {:ok, command_event} = CommandEvents.get_command_event_by_id(response["id"])

      assert command_event.test_run_id == nil
      assert command_event.name == "generate"
    end
  end

  describe "POST /api/runs/:run_id/start" do
    test "starts multipart upload - postgres", %{conn: conn} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)
      account = project.account
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/start",
          type: "result_bundle"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "starts multipart upload for a result_bundle_object - postgres", %{conn: conn} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)
      account = project.account
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/some-id.json"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/start",
          type: "result_bundle_object",
          name: "some-id"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "starts multipart upload for a session - postgres", %{conn: conn} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)
      account = project.account
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/session.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/start",
          type: "session"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end
  end

  describe "POST /api/runs/:run_id/generate-url" do
    test "generates URL for a part of the multipart upload - postgres", %{conn: conn} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"
      part_number = 3
      upload_url = "https://url.com"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  ^account,
                                                  [expires_in: _, content_length: 100] ->
        upload_url
      end)

      project = Repo.preload(project, :account)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/generate-url",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_part: %{
            part_number: part_number,
            upload_id: upload_id,
            content_length: 100
          }
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == "https://url.com"
    end
  end

  describe "POST /api/runs/:run_id/complete" do
    test "completes a multipart upload returns a raw error", %{conn: conn} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)

      command_event =
        CommandEventsFixtures.command_event_fixture(project_id: project.id)

      upload_id = "1234"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      expect(Storage, :multipart_complete_upload, fn object_key,
                                                     ^upload_id,
                                                     [{1, "etag1"}, {2, "etag2"}, {3, "etag3"}],
                                                     ^account ->
        assert String.contains?(object_key, "#{account.name}/#{project.name}/runs/")
        assert String.ends_with?(object_key, "/result_bundle.zip")
        :ok
      end)

      project = Repo.preload(project, :account)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/complete",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_parts: %{
            parts: parts,
            upload_id: upload_id
          }
        )

      response = json_response(conn, :no_content)
      assert response == %{}
    end
  end

  describe "PUT /api/runs/:run_id/complete_artifacts_uploads" do
    test "creates test action events", %{conn: conn} do
      # Given
      project = ProjectsFixtures.project_fixture()

      command_event =
        [project_id: project.id]
        |> CommandEventsFixtures.command_event_fixture()
        |> Repo.preload(project: :account)

      xcode_graph = XcodeFixtures.xcode_graph_fixture(command_event_id: command_event.id)

      xcode_project =
        XcodeFixtures.xcode_project_fixture(
          name: "MainApp",
          path: "App",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target =
        XcodeFixtures.xcode_target_fixture(name: "AppTests", xcode_project_id: xcode_project.id)

      xcode_project_two =
        XcodeFixtures.xcode_project_fixture(
          name: "Framework1",
          path: "Framework1",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target_two =
        XcodeFixtures.xcode_target_fixture(
          name: "Framework1Tests",
          xcode_project_id: xcode_project_two.id
        )

      xcode_project_three =
        XcodeFixtures.xcode_project_fixture(
          name: "Framework2",
          path: "Framework2",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target_three =
        XcodeFixtures.xcode_target_fixture(
          name: "Framework2Tests",
          xcode_project_id: xcode_project_three.id
        )

      base_path =
        "#{command_event.project.account.name}/#{command_event.project.name}/runs/#{command_event.id}"

      invocation_record_object_key =
        "#{base_path}/invocation_record.json"

      test_plan_object_key =
        "#{base_path}/0~_nJcMfmYtL75ZA_SPkjI1RYzgbEkjbq_o2hffLy4RQuPOW81Uu0xIwZX0ntR4Tof5xv2Jwe8opnwD7IVBQ_VOQ==.json"

      stub(Storage, :object_exists?, fn object_key, _actor ->
        case object_key do
          ^invocation_record_object_key ->
            true

          ^test_plan_object_key ->
            true
        end
      end)

      stub(Storage, :get_object_as_string, fn object_key, _ ->
        case object_key do
          ^invocation_record_object_key ->
            CommandEventsFixtures.invocation_record_fixture()

          ^test_plan_object_key ->
            CommandEventsFixtures.test_plan_object_fixture()
        end
      end)

      project = Repo.preload(project, :account)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      FunWithFlags.enable(:flaky_test_detection, for_actor: project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/runs/#{command_event.id}/complete_artifacts_uploads")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "runs with older CLI versions that send modules", %{conn: conn} do
      # Given
      project = ProjectsFixtures.project_fixture()

      command_event =
        [project_id: project.id]
        |> CommandEventsFixtures.command_event_fixture()
        |> Repo.preload(project: :account)

      xcode_graph = XcodeFixtures.xcode_graph_fixture(command_event_id: command_event.id)

      xcode_project =
        XcodeFixtures.xcode_project_fixture(
          name: "MainApp",
          path: "App",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target =
        XcodeFixtures.xcode_target_fixture(name: "AppTests", xcode_project_id: xcode_project.id)

      xcode_project_two =
        XcodeFixtures.xcode_project_fixture(
          name: "Framework1",
          path: "Framework1",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target_two =
        XcodeFixtures.xcode_target_fixture(
          name: "Framework1Tests",
          xcode_project_id: xcode_project_two.id
        )

      xcode_project_three =
        XcodeFixtures.xcode_project_fixture(
          name: "Framework2",
          path: "Framework2",
          xcode_graph_id: xcode_graph.id
        )

      _xcode_target_three =
        XcodeFixtures.xcode_target_fixture(
          name: "Framework2Tests",
          xcode_project_id: xcode_project_three.id
        )

      base_path =
        "#{command_event.project.account.name}/#{command_event.project.name}/runs/#{command_event.id}"

      invocation_record_object_key =
        "#{base_path}/invocation_record.json"

      test_plan_object_key =
        "#{base_path}/0~_nJcMfmYtL75ZA_SPkjI1RYzgbEkjbq_o2hffLy4RQuPOW81Uu0xIwZX0ntR4Tof5xv2Jwe8opnwD7IVBQ_VOQ==.json"

      stub(Storage, :object_exists?, fn object_key, _actor ->
        case object_key do
          ^invocation_record_object_key ->
            true

          ^test_plan_object_key ->
            true
        end
      end)

      stub(Storage, :get_object_as_string, fn object_key, _ ->
        case object_key do
          ^invocation_record_object_key ->
            CommandEventsFixtures.invocation_record_fixture()

          ^test_plan_object_key ->
            CommandEventsFixtures.test_plan_object_fixture()
        end
      end)

      project = Repo.preload(project, :account)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      FunWithFlags.enable(:flaky_test_detection, for_actor: project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/runs/#{command_event.id}/complete_artifacts_uploads",
          modules: [
            %{
              name: "AppTests",
              project_identifier: "App/MainApp.xcodeproj",
              hash: "app-module_hash"
            },
            %{
              name: "Framework1Tests",
              project_identifier: "Framework1/Framework1.xcodeproj",
              hash: "framework1-module_hash"
            },
            %{
              name: "Framework2Tests",
              project_identifier: "Framework2/Framework2.xcodeproj",
              hash: "framework2-module_hash"
            }
          ]
        )

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "noops when test_summary is missing - postgres", %{conn: conn} do
      # Given
      project = ProjectsFixtures.project_fixture()

      command_event =
        [project_id: project.id]
        |> CommandEventsFixtures.command_event_fixture()
        |> Repo.preload(project: :account)

      stub(Storage, :object_exists?, fn _object_key, _actor -> false end)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/runs/#{command_event.id}/complete_artifacts_uploads")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/runs/:run_id/start" do
    test "returns unauthorized if authenticated subject doesn't have access to the project", %{
      conn: conn
    } do
      # Given - Create two users and their accounts
      user1 = AccountsFixtures.user_fixture(email: "user1@example.com")
      user2 = AccountsFixtures.user_fixture(email: "user2@example.com")

      account1 = Accounts.get_account_from_user(user1)

      # Create a project under user1's account
      project = ProjectsFixtures.project_fixture(account_id: account1.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # Authenticate as user2 (who doesn't have access to user1's project)
      conn = Authentication.put_current_user(conn, user2)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account1.name}/#{project.name}/runs/#{command_event.id}/start",
          type: "result_bundle"
        )

      # Then - Should return forbidden
      assert json_response(conn, :forbidden) == %{
               "message" => "user2 is not authorized to create run"
             }
    end

    test "starts multipart upload using project from URL", %{conn: conn, user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      # Authenticate with user instead of project token
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/start",
          type: "result_bundle"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "returns a storage error when the object storage rejects the upload start",
         %{conn: conn, user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:error, {:http_error, 403, %{body: "<Code>InvalidAccessKeyId</Code>"}}}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/start",
          type: "result_bundle"
        )

      # Then
      assert json_response(conn, :internal_server_error)["message"] =~ "object storage"
    end

    test "starts multipart upload for a result_bundle_object using project from URL",
         %{conn: conn, user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/some-id.json"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      # Authenticate with user instead of project token
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/start",
          type: "result_bundle_object",
          name: "some-id"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "starts multipart upload for a session using project from URL",
         %{conn: conn, user: user} do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/session.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/start",
          type: "session"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "starts multipart upload when run doesn't exist (async insertion)", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      # Use a random UUID that doesn't exist in the database
      nonexistent_run_id = UUIDv7.generate()
      upload_id = "12344"

      # The endpoint should construct the object key even without the run existing
      # It uses the UUID directly for the object key
      object_key = "#{account.name}/#{project.name}/runs/#{nonexistent_run_id}/result_bundle.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{nonexistent_run_id}/start",
          type: "result_bundle"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/runs/:run_id/generate-url" do
    test "returns unauthorized if authenticated subject doesn't have access to the project", %{
      conn: conn
    } do
      # Given - Create two users and their accounts
      user1 = AccountsFixtures.user_fixture(email: "user3@example.com")
      user2 = AccountsFixtures.user_fixture(email: "user4@example.com")

      account1 = Accounts.get_account_from_user(user1)

      # Create a project under user1's account
      project = ProjectsFixtures.project_fixture(account_id: account1.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # Authenticate as user2 (who doesn't have access to user1's project)
      conn = Authentication.put_current_user(conn, user2)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account1.name}/#{project.name}/runs/#{command_event.id}/generate-url",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_part: %{
            part_number: 1,
            upload_id: "test-upload",
            content_length: 100
          }
        )

      # Then - Should return forbidden
      assert json_response(conn, :forbidden) == %{
               "message" => "user4 is not authorized to create run"
             }
    end

    test "generates URL for a part of the multipart upload using project from URL", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"
      part_number = 3
      upload_url = "https://url.com"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  _account,
                                                  [expires_in: _, content_length: 100] ->
        upload_url
      end)

      # Authenticate with user instead of project token
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/generate-url",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_part: %{
            part_number: part_number,
            upload_id: upload_id,
            content_length: 100
          }
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == upload_url
    end

    test "generates URL for multipart upload when run doesn't exist (async insertion)", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      # Use a random UUID that doesn't exist in the database
      nonexistent_run_id = UUIDv7.generate()
      upload_id = "12344"
      part_number = 3
      upload_url = "https://url.com"

      # The endpoint should construct the object key even without the run existing
      # It uses the UUID directly for the object key
      object_key = "#{account.name}/#{project.name}/runs/#{nonexistent_run_id}/result_bundle.zip"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  ^account,
                                                  [expires_in: _, content_length: 100] ->
        upload_url
      end)

      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{nonexistent_run_id}/generate-url",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_part: %{
            part_number: part_number,
            upload_id: upload_id,
            content_length: 100
          }
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == upload_url
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/runs/:run_id/complete" do
    test "returns unauthorized if authenticated subject doesn't have access to the project", %{
      conn: conn
    } do
      # Given - Create two users and their accounts
      user1 = AccountsFixtures.user_fixture(email: "user5@example.com")
      user2 = AccountsFixtures.user_fixture(email: "user6@example.com")

      account1 = Accounts.get_account_from_user(user1)

      # Create a project under user1's account
      project = ProjectsFixtures.project_fixture(account_id: account1.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # Authenticate as user2 (who doesn't have access to user1's project)
      conn = Authentication.put_current_user(conn, user2)

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"}
      ]

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account1.name}/#{project.name}/runs/#{command_event.id}/complete",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_parts: %{
            parts: parts,
            upload_id: "test-upload"
          }
        )

      # Then - Should return forbidden
      assert json_response(conn, :forbidden) == %{
               "message" => "user6 is not authorized to create run"
             }
    end

    test "completes a multipart upload using project from URL", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "1234"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      expect(Storage, :multipart_complete_upload, fn ^object_key,
                                                     ^upload_id,
                                                     [{1, "etag1"}, {2, "etag2"}, {3, "etag3"}],
                                                     _account ->
        :ok
      end)

      # Authenticate with user instead of project token
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/complete",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_parts: %{
            parts: parts,
            upload_id: upload_id
          }
        )

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "returns a storage error when the object storage rejects the upload completion", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "1234"

      expect(Storage, :multipart_complete_upload, fn _object_key, ^upload_id, _parts, _account ->
        {:error, {:http_error, 403, %{body: "<Code>InvalidAccessKeyId</Code>"}}}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/complete",
          command_event_artifact: %{type: "result_bundle"},
          multipart_upload_parts: %{
            parts: [%{part_number: 1, etag: "etag1"}],
            upload_id: upload_id
          }
        )

      # Then
      assert json_response(conn, :internal_server_error)["message"] =~ "object storage"
    end
  end

  describe "PUT /api/projects/:account_handle/:project_handle/runs/:run_id/complete_artifacts_uploads" do
    test "returns unauthorized if authenticated subject doesn't have access to the project", %{
      conn: conn
    } do
      # Given - Create two users and their accounts
      user1 = AccountsFixtures.user_fixture(email: "user7@example.com")
      user2 = AccountsFixtures.user_fixture(email: "user8@example.com")

      account1 = Accounts.get_account_from_user(user1)

      # Create a project under user1's account
      project = ProjectsFixtures.project_fixture(account_id: account1.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # Authenticate as user2 (who doesn't have access to user1's project)
      conn = Authentication.put_current_user(conn, user2)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account1.name}/#{project.name}/runs/#{command_event.id}/complete_artifacts_uploads")

      # Then - Should return forbidden
      assert json_response(conn, :forbidden) == %{
               "message" => "user8 is not authorized to update run"
             }
    end

    test "completes artifacts uploads using project from URL", %{
      conn: conn,
      user: user
    } do
      # Given
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # Authenticate with user instead of project token
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/projects/#{account.name}/#{project.name}/runs/#{command_event.id}/complete_artifacts_uploads")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end
  end

  describe "run artifact object keys" do
    setup %{conn: conn, user: user} do
      account = Accounts.get_account_from_user(user)
      project = Repo.preload(ProjectsFixtures.project_fixture(account_id: account.id), :account)
      run_id = CommandEventsFixtures.command_event_fixture(project_id: project.id).id
      test_pid = self()

      stub(Storage, :multipart_start, fn key, _account ->
        send(test_pid, {:key, key})
        {:ok, "upload-id"}
      end)

      stub(Storage, :multipart_generate_url, fn key, _upload_id, _part_number, _account, _opts ->
        send(test_pid, {:key, key})
        "https://url.com"
      end)

      stub(Storage, :multipart_complete_upload, fn key, _upload_id, _parts, _account ->
        send(test_pid, {:key, key})
        :ok
      end)

      stub(Storage, :multipart_abort, fn key, upload_id, _account ->
        send(test_pid, {:aborted, key, upload_id})
        # The archive is stored whether or not the parts could be dropped.
        {:error, :timeout}
      end)

      upload_with_id = fn base_path, run_id, action, artifact, upload_id ->
        body =
          case action do
            "start" ->
              artifact

            "generate-url" ->
              %{command_event_artifact: artifact, multipart_upload_part: %{part_number: 1, upload_id: upload_id}}

            "complete" ->
              %{
                command_event_artifact: artifact,
                multipart_upload_parts: %{parts: [%{part_number: 1, etag: "etag1"}], upload_id: upload_id}
              }
          end

        conn =
          if base_path == "/api",
            do: Authentication.put_current_project(conn, project),
            else: Authentication.put_current_user(conn, user)

        conn
        |> put_req_header("content-type", "application/json")
        |> post("#{base_path}/runs/#{URI.encode_www_form(run_id)}/#{action}", body)
      end

      upload = fn base_path, run_id, action, artifact ->
        upload_with_id.(base_path, run_id, action, artifact, "upload-id")
      end

      project_path = "/api/projects/#{account.name}/#{project.name}"

      %{
        upload: upload,
        upload_with_id: upload_with_id,
        project: project,
        run_id: run_id,
        project_path: project_path,
        key_prefix: "#{account.name}/#{project.name}/runs"
      }
    end

    for action <- ["start", "generate-url", "complete"] do
      test "#{action} refuses a result bundle object name that is not a single key segment", %{
        upload: upload,
        run_id: run_id,
        project_path: project_path
      } do
        artifacts =
          [%{type: "result_bundle_object"}] ++
            for name <- ["../../../../victim/app/runs/1/invocation_record", "nested/id", "..", ""] do
              %{type: "result_bundle_object", name: name}
            end

        for base_path <- ["/api", project_path], artifact <- artifacts do
          conn = upload.(base_path, run_id, unquote(action), artifact)
          assert json_response(conn, :bad_request)["message"] =~ "single path segments"
        end

        refute_received {:key, _key}
      end

      test "#{action} refuses a run id that is not a single key segment", %{upload: upload, project_path: project_path} do
        for run_id <- ["../../../victim/app/runs/1", "..", <<255>>], type <- ["result_bundle", "session"] do
          conn = upload.(project_path, run_id, unquote(action), %{type: type})
          assert json_response(conn, :bad_request)["message"] =~ "single path segments"
        end

        refute_received {:key, _key}
      end

      test "#{action} accepts the object ids of a result bundle", %{
        upload: upload,
        run_id: run_id,
        project_path: project_path,
        key_prefix: key_prefix
      } do
        name = "0~vZ3-_kq8Yw=="

        for base_path <- ["/api", project_path] do
          conn = upload.(base_path, run_id, unquote(action), %{type: "result_bundle_object", name: name})
          assert conn.status in [200, 204]
          key = "#{key_prefix}/#{run_id}/#{name}.json"
          assert_received {:key, ^key}
        end
      end
    end

    for action <- ["generate-url", "complete"], stored <- [true, false] do
      test "#{action} refuses an empty upload id when the archive is #{if stored, do: "stored", else: "missing"}", %{
        upload_with_id: upload_with_id,
        run_id: run_id,
        project_path: project_path
      } do
        stub(Storage, :object_exists?, fn _key, _account -> unquote(stored) end)

        for base_path <- ["/api", project_path], upload_id <- ["", " "] do
          conn = upload_with_id.(base_path, run_id, unquote(action), %{type: "session"}, upload_id)
          assert json_response(conn, :bad_request)["message"] =~ "upload id"
        end

        refute_received {:key, _key}
        refute_received {:aborted, _key, _upload_id}
      end
    end

    for {type, file} <- [
          {"result_bundle", "result_bundle.zip"},
          {"stress_result_bundle", "stress_result_bundle.zip"},
          {"session", "session.zip"}
        ] do
      # CLIs older than 4.179.2 start over when the answer to a completion was lost, so
      # the client has to see the same answers as the first time.
      test "uploading a stored #{type} again succeeds and leaves it as it is", %{
        upload: upload,
        project: project,
        run_id: run_id,
        project_path: project_path,
        key_prefix: key_prefix
      } do
        other_run_id = CommandEventsFixtures.command_event_fixture(project_id: project.id).id
        # `tuist test` uploads the bundle and then the session under one run.
        other_type = if unquote(type) == "session", do: "result_bundle", else: "session"
        stored_key = "#{key_prefix}/#{run_id}/#{unquote(file)}"
        stub(Storage, :object_exists?, fn key, _account -> key == stored_key end)

        for base_path <- ["/api", project_path] do
          # Every request of an upload uses the same key, since S3 ties the upload to it.
          for action <- ["start", "generate-url"] do
            assert json_response(upload.(base_path, run_id, action, %{type: unquote(type)}), :ok)
            assert_received {:key, ^stored_key}
          end

          assert response(upload.(base_path, run_id, "complete", %{type: unquote(type)}), :no_content)
          assert_received {:aborted, ^stored_key, "upload-id"}
          refute_received {:key, _key}

          for {run_id, type, file} <- [
                {other_run_id, unquote(type), unquote(file)},
                {run_id, other_type, "#{other_type}.zip"}
              ] do
            assert response(upload.(base_path, run_id, "complete", %{type: type}), :no_content)
            key = "#{key_prefix}/#{run_id}/#{file}"
            assert_received {:key, ^key}
            refute_received {:aborted, _key, _upload_id}
          end
        end
      end

      test "Azure part URLs can't write a stored #{type}", %{
        upload: upload,
        run_id: run_id,
        project_path: project_path,
        key_prefix: key_prefix
      } do
        stub(Environment, :object_storage_provider, fn -> :azure_blob end)
        key = "#{key_prefix}/#{run_id}/#{unquote(file)}"

        assert json_response(upload.(project_path, run_id, "generate-url", %{type: unquote(type)}), :ok)
        assert_received {:key, ^key}

        stub(Storage, :object_exists?, fn checked_key, _account -> checked_key == key end)
        assert json_response(upload.(project_path, run_id, "generate-url", %{type: unquote(type)}), :ok)
        discarded_key = "#{key_prefix}/#{run_id}/discarded/#{unquote(file)}"
        assert_received {:key, ^discarded_key}
      end
    end
  end

  describe "Backward compatibility" do
    test "old routes still work with project-scoped authentication", %{conn: conn} do
      # Given
      project = Repo.preload(ProjectsFixtures.project_fixture(), :account)
      account = project.account
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
      upload_id = "12344"

      object_key =
        "#{account.name}/#{project.name}/runs/#{command_event.id}/result_bundle.zip"

      expect(Storage, :multipart_start, fn ^object_key, _account ->
        {:ok, upload_id}
      end)

      # Using project authentication (old way)
      conn = Authentication.put_current_project(conn, project)
      conn = assign(conn, :selected_project, project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/runs/#{command_event.id}/start",
          type: "result_bundle"
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end
  end
end
