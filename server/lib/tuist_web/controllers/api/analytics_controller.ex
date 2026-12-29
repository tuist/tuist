defmodule TuistWeb.API.AnalyticsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.CommandEvents
  alias Tuist.IdempotentRequests
  alias Tuist.Kura.Origins
  alias Tuist.Kura.Regions
  alias Tuist.ReportDate
  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.RunSelections
  alias Tuist.VCS
  alias Tuist.VCS.RemoteURL
  alias Tuist.Xcode
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadPart
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadParts
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadUrl
  alias TuistWeb.API.Schemas.ArtifactUploadId
  alias TuistWeb.API.Schemas.CommandEvent
  alias TuistWeb.API.Schemas.CommandEventArtifact
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.StorageError
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Headers
  alias TuistWeb.Plugs.LoaderPlug
  alias TuistWeb.RemoteIp

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.ReportActorPlug when action == :create)

  # We don't want to try and load the run when generating the mulitpart URL as the run might not exist, yet, at this point
  plug(
    LoaderPlug,
    [:project, :account]
    when action in [
           :multipart_start_project,
           :multipart_generate_url_project,
           :multipart_complete_project,
           :complete_artifacts_uploads_project
         ]
  )

  plug(
    LoaderPlug
    when action not in [
           :multipart_start_project,
           :multipart_generate_url_project,
           :multipart_complete_project,
           :complete_artifacts_uploads_project
         ]
  )

  plug(TuistWeb.API.Authorization.AuthorizationPlug, :run)
  plug :bad_request_when_project_authenticated_from_non_ci_environment when action in [:create]

  plug :validate_object_key_components
       when action in [
              :multipart_start,
              :multipart_generate_url,
              :multipart_complete,
              :multipart_start_project,
              :multipart_generate_url_project,
              :multipart_complete_project
            ]

  plug :validate_upload_id
       when action in [
              :multipart_generate_url,
              :multipart_complete,
              :multipart_generate_url_project,
              :multipart_complete_project
            ]

  tags ["Analytics"]

  operation(:create,
    summary: "Create a a new command analytics event",
    operation_id: "createCommandEvent",
    parameters: [
      "x-tuist-actor-id": TuistWeb.API.Schemas.ReportActor.header(),
      project_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The project id."
      ]
    ],
    request_body:
      {"Run params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           name: %Schema{
             type: :string,
             description: "The name of the command."
           },
           subcommand: %Schema{
             type: :string,
             description: "The subcommand of the command."
           },
           command_arguments: %Schema{
             type: :array,
             description: "The arguments of the command.",
             items: %Schema{
               type: :string
             }
           },
           client_id: %Schema{
             type: :string,
             description: "The client id of the command."
           },
           duration: %Schema{
             type: :integer,
             description: "The duration of the command."
           },
           tuist_version: %Schema{
             type: :string,
             description: "The version of Tuist that ran the command."
           },
           swift_version: %Schema{
             type: :string,
             description: "The version of Swift that ran the command."
           },
           macos_version: %Schema{
             type: :string,
             description: "The version of macOS that ran the command."
           },
           ran_at: %Schema{
             type: :string,
             format: :string,
             description: "The date for when the command was run."
           },
           params: %Schema{
             deprecated: true,
             type: :object,
             description: "Extra parameters.",
             properties: %{
               cacheable_targets: %Schema{
                 type: :array,
                 description: "A list of cacheable targets.",
                 items: %Schema{
                   type: :string
                 }
               },
               local_cache_target_hits: %Schema{
                 type: :array,
                 description: "A list of local cache target hits.",
                 items: %Schema{
                   type: :string
                 }
               },
               remote_cache_target_hits: %Schema{
                 type: :array,
                 description: "A list of remote cache target hits.",
                 items: %Schema{
                   type: :string
                 }
               },
               test_targets: %Schema{
                 type: :array,
                 description: "The list of targets that were tested.",
                 items: %Schema{
                   type: :string
                 }
               },
               local_test_target_hits: %Schema{
                 type: :array,
                 description: "A list of local targets whose tests were skipped.",
                 items: %Schema{
                   type: :string
                 }
               },
               remote_test_target_hits: %Schema{
                 type: :array,
                 description: "A list of remote targets whose tests were skipped.",
                 items: %Schema{
                   type: :string
                 }
               }
             }
           },
           is_ci: %Schema{
             type: :boolean,
             description: "Whether the command was run in a CI environment."
           },
           status: %Schema{
             type: :string,
             description: "The status of the command.",
             enum: ["success", "failure"]
           },
           error_message: %Schema{
             type: :string,
             description: "The error message of the command."
           },
           git_commit_sha: %Schema{
             type: :string,
             description: "The commit SHA."
           },
           git_ref: %Schema{
             type: :string,
             description:
               "The git ref. When on CI, the value can be equal to remote reference such as `refs/pull/1234/merge`."
           },
           git_remote_url_origin: %Schema{
             type: :string,
             description: "The git remote URL origin."
           },
           git_branch: %Schema{
             type: :string,
             description: "The git branch."
           },
           cache_endpoint: %Schema{
             type: :string,
             description: "The cache endpoint URL used for this command (regional module cache)."
           },
           module_cache_outputs: %Schema{
             type: :array,
             description:
               "Per-artifact module (binary) cache transfer operations performed during the command, used for module cache network analytics.",
             items: %Schema{
               type: :object,
               required: [:operation, :name, :hash, :size, :compressed_size, :duration],
               properties: %{
                 operation: %Schema{
                   type: :string,
                   enum: ["download", "upload"],
                   description: "Whether the artifact was downloaded from or uploaded to the remote module cache."
                 },
                 name: %Schema{
                   type: :string,
                   description: "Name of the target the artifact belongs to."
                 },
                 hash: %Schema{
                   type: :string,
                   description: "Content hash of the cached artifact."
                 },
                 size: %Schema{
                   type: :integer,
                   description: "Size of the artifact on disk, in bytes."
                 },
                 compressed_size: %Schema{
                   type: :integer,
                   description: "Number of bytes transferred over the wire (compressed payload)."
                 },
                 duration: %Schema{
                   type: :integer,
                   description: "Duration of this single transfer operation, in milliseconds."
                 }
               }
             }
           },
           preview_id: %Schema{
             type: :string,
             description: "The preview identifier."
           },
           build_run_id: %Schema{
             type: :string,
             description: "The build run identifier."
           },
           test_run_id: %Schema{
             type: :string,
             description: "The test run identifier."
           },
           id: %Schema{
             type: :string,
             description:
               "Optional client-provided UUID for the command event. `tuist generate` sets this so a later local Xcode build can reference the generation's graph by command event id; when omitted the server assigns one."
           },
           xcode_graph: %Schema{
             type: :object,
             description: "The schema for the Xcode graph.",
             required: [:name, :projects],
             properties: %{
               name: %Schema{
                 type: :string,
                 description: "Name of the Xcode graph"
               },
               binary_build_duration: %Schema{
                 type: :integer,
                 description:
                   "The estimated time in milliseconds that would take to build the part of the graph that has been replaced as binaries."
               },
               projects: %Schema{
                 type: :array,
                 description: "Projects present in an Xcode graph",
                 items: %Schema{
                   required: [:name, :path, :targets],
                   properties: %{
                     name: %Schema{
                       type: :string,
                       description: "Name of the project"
                     },
                     path: %Schema{
                       type: :string,
                       description: "Path of the project"
                     },
                     targets: %Schema{
                       type: :array,
                       description: "Targets present in a project",
                       items: %Schema{
                         type: :object,
                         required: [:name],
                         properties: %{
                           name: %Schema{
                             type: :string,
                             description: "Name of the target"
                           },
                           product: %Schema{
                             type: :string,
                             description: "Product type of the target",
                             enum: [
                               "app",
                               "static_library",
                               "dynamic_library",
                               "framework",
                               "static_framework",
                               "unit_tests",
                               "ui_tests",
                               "bundle",
                               "command_line_tool",
                               "app_extension",
                               "watch_2_app",
                               "watch_2_extension",
                               "tv_top_shelf_extension",
                               "messages_extension",
                               "sticker_pack_extension",
                               "app_clip",
                               "xpc",
                               "system_extension",
                               "extension_kit_extension",
                               "macro"
                             ]
                           },
                           bundle_id: %Schema{
                             type: :string,
                             description: "Bundle ID of the target"
                           },
                           product_name: %Schema{
                             type: :string,
                             description: "Product name of the target"
                           },
                           destinations: %Schema{
                             type: :array,
                             description: "Destinations for the target",
                             items: %Schema{
                               type: :string,
                               enum: [
                                 "iphone",
                                 "ipad",
                                 "mac",
                                 "mac_with_ipad_design",
                                 "mac_catalyst",
                                 "apple_watch",
                                 "apple_tv",
                                 "apple_vision",
                                 "apple_vision_with_ipad_design"
                               ]
                             }
                           },
                           dependencies: %Schema{
                             type: :array,
                             description:
                               "Names of the targets this target directly depends on (dependency-graph edges). Used to compute downstream blast radius.",
                             items: %Schema{type: :string}
                           },
                           binary_cache_metadata: %Schema{
                             type: :object,
                             description: "Binary cache metadata",
                             required: [:hash, :hit],
                             properties: %{
                               hash: %Schema{
                                 type: :string,
                                 description: "Hash of the target"
                               },
                               hit: %Schema{
                                 type: :string,
                                 description: "The binary cache hit status",
                                 enum: ["miss", "local", "remote"]
                               },
                               build_duration: %Schema{
                                 type: :integer,
                                 description: "The compilation time of a binary in milliseconds."
                               },
                               instrumented: %Schema{
                                 type: :boolean,
                                 description:
                                   "Whether the binary taken from the cache carries coverage counters, so a run collecting coverage measures its code. Omitted for a miss."
                               },
                               subhashes: %Schema{
                                 type: :object,
                                 description: "Individual component hashes that make up the final hash",
                                 properties: %{
                                   destinations: %Schema{
                                     type: :array,
                                     items: %Schema{type: :string},
                                     description:
                                       "Sorted raw destinations used to compute this hash. Omitted when unavailable."
                                   },
                                   embedded_product_references: %Schema{
                                     type: :string,
                                     description:
                                       "Embedded product references hash. Empty means none; omitted means unavailable."
                                   },
                                   foreign_build: %Schema{
                                     type: :string,
                                     description: "Foreign build hash. Empty means none; omitted means unavailable."
                                   },
                                   test_device: %Schema{
                                     type: :string,
                                     description: "UI test device name. Empty means none; omitted means unavailable."
                                   },
                                   test_runtime: %Schema{
                                     type: :string,
                                     description:
                                       "UI test runtime identifier. Empty means none; omitted means unavailable."
                                   },
                                   sources: %Schema{type: :string, description: "Sources hash"},
                                   resources: %Schema{type: :string, description: "Resources hash"},
                                   copy_files: %Schema{type: :string, description: "Copy files hash"},
                                   core_data_models: %Schema{type: :string, description: "Core data models hash"},
                                   target_scripts: %Schema{type: :string, description: "Target scripts hash"},
                                   environment: %Schema{type: :string, description: "Environment hash"},
                                   headers: %Schema{type: :string, description: "Headers hash"},
                                   deployment_target: %Schema{type: :string, description: "Deployment target hash"},
                                   info_plist: %Schema{type: :string, description: "Info.plist hash"},
                                   entitlements: %Schema{type: :string, description: "Entitlements hash"},
                                   dependencies: %Schema{type: :string, description: "Dependencies hash"},
                                   project_settings: %Schema{type: :string, description: "Project settings hash"},
                                   target_settings: %Schema{type: :string, description: "Target settings hash"},
                                   buildable_folders: %Schema{type: :string, description: "Buildable folders hash"},
                                   additional_hashing_inputs: %Schema{
                                     type: :string,
                                     description: "Additional hashing inputs hash"
                                   },
                                   additional_strings: %Schema{
                                     type: :array,
                                     description: "Additional strings used in the hash",
                                     items: %Schema{type: :string}
                                   },
                                   external: %Schema{type: :string, description: "External project hash"}
                                 }
                               }
                             }
                           },
                           selective_testing_metadata: %Schema{
                             type: :object,
                             description: "Selective testing metadata",
                             required: [:hash, :hit],
                             properties: %{
                               hash: %Schema{
                                 type: :string,
                                 description: "Hash of the target"
                               },
                               hit: %Schema{
                                 type: :string,
                                 description: "The selective testing hit status",
                                 enum: ["miss", "local", "remote"]
                               },
                               subhashes: %Schema{
                                 type: :object,
                                 description: "Individual component hashes that make up the final hash",
                                 properties: %{
                                   destinations: %Schema{
                                     type: :array,
                                     items: %Schema{type: :string},
                                     description:
                                       "Sorted raw destinations used to compute this hash. Omitted when unavailable."
                                   },
                                   embedded_product_references: %Schema{
                                     type: :string,
                                     description:
                                       "Embedded product references hash. Empty means none; omitted means unavailable."
                                   },
                                   foreign_build: %Schema{
                                     type: :string,
                                     description: "Foreign build hash. Empty means none; omitted means unavailable."
                                   },
                                   test_device: %Schema{
                                     type: :string,
                                     description: "UI test device name. Empty means none; omitted means unavailable."
                                   },
                                   test_runtime: %Schema{
                                     type: :string,
                                     description:
                                       "UI test runtime identifier. Empty means none; omitted means unavailable."
                                   },
                                   sources: %Schema{type: :string, description: "Sources hash"},
                                   resources: %Schema{type: :string, description: "Resources hash"},
                                   copy_files: %Schema{type: :string, description: "Copy files hash"},
                                   core_data_models: %Schema{type: :string, description: "Core data models hash"},
                                   target_scripts: %Schema{type: :string, description: "Target scripts hash"},
                                   environment: %Schema{type: :string, description: "Environment hash"},
                                   headers: %Schema{type: :string, description: "Headers hash"},
                                   deployment_target: %Schema{type: :string, description: "Deployment target hash"},
                                   info_plist: %Schema{type: :string, description: "Info.plist hash"},
                                   entitlements: %Schema{type: :string, description: "Entitlements hash"},
                                   dependencies: %Schema{type: :string, description: "Dependencies hash"},
                                   project_settings: %Schema{type: :string, description: "Project settings hash"},
                                   target_settings: %Schema{type: :string, description: "Target settings hash"},
                                   buildable_folders: %Schema{type: :string, description: "Buildable folders hash"},
                                   additional_hashing_inputs: %Schema{
                                     type: :string,
                                     description: "Additional hashing inputs hash"
                                   },
                                   additional_strings: %Schema{
                                     type: :array,
                                     description: "Additional strings used in the hash",
                                     items: %Schema{type: :string}
                                   },
                                   external: %Schema{type: :string, description: "External project hash"}
                                 }
                               }
                             }
                           }
                         }
                       }
                     }
                   }
                 }
               }
             }
           }
         },
         required: [
           :name,
           :duration,
           :tuist_version,
           :swift_version,
           :macos_version,
           :is_ci,
           :client_id
         ]
       }},
    responses: %{
      ok: {"The run was created", "application/json", CommandEvent},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"You don't have permission to create runs for the project.", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  # A client retries a run whose response it lost. Command events and their graph,
  # module cache outputs and cache-origin counts go to tables that don't
  # deduplicate, so a request carrying an id claims it first and a retry gets the
  # first request's response back without writing anything. The response is
  # recorded as soon as the command event is written, with `followed_up: false`,
  # so a retry after a later write failed replays it instead of writing the
  # command event again. Such a replay queues the pull request comment, which
  # deduplicates, then marks the claim followed up; the event's other rows stay
  # as written.
  def create(%{body_params: body_params, assigns: %{selected_project: selected_project}} = conn, _params) do
    request_id = Map.get(body_params, :id)

    case IdempotentRequests.run("command_event", selected_project.id, request_id, fn record ->
           with :ok <- reserve_id(request_id, selected_project) do
             response = create_command_event(conn, body_params, selected_project, record)
             {:ok, %{body: response, followed_up: true}}
           end
         end) do
      {:ok, %{body: response}} ->
        conn
        |> put_status(:ok)
        |> json(response)

      {:replayed, creation} ->
        conn
        |> put_status(:ok)
        |> json(replay_command_event(body_params, selected_project, request_id, creation))

      {:error, :in_progress} ->
        conn
        |> put_status(:service_unavailable)
        |> put_resp_header("retry-after", "1")
        |> json(%{message: "A run with this id is still being created; retry this request"})

      {:error, :id_conflict} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The request parameters are invalid"})
    end
  end

  # The lookup misses a run another project just reported, until its buffer
  # flushes, and accepts any id when ClickHouse can't be read.
  defp reserve_id(request_id, selected_project) do
    if CommandEvents.id_of_another_project?(request_id, selected_project.id) do
      {:error, :id_conflict}
    else
      IdempotentRequests.reserve("command_event", selected_project.id, request_id)
    end
  end

  defp replay_command_event(body_params, selected_project, request_id, %{body: response, followed_up: false} = creation) do
    enqueue_vcs_comment(body_params, selected_project)

    IdempotentRequests.update_result("command_event", selected_project.id, request_id, %{
      creation
      | followed_up: true
    })

    response
  end

  defp replay_command_event(_body_params, _selected_project, _request_id, %{body: response}), do: response

  # Claims recorded before `followed_up` was tracked hold the response itself.
  defp replay_command_event(_body_params, _selected_project, _request_id, response), do: response

  defp enqueue_vcs_comment(body_params, selected_project) do
    if Enum.member?(["test", "share", "bundle"], body_params.name) do
      VCS.enqueue_vcs_pull_request_comment(%{
        git_commit_sha: Map.get(body_params, :git_commit_sha),
        git_ref: Map.get(body_params, :git_ref),
        git_remote_url_origin: body_params |> Map.get(:git_remote_url_origin) |> RemoteURL.strip_credentials(),
        project_id: selected_project.id
      })
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp create_command_event(conn, body_params, selected_project, record) do
    user_id =
      case Authentication.attributed_user(conn) do
        nil -> nil
        user -> user.id
      end

    git_commit_sha = Map.get(body_params, :git_commit_sha)
    git_ref = Map.get(body_params, :git_ref)
    git_remote_url_origin = body_params |> Map.get(:git_remote_url_origin) |> RemoteURL.strip_credentials()
    preview_id = Map.get(body_params, :preview_id)
    build_run_id = Map.get(body_params, :build_run_id)
    test_run_id = Map.get(body_params, :test_run_id)
    command_event_id = Map.get(body_params, :id)

    # For older versions of CLIs that don't inspect the .xcresult, yet, we want to create a test run from the command event, so these runs show up in the "Test Runs" page.
    cli_version = Headers.get_cli_version(conn)

    should_create_test_run =
      is_nil(cli_version) or Version.compare(cli_version, Version.parse!("4.110.0")) == :lt

    test_run_id =
      if body_params.name == "test" and is_nil(test_run_id) and should_create_test_run do
        case create_test_run_from_command_event(body_params, selected_project, Tuist.ReportActor.attributes(conn)) do
          {:ok, test_run} -> test_run.id
          {:error, _} -> nil
        end
      else
        test_run_id
      end

    cache_metadata = cache_metadata(body_params)
    selective_testing_metadata = selective_testing_metadata(body_params)

    command_event =
      %{
        id: command_event_id,
        name: body_params.name,
        subcommand: Map.get(body_params, :subcommand, nil),
        command_arguments: body_params.command_arguments,
        duration: body_params.duration,
        tuist_version: body_params.tuist_version,
        swift_version: body_params.swift_version,
        macos_version: body_params.macos_version,
        cacheable_targets: cache_metadata.cacheable_targets,
        local_cache_target_hits: cache_metadata.local_cache_target_hits,
        remote_cache_target_hits: cache_metadata.remote_cache_target_hits,
        test_targets: selective_testing_metadata.test_targets,
        local_test_target_hits: selective_testing_metadata.local_test_target_hits,
        remote_test_target_hits: selective_testing_metadata.remote_test_target_hits,
        is_ci: body_params.is_ci,
        user_id: user_id,
        client_id: body_params.client_id,
        project_id: selected_project.id,
        status: Map.get(body_params, :status),
        error_message: Map.get(body_params, :error_message),
        preview_id: preview_id,
        git_commit_sha: git_commit_sha,
        git_ref: git_ref,
        git_remote_url_origin: git_remote_url_origin,
        git_branch: Map.get(body_params, :git_branch),
        cache_endpoint: Map.get(body_params, :cache_endpoint, ""),
        ran_at: date(body_params),
        build_run_id: build_run_id,
        test_run_id: test_run_id
      }
      |> Map.merge(Tuist.ReportActor.attributes(conn))
      |> CommandEvents.create_command_event()
      |> case do
        {:ok, command_event} ->
          command_event

        {:error, :not_found} ->
          raise NotFoundError,
                dgettext("dashboard", "The project %{project_slug} was not found.", %{
                  project_slug: "#{selected_project.account.name}/#{selected_project.name}"
                })
      end

    # Always the run page, never the build run's. A `build_run_id` on a command
    # event says the run relates to that build, not that it produced it: every
    # `test --without-building` shard reuses the build phase's id to link its
    # report back. Resolving to the build run therefore sent sharded test
    # executions to the build's page as their own run report. The build run and
    # test run have their own URLs, carried separately.
    url = url(~p"/#{selected_project.account.name}/#{selected_project.name}/runs/#{command_event.id}")

    test_run_url =
      if is_nil(test_run_id) do
        nil
      else
        url(~p"/#{selected_project.account.name}/#{selected_project.name}/tests/test-runs/#{test_run_id}")
      end

    response = %{
      id: command_event.id,
      actor: command_event |> Tuist.ReportActor.preload() |> Tuist.ReportActor.actor(),
      project_id: command_event.project_id,
      name: command_event.name,
      url: url,
      test_run_url: test_run_url
    }

    :ok = record.(%{body: response, followed_up: false})

    # Where the account's cache traffic comes from, counted once per run that
    # used the cache. This is the unit placement thresholds are expressed in:
    # endpoint resolutions are cached by the client for an hour and refreshed
    # by an idle launch agent, so counting those would let both biases move
    # servers.
    #
    # A run whose cache traffic went to a private runner cache is not counted:
    # its origin is the runner site's egress, and no public region served it,
    # so counting it would pull the account's public regions toward the
    # runners rather than toward anyone using them.
    if cache_run?(cache_metadata, body_params) and
         not Regions.private_endpoint?(Map.get(body_params, :cache_endpoint)) do
      Origins.record_run(selected_project.account_id, RemoteIp.attributed_origin(conn))
    end

    xcode_graph = Map.get(body_params, :xcode_graph)

    if not is_nil(xcode_graph) do
      {:ok, stored_graph} = Xcode.create_xcode_graph(%{command_event: command_event, xcode_graph: xcode_graph})
      Coverage.refold_after_selective_testing(command_event, xcode_graph, stored_graph)
    end

    if not is_nil(test_run_id) and selective_testing_metadata.test_targets != [] do
      RunSelections.enqueue(selected_project.id, test_run_id)
    end

    module_cache_outputs = Map.get(body_params, :module_cache_outputs, [])

    if module_cache_outputs != [] do
      CommandEvents.create_module_cache_outputs(command_event, module_cache_outputs)
    end

    enqueue_vcs_comment(body_params, selected_project)

    response
  end

  # Cacheable targets or a resolved endpoint both put the cache in the run's
  # path. A run with neither says nothing about where cache traffic wants to be
  # served, so it does not vote.
  defp cache_run?(cache_metadata, body_params) do
    cache_metadata.cacheable_targets != [] or Map.get(body_params, :cache_endpoint, "") != ""
  end

  defp cache_metadata(params) do
    xcode_graph = Map.get(params, :xcode_graph)

    if is_nil(xcode_graph) do
      params = Map.get(params, :params, %{})

      %{
        cacheable_targets: Map.get(params, :cacheable_targets, []),
        local_cache_target_hits: Map.get(params, :local_cache_target_hits, []),
        remote_cache_target_hits: Map.get(params, :remote_cache_target_hits, [])
      }
    else
      targets = Enum.flat_map(xcode_graph.projects, & &1["targets"])

      %{
        cacheable_targets:
          targets
          |> Enum.filter(&(not is_nil(&1["binary_cache_metadata"]["hash"])))
          |> Enum.map(& &1["name"]),
        local_cache_target_hits:
          targets
          |> Enum.filter(&(&1["binary_cache_metadata"]["hit"] == "local"))
          |> Enum.map(& &1["name"]),
        remote_cache_target_hits:
          targets
          |> Enum.filter(&(&1["binary_cache_metadata"]["hit"] == "remote"))
          |> Enum.map(& &1["name"])
      }
    end
  end

  defp selective_testing_metadata(params) do
    xcode_graph = Map.get(params, :xcode_graph)

    if is_nil(xcode_graph) do
      params = Map.get(params, :params, %{})

      %{
        test_targets: Map.get(params, :test_targets, []),
        local_test_target_hits: Map.get(params, :local_test_target_hits, []),
        remote_test_target_hits: Map.get(params, :remote_test_target_hits, [])
      }
    else
      targets = Enum.flat_map(xcode_graph.projects, & &1["targets"])

      %{
        test_targets:
          targets
          |> Enum.filter(&(not is_nil(&1["selective_testing_metadata"]["hash"])))
          |> Enum.map(& &1["name"]),
        local_test_target_hits:
          targets
          |> Enum.filter(&(&1["selective_testing_metadata"]["hit"] == "local"))
          |> Enum.map(& &1["name"]),
        remote_test_target_hits:
          targets
          |> Enum.filter(&(&1["selective_testing_metadata"]["hit"] == "remote"))
          |> Enum.map(& &1["name"])
      }
    end
  end

  defp create_test_run_from_command_event(body_params, project, actor) do
    scheme = extract_scheme_from_command_arguments(Map.get(body_params, :command_arguments, []))

    attrs = %{
      id: UUIDv7.generate(),
      duration: body_params.duration,
      macos_version: body_params.macos_version,
      xcode_version: body_params.swift_version,
      is_ci: body_params.is_ci,
      model_identifier: "",
      scheme: scheme,
      project_id: project.id,
      account_id: project.account_id,
      status: Map.get(body_params, :status),
      git_branch: Map.get(body_params, :git_branch),
      git_commit_sha: Map.get(body_params, :git_commit_sha),
      git_ref: Map.get(body_params, :git_ref),
      ran_at: date(body_params),
      test_modules: [],
      test_cases: []
    }

    Tests.create_test(Map.merge(attrs, actor))
  end

  defp extract_scheme_from_command_arguments([_test_command, scheme_or_flag | _rest]) when is_binary(scheme_or_flag) do
    if String.starts_with?(scheme_or_flag, "-") do
      nil
    else
      scheme_or_flag
    end
  end

  defp extract_scheme_from_command_arguments(_), do: nil

  operation(:multipart_start,
    summary: "It initiates a multipart upload for a run artifact",
    description:
      "The endpoint returns an upload ID that can be used to generate URLs for the individual parts and complete the upload.",
    deprecated: true,
    operation_id: "startAnalyticsArtifactMultipartUpload",
    parameters: [
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run UUID."
      ]
    ],
    request_body: {"Artifact to upload", "application/json", CommandEventArtifact},
    responses: %{
      ok: {"The upload has been started", "application/json", ArtifactUploadId},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The run doesn't exist", "application/json", Error}
    }
  )

  defp date(body_params) do
    with date_string when is_binary(date_string) <- Map.get(body_params, :ran_at),
         {:ok, date, _offset} <- DateTime.from_iso8601(date_string) do
      ReportDate.limit(date)
    else
      _ -> DateTime.utc_now()
    end
  end

  def multipart_start(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{"run_id" => run_id},
          body_params: %{type: type} = command_event_artifact
        } = conn,
        _params
      ) do
    with {:ok, object_key} <-
           get_object_key(%{type: type, run_id: run_id, name: command_event_artifact.name}, conn) do
      case Storage.multipart_start(object_key, selected_project.account) do
        {:ok, upload_id} ->
          json(conn, %{status: "success", data: %{upload_id: upload_id}})

        {:error, _reason} ->
          StorageError.render(conn)
      end
    end
  end

  operation(:multipart_generate_url,
    summary: "It generates a signed URL for uploading a part.",
    description:
      "Given an upload ID and a part number, this endpoint returns a signed URL that can be used to upload a part of a multipart upload. The URL is short-lived and expires in 120 seconds.",
    deprecated: true,
    operation_id: "generateAnalyticsArtifactMultipartUploadURL",
    parameters: [
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Artifact to generate a signed URL for", "application/json",
       %Schema{
         type: :object,
         properties: %{
           command_event_artifact: CommandEventArtifact,
           multipart_upload_part: ArtifactMultipartUploadPart
         },
         required: [:command_event_artifact, :multipart_upload_part]
       }},
    responses: %{
      ok: {"The URL has been generated", "application/json", ArtifactMultipartUploadUrl},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error}
    }
  )

  def multipart_generate_url(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{"run_id" => run_id},
          body_params: %{
            command_event_artifact: %{type: type} = command_event_artifact,
            multipart_upload_part: %{part_number: part_number, upload_id: upload_id} = multipart_upload_part
          }
        } = conn,
        _params
      ) do
    with {:ok, object_key} <-
           get_object_key(%{type: type, run_id: run_id, name: command_event_artifact.name}, conn) do
      object_key = part_object_key(type, object_key, selected_project.account)
      expires_in = 120
      content_length = Map.get(multipart_upload_part, :content_length)

      url =
        Storage.multipart_generate_url(
          object_key,
          upload_id,
          part_number,
          selected_project.account,
          expires_in: expires_in,
          content_length: content_length
        )

      json(conn, %{status: "success", data: %{url: url}})
    end
  end

  operation(:multipart_complete,
    summary: "It completes a multi-part upload.",
    description: "Given the upload ID and all the parts with their ETags, this endpoint completes the multipart upload.",
    deprecated: true,
    operation_id: "completeAnalyticsArtifactMultipartUpload",
    parameters: [
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Run artifact multipart upload completion", "application/json",
       %Schema{
         type: :object,
         properties: %{
           command_event_artifact: CommandEventArtifact,
           multipart_upload_parts: ArtifactMultipartUploadParts
         },
         required: [:command_event_artifact, :multipart_upload_parts]
       }},
    responses: %{
      no_content: "The upload has been completed",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      internal_server_error: {"An internal server error occurred", "application/json", Error}
    }
  )

  def multipart_complete(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{"run_id" => run_id},
          body_params: %{
            command_event_artifact: %{type: type} = command_event_artifact,
            multipart_upload_parts: %ArtifactMultipartUploadParts{parts: parts, upload_id: upload_id}
          }
        } = conn,
        _params
      ) do
    with {:ok, object_key} <-
           get_object_key(%{type: type, run_id: run_id, name: command_event_artifact.name}, conn) do
      parts = Enum.map(parts, fn %{part_number: part_number, etag: etag} -> {part_number, etag} end)

      result =
        if stored_archive?(type, object_key, selected_project.account) do
          Storage.multipart_abort(object_key, upload_id, selected_project.account)
          :ok
        else
          Storage.multipart_complete_upload(object_key, upload_id, parts, selected_project.account)
        end

      case result do
        :ok ->
          conn
          |> put_status(:no_content)
          |> json(%{})

        {:error, _reason} ->
          StorageError.render(conn)
      end
    end
  end

  operation(:complete_artifacts_uploads,
    summary: "Completes artifacts uploads for a given run",
    description:
      "Given a run, it marks all artifact uploads as finished and does extra processing of a given command run, such as test flakiness detection.",
    deprecated: true,
    operation_id: "completeAnalyticsArtifactsUploads",
    parameters: [
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Extra metadata for the post-processing of a run.", "application/json",
       %Schema{
         deprecated: true,
         type: :object,
         properties: %{},
         required: []
       }},
    responses: %{
      no_content: "The run artifact uploads were successfully finished",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The run doesn't exist", "application/json", Error}
    }
  )

  def complete_artifacts_uploads(conn, _params) do
    conn
    |> put_status(:no_content)
    |> json(%{})
  end

  operation(:multipart_start_project,
    summary: "It initiates a multipart upload for a run artifact",
    description:
      "The endpoint returns an upload ID that can be used to generate URLs for the individual parts and complete the upload.",
    operation_id: "startAnalyticsArtifactMultipartUploadProject",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body: {"Artifact to upload", "application/json", CommandEventArtifact},
    responses: %{
      ok: {"The upload has been started", "application/json", ArtifactUploadId},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The run doesn't exist", "application/json", Error}
    }
  )

  def multipart_start_project(conn, params), do: multipart_start(conn, params)

  operation(:multipart_generate_url_project,
    summary: "It generates a signed URL for uploading a part",
    description:
      "Given an upload ID and a part number, this endpoint returns a signed URL that can be used to upload a part of a multipart upload. The URL is short-lived and expires in 120 seconds.",
    operation_id: "generateAnalyticsArtifactMultipartUploadURLProject",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Artifact to generate a signed URL for", "application/json",
       %Schema{
         type: :object,
         properties: %{
           command_event_artifact: CommandEventArtifact,
           multipart_upload_part: ArtifactMultipartUploadPart
         },
         required: [:command_event_artifact, :multipart_upload_part]
       }},
    responses: %{
      ok: {"The URL has been generated", "application/json", ArtifactMultipartUploadUrl},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error}
    }
  )

  def multipart_generate_url_project(conn, params), do: multipart_generate_url(conn, params)

  operation(:multipart_complete_project,
    summary: "It completes a multi-part upload",
    description: "Given the upload ID and all the parts with their ETags, this endpoint completes the multipart upload.",
    operation_id: "completeAnalyticsArtifactMultipartUploadProject",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Run artifact multipart upload completion", "application/json",
       %Schema{
         type: :object,
         properties: %{
           command_event_artifact: CommandEventArtifact,
           multipart_upload_parts: ArtifactMultipartUploadParts
         },
         required: [:command_event_artifact, :multipart_upload_parts]
       }},
    responses: %{
      no_content: "The upload has been completed",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      internal_server_error: {"An internal server error occurred", "application/json", Error}
    }
  )

  def multipart_complete_project(conn, params), do: multipart_complete(conn, params)

  operation(:complete_artifacts_uploads_project,
    summary: "Completes artifacts uploads for a given run",
    description:
      "Given a run, it marks all artifact uploads as finished and does extra processing of a given command run, such as test flakiness detection.",
    operation_id: "completeAnalyticsArtifactsUploadsProject",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      run_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the run."
      ]
    ],
    request_body:
      {"Extra metadata for the post-processing of a command event.", "application/json",
       %Schema{
         type: :object,
         properties: %{},
         required: []
       }},
    responses: %{
      no_content: "The run artifact uploads were successfully finished",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The run doesn't exist", "application/json", Error}
    }
  )

  def complete_artifacts_uploads_project(conn, params), do: complete_artifacts_uploads(conn, params)

  defp get_object_key(%{type: type, run_id: run_id, name: name}, conn) do
    # Use selected_project from URL if available (new routes), otherwise fall back to authenticated project (old routes)
    project = Map.get(conn.assigns, :selected_project) || Authentication.current_project(conn)

    object_key =
      case type do
        "result_bundle" ->
          CommandEvents.get_result_bundle_key(run_id, project)

        "stress_result_bundle" ->
          CommandEvents.get_stress_result_bundle_key(run_id, project)

        "invocation_record" ->
          CommandEvents.get_result_bundle_invocation_record_key(
            run_id,
            project
          )

        "result_bundle_object" ->
          CommandEvents.get_result_bundle_object_key(run_id, project, name)

        "session" ->
          CommandEvents.get_session_key(run_id, project)
      end

    {:ok, object_key}
  end

  # The run id, and the name of a result bundle object, become segments of the object key.
  defp validate_object_key_components(%{path_params: %{"run_id" => run_id}, body_params: body_params} = conn, _opts) do
    artifact = Map.get(body_params, :command_event_artifact, body_params)

    if Storage.valid_key_segment?(run_id) and
         (artifact.type != "result_bundle_object" or Storage.valid_key_segment?(artifact.name)) do
      conn
    else
      conn
      |> put_status(:bad_request)
      |> json(%{message: "The run id and the artifact name must be single path segments."})
      |> halt()
    end
  end

  # An S3-compatible store may take an empty `uploadId` for none, and then a part
  # URL writes the object itself and an abort deletes it.
  defp validate_upload_id(%{body_params: body_params} = conn, _opts) do
    %{upload_id: upload_id} = Map.get(body_params, :multipart_upload_part) || body_params.multipart_upload_parts

    if String.trim(upload_id) == "" do
      conn
      |> put_status(:bad_request)
      |> json(%{message: "The upload id can't be empty."})
      |> halt()
    else
      conn
    end
  end

  # An archive that members and agents download is not replaced once stored: a
  # run's id is no secret, and any CI token of the project may upload. Completing
  # another upload of it drops the upload and still succeeds, because CLIs older
  # than 4.179.2 start over when the answer to a completion was lost. The run
  # can't be required to exist instead, since remote test processing uploads the
  # bundle before creating it.
  defp stored_archive?(type, object_key, account) do
    type in ["result_bundle", "stress_result_bundle", "session"] and Storage.object_exists?(object_key, account)
  end

  # Where a part URL could write the archive itself, it names a key nothing reads
  # once the archive is stored. It is under the run, so retention covers it, and
  # no run id or artifact name can produce it, as those are single segments.
  defp part_object_key(type, object_key, account) do
    if Storage.part_urls_can_write_object?(account) and stored_archive?(type, object_key, account) do
      "#{Path.dirname(object_key)}/discarded/#{Path.basename(object_key)}"
    else
      object_key
    end
  end

  defp bad_request_when_project_authenticated_from_non_ci_environment(%{body_params: body_params} = conn, _opts) do
    if is_nil(Authentication.current_project(conn)) or
         body_params.is_ci do
      conn
    else
      conn
      |> put_status(:bad_request)
      |> json(%{
        message:
          "Project authentication using a project-scoped token is not supported from non-CI environments. If you are running this from a CI environment, you can use the environment variable CI=1 to indicate so."
      })
      |> halt()
    end
  end
end
