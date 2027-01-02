defmodule TuistWeb.API.RunsController do
  @moduledoc """
  Controller for the /runs API endpoint.

  `GET /runs` lists a project's command events, covering commands that have no
  dedicated endpoint of their own, such as `install`.

  `POST /runs` is deprecated: use `POST /builds` for builds and `POST /tests`
  for test runs.
  """
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Builds
  alias Tuist.Builds.CASOutput
  alias Tuist.Tests
  alias Tuist.VCS.RemoteURL
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Builds.Build
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.PaginationMetadata
  alias TuistWeb.API.Schemas.Run
  alias TuistWeb.API.Schemas.Tests.Test
  alias TuistWeb.Authentication

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.ReportActorPlug when action == :create)
  plug(TuistWeb.Plugs.LoaderPlug)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :run)

  tags ["Runs"]

  # ran_at alone is not unique: the CLI sends it without fractional seconds, so
  # concurrent runs share a timestamp and a keyset seek on it would skip them.
  @cursor_order_fields [:ran_at, :id]

  operation(:index,
    summary: "List runs associated with a given project.",
    operation_id: "listRuns",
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
      name: [
        in: :query,
        type: :string,
        description: "Filter by command name, such as `install` or `generate`."
      ],
      git_ref: [
        in: :query,
        type: :string,
        description: "The git ref of the run."
      ],
      git_branch: [
        in: :query,
        type: :string,
        description: "The git branch of the run."
      ],
      git_commit_sha: [
        in: :query,
        type: :string,
        description: "The git commit SHA of the run."
      ],
      status: [
        in: :query,
        type: %Schema{type: :string, enum: ["success", "failure"]},
        description: "Filter by run status."
      ],
      is_ci: [
        in: :query,
        type: :boolean,
        description: "Filter to runs executed on CI (true) or locally (false)."
      ],
      from: [
        in: :query,
        type: %Schema{type: :integer, format: :int64},
        description: "Only return runs that ran at or after this Unix timestamp in seconds."
      ],
      to: [
        in: :query,
        type: %Schema{type: :integer, format: :int64},
        description: "Only return runs that ran at or before this Unix timestamp in seconds."
      ],
      page_size: [
        in: :query,
        type: %Schema{
          title: "RunsIndexPageSize",
          description: "The maximum number of runs to return in a single page.",
          type: :integer,
          default: 20,
          minimum: 1,
          maximum: 1000
        }
      ],
      page: [
        in: :query,
        deprecated: true,
        type: %Schema{
          title: "RunsIndexPage",
          description:
            "Deprecated and ignored. Offset pagination has been removed in favor of cursor pagination; use `after`/`before`. This parameter is still accepted so older clients degrade gracefully instead of erroring.",
          type: :integer,
          minimum: 1
        }
      ],
      after: [
        in: :query,
        type: %Schema{
          title: "RunsIndexAfter",
          description:
            "Cursor for forward pagination. Pass the `end_cursor` from a previous response to fetch the next (older) page. Omit both `after` and `before` to fetch the first page.",
          type: :string
        }
      ],
      before: [
        in: :query,
        type: %Schema{
          title: "RunsIndexBefore",
          description:
            "Cursor for backward pagination. Pass the `start_cursor` from a previous response to fetch the previous (newer) page.",
          type: :string
        }
      ]
    ],
    responses: %{
      ok:
        {"List of runs", "application/json",
         %Schema{
           type: :object,
           properties: %{
             runs: %Schema{
               type: :array,
               items: Run
             },
             pagination_metadata: PaginationMetadata
           },
           required: [:runs, :pagination_metadata]
         }},
      bad_request: {"The request was invalid", "application/json", Error},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def index(%{assigns: %{selected_project: selected_project}, params: %{page_size: page_size} = params} = conn, _params) do
    with {:ok, time_filters} <- ran_at_filters(params),
         :ok <- validate_cursors(params) do
      filters =
        [%{field: :project_id, op: :==, value: selected_project.id}] ++
          filters_from_params(params) ++ time_filters

      # Cursor (keyset) pagination only: a seek reads one page regardless of how
      # far it has walked. Omitting both cursors returns the first page.
      pagination =
        if is_nil(Map.get(params, :before)) do
          %{first: page_size, after: Map.get(params, :after)}
        else
          %{last: page_size, before: params.before}
        end

      {command_events, meta} =
        Tuist.CommandEvents.list_command_events(
          Map.merge(pagination, %{
            filters: filters,
            order_by: @cursor_order_fields,
            order_directions: [:desc, :desc]
          })
        )

      {start_cursor, end_cursor} = Flop.Cursor.get_cursors(command_events, @cursor_order_fields)

      json(conn, %{
        runs: Enum.map(Tuist.ReportActor.preload(command_events), &run_json(&1, selected_project)),
        pagination_metadata: %{
          has_next_page: meta.has_next_page?,
          has_previous_page: meta.has_previous_page?,
          current_page: meta.current_page,
          page_size: meta.page_size,
          total_count: meta.total_count,
          total_pages: meta.total_pages,
          start_cursor: start_cursor,
          end_cursor: end_cursor
        }
      })
    else
      {:error, message} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: message})
    end
  end

  defp run_json(event, selected_project) do
    ran_by =
      if event.user_account_name,
        do: %{handle: event.user_account_name}

    event
    |> Map.take([
      :id,
      :name,
      :duration,
      :subcommand,
      :command_arguments,
      :tuist_version,
      :swift_version,
      :macos_version,
      :error_message,
      :git_ref,
      :git_commit_sha,
      :git_branch,
      :cacheable_targets,
      :local_cache_target_hits,
      :remote_cache_target_hits,
      :test_targets,
      :local_test_target_hits,
      :remote_test_target_hits,
      :preview_id
    ])
    |> Map.put(:status, status_to_string(event.status))
    |> Map.put(:is_ci, event.is_ci)
    |> Map.put(
      :url,
      ~p"/#{selected_project.account.name}/#{selected_project.name}/runs/#{event.id}"
    )
    |> Map.put(
      :ran_at,
      event.ran_at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix()
    )
    |> Map.put(:ran_by, ran_by)
    |> Map.put(:actor, Tuist.ReportActor.actor(event, event.user_account_name))
  end

  operation(:create,
    summary: "Create a new run. DEPRECATED: Use POST /builds or POST /tests instead.",
    deprecated: true,
    parameters: [
      "x-tuist-actor-id": TuistWeb.API.Schemas.ReportActor.header(),
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project's account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project to create a build for."
      ]
    ],
    operation_id: "createRun",
    request_body:
      {"Run params", "application/json",
       %Schema{
         title: "RunParams",
         description: "Parameters to create a single run.",
         oneOf: [
           %Schema{
             title: "BuildRun",
             type: :object,
             properties: %{
               type: %Schema{
                 type: :string,
                 enum: ["build"],
                 description: "The type of the run, which is 'build' in this case."
               },
               id: %Schema{
                 description: "UUID of a run generated by the system.",
                 type: :string
               },
               duration: %Schema{
                 description: "Duration of the run in milliseconds.",
                 type: :integer
               },
               macos_version: %Schema{
                 type: :string,
                 description: "The version of macOS used during the run."
               },
               xcode_version: %Schema{
                 type: :string,
                 description: "The version of Xcode used during the run."
               },
               is_ci: %Schema{
                 type: :boolean,
                 description: "Indicates if the run was executed on a Continuous Integration (CI) system."
               },
               model_identifier: %Schema{
                 type: :string,
                 description: "Identifier for the model where the run was executed, such as MacBookAir10,1."
               },
               scheme: %Schema{
                 type: :string,
                 description: "The scheme used for the build."
               },
               configuration: %Schema{
                 type: :string,
                 description: "The build configuration (e.g., Debug, Release)."
               },
               status: %Schema{
                 type: :string,
                 description: "The status of the build run.",
                 enum: ["success", "failure"]
               },
               category: %Schema{
                 type: :string,
                 description: "The category of the build run, can be clean or incremental.",
                 enum: ["clean", "incremental"]
               },
               git_commit_sha: %Schema{
                 type: :string,
                 description: "The commit SHA."
               },
               git_branch: %Schema{
                 type: :string,
                 description: "The git branch."
               },
               git_ref: %Schema{
                 type: :string,
                 description: "The git reference."
               },
               git_remote_url_origin: %Schema{
                 type: :string,
                 description: "The git remote URL origin."
               },
               ci_run_id: %Schema{
                 type: :string,
                 description: "The CI run identifier (e.g., GitHub Actions run ID, GitLab pipeline ID)."
               },
               ci_project_handle: %Schema{
                 type: :string,
                 description: "The CI project handle (e.g., 'owner/repo' for GitHub, project path for GitLab)."
               },
               ci_host: %Schema{
                 type: :string,
                 description: "The CI host URL (optional, for self-hosted instances)."
               },
               ci_provider: %Schema{
                 type: :string,
                 description: "The CI provider.",
                 enum: ["github", "gitlab", "bitrise", "circleci", "buildkite", "codemagic"]
               },
               issues: %Schema{
                 type: :array,
                 description: "The build issues associated with the build run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     type: %Schema{
                       type: :string,
                       description: "The type of the issue.",
                       enum: [:warning, :error]
                     },
                     target: %Schema{
                       type: :string,
                       description: "The target name associated with the issue."
                     },
                     project: %Schema{
                       type: :string,
                       description: "The project name associated with the issue."
                     },
                     title: %Schema{
                       type: :string,
                       description: "The title of the build issue."
                     },
                     signature: %Schema{
                       type: :string,
                       description: "The signature of the issue."
                     },
                     step_type: %Schema{
                       type: :string,
                       description: "The step type where the issue occurred, such as swift_compilation.",
                       enum: [
                         :c_compilation,
                         :swift_compilation,
                         :script_execution,
                         :create_static_library,
                         :linker,
                         :copy_swift_libs,
                         :compile_assets_catalog,
                         :compile_storyboard,
                         :write_auxiliary_file,
                         :link_storyboards,
                         :copy_resource_file,
                         :merge_swift_module,
                         :xib_compilation,
                         :swift_aggregated_compilation,
                         :precompile_bridging_header,
                         :other,
                         :validate_embedded_binary,
                         :validate
                       ]
                     },
                     path: %Schema{
                       type: :string,
                       description: "The file path where the issue occurred, relative to the project root."
                     },
                     message: %Schema{
                       type: :string,
                       description: "The detailed message of the issue."
                     },
                     starting_line: %Schema{
                       type: :integer,
                       description: "The starting line number of the issue."
                     },
                     ending_line: %Schema{
                       type: :integer,
                       description: "The ending line number of the issue."
                     },
                     starting_column: %Schema{
                       type: :integer,
                       description: "The starting column number of the issue."
                     },
                     ending_column: %Schema{
                       type: :integer,
                       description: "The ending column number of the issue."
                     }
                   },
                   required: [
                     :type,
                     :target,
                     :project,
                     :title,
                     :signature,
                     :step_type,
                     :starting_line,
                     :ending_line,
                     :starting_column,
                     :ending_column
                   ]
                 }
               },
               files: %Schema{
                 type: :array,
                 description: "Compiled files associated with the build run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     type: %Schema{
                       type: :string,
                       description: "The type of the file.",
                       enum: [:swift, :c]
                     },
                     target: %Schema{
                       type: :string,
                       description: "The target name associated with the file."
                     },
                     project: %Schema{
                       type: :string,
                       description: "The project name associated with the file."
                     },
                     path: %Schema{
                       type: :string,
                       description: "The file path where the issue occurred, relative to the project root."
                     },
                     compilation_duration: %Schema{
                       type: :integer,
                       description: "The duration of the compilation for the file in milliseconds."
                     }
                   },
                   required: [
                     :type,
                     :target,
                     :project,
                     :path,
                     :compilation_duration
                   ]
                 }
               },
               targets: %Schema{
                 type: :array,
                 description: "Targets with build metadata associated with the build run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     name: %Schema{
                       type: :string,
                       description: "The target name."
                     },
                     project: %Schema{
                       type: :string,
                       description: "The target's project name."
                     },
                     build_duration: %Schema{
                       type: :integer,
                       description: "The build duration for the target in milliseconds."
                     },
                     compilation_duration: %Schema{
                       type: :integer,
                       description: "The duration of the compilation for the target in milliseconds."
                     },
                     status: %Schema{
                       type: :string,
                       description: "The status of the target's build.",
                       enum: ["success", "failure"]
                     }
                   },
                   required: [
                     :name,
                     :project,
                     :build_duration,
                     :compilation_duration,
                     :status
                   ]
                 }
               },
               cacheable_tasks: %Schema{
                 type: :array,
                 description: "Cacheable tasks associated with the build run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     type: %Schema{
                       type: :string,
                       description: "The type of cacheable task.",
                       enum: [:clang, :swift]
                     },
                     status: %Schema{
                       type: :string,
                       description: "The cache status of the task.",
                       enum: [:hit_local, :hit_remote, :miss]
                     },
                     key: %Schema{
                       type: :string,
                       description: "The cache key of the task."
                     },
                     read_duration: %Schema{
                       type: :number,
                       description: "The duration in milliseconds for reading from cache."
                     },
                     write_duration: %Schema{
                       type: :number,
                       description: "The duration in milliseconds for writing to cache."
                     },
                     description: %Schema{
                       type: :string,
                       description: "Optional description of the cacheable task."
                     },
                     cas_output_node_ids: %Schema{
                       type: :array,
                       description: "Array of CAS output node IDs associated with this cacheable task.",
                       items: %Schema{type: :string}
                     }
                   },
                   required: [:type, :status, :key]
                 }
               },
               cas_outputs: %Schema{
                 type: :array,
                 description: "CAS output operations associated with the build run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     node_id: %Schema{
                       type: :string,
                       description: "The CAS node identifier."
                     },
                     checksum: %Schema{
                       type: :string,
                       description: "The checksum of the CAS object."
                     },
                     size: %Schema{
                       type: :integer,
                       description: "The size of the CAS object in bytes."
                     },
                     duration: %Schema{
                       type: :number,
                       description: "The duration of the CAS operation in milliseconds."
                     },
                     compressed_size: %Schema{
                       type: :integer,
                       description: "The compressed size of the CAS object in bytes."
                     },
                     operation: %Schema{
                       type: :string,
                       description: "The type of CAS operation.",
                       enum: [:download, :upload]
                     },
                     type: %Schema{
                       type: :string,
                       description: "The type of the CAS output file.",
                       enum: Enum.map(CASOutput.valid_types(), &String.to_atom/1)
                     }
                   },
                   required: [:node_id, :checksum, :size, :duration, :compressed_size, :operation]
                 }
               },
               custom_metadata: %Schema{
                 type: :object,
                 description: "Custom metadata for the build run.",
                 properties: %{
                   tags: %Schema{
                     type: :array,
                     items: %Schema{type: :string, maxLength: 50, pattern: "^[a-zA-Z0-9_-]+$"},
                     maxItems: 10,
                     description: "Simple string labels for filtering/grouping (e.g., 'nightly', 'release')."
                   },
                   values: %Schema{
                     type: :object,
                     additionalProperties: %Schema{type: :string, maxLength: 500},
                     description: "Key-value pairs for structured data. URL values will auto-link in the UI."
                   }
                 }
               }
             },
             required: [
               :id,
               :duration,
               :is_ci
             ]
           },
           %Schema{
             title: "TestRun",
             type: :object,
             properties: %{
               type: %Schema{
                 type: :string,
                 enum: ["test"],
                 description: "The type of the run, which is 'test' in this case."
               },
               duration: %Schema{
                 description: "Duration of the run in milliseconds.",
                 type: :integer
               },
               macos_version: %Schema{
                 type: :string,
                 description: "The version of macOS used during the run."
               },
               xcode_version: %Schema{
                 type: :string,
                 description: "The version of Xcode used during the run."
               },
               is_ci: %Schema{
                 type: :boolean,
                 description: "Indicates if the run was executed on a Continuous Integration (CI) system."
               },
               model_identifier: %Schema{
                 type: :string,
                 description: "Identifier for the model where the run was executed, such as MacBookAir10,1."
               },
               scheme: %Schema{
                 type: :string,
                 description: "The scheme used for the test run."
               },
               status: %Schema{
                 type: :string,
                 description: "The status of the test run.",
                 enum: ["success", "failure", "skipped"]
               },
               git_commit_sha: %Schema{
                 type: :string,
                 description: "The commit SHA."
               },
               git_branch: %Schema{
                 type: :string,
                 description: "The git branch."
               },
               git_ref: %Schema{
                 type: :string,
                 description: "The git reference."
               },
               git_remote_url_origin: %Schema{
                 type: :string,
                 description: "The git remote URL origin."
               },
               build_run_id: %Schema{
                 type: :string,
                 description: "The UUID of an associated build run."
               },
               ci_run_id: %Schema{
                 type: :string,
                 description: "The CI run identifier (e.g., GitHub Actions run ID, GitLab pipeline ID)."
               },
               ci_project_handle: %Schema{
                 type: :string,
                 description: "The CI project handle (e.g., 'owner/repo' for GitHub, project path for GitLab)."
               },
               ci_host: %Schema{
                 type: :string,
                 description: "The CI host URL (optional, for self-hosted instances)."
               },
               ci_provider: %Schema{
                 type: :string,
                 description: "The CI provider.",
                 enum: Builds.valid_ci_providers()
               },
               test_modules: %Schema{
                 type: :array,
                 description: "The test modules associated with the test run.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     name: %Schema{
                       type: :string,
                       description: "The name of the test module/target."
                     },
                     status: %Schema{
                       type: :string,
                       description: "The status of the test module.",
                       enum: ["success", "failure"]
                     },
                     duration: %Schema{
                       type: :integer,
                       description: "The duration of the test module in milliseconds."
                     },
                     test_suites: %Schema{
                       type: :array,
                       description: "The test suites within this module.",
                       items: %Schema{
                         type: :object,
                         properties: %{
                           name: %Schema{
                             type: :string,
                             description: "The name of the test suite."
                           },
                           status: %Schema{
                             type: :string,
                             description: "The status of the test suite.",
                             enum: ["success", "failure", "skipped"]
                           },
                           duration: %Schema{
                             type: :integer,
                             description: "The duration of the test suite in milliseconds."
                           }
                         },
                         required: [:name, :status, :duration]
                       }
                     },
                     test_cases: %Schema{
                       type: :array,
                       description: "The test cases within this module.",
                       items: %Schema{
                         type: :object,
                         properties: %{
                           name: %Schema{
                             type: :string,
                             description: "The name of the test case."
                           },
                           test_suite_name: %Schema{
                             type: :string,
                             description: "The name of the test suite this test case belongs to (optional)."
                           },
                           status: %Schema{
                             type: :string,
                             description: "The status of the test case.",
                             enum: ["success", "failure", "skipped"]
                           },
                           duration: %Schema{
                             type: :integer,
                             description: "The duration of the test case in milliseconds."
                           },
                           failures: %Schema{
                             type: :array,
                             description: "The failures that occurred in this test case.",
                             items: %Schema{
                               type: :object,
                               properties: %{
                                 message: %Schema{
                                   type: :string,
                                   description: "The failure message."
                                 },
                                 path: %Schema{
                                   type: :string,
                                   description: "The file path where the failure occurred, relative to the project root."
                                 },
                                 line_number: %Schema{
                                   type: :integer,
                                   description: "The line number where the failure occurred."
                                 },
                                 issue_type: %Schema{
                                   type: :string,
                                   description: "The type of issue that occurred.",
                                   enum: ["error_thrown", "assertion_failure", "issue_recorded"]
                                 }
                               },
                               required: [:line_number]
                             }
                           },
                           repetitions: %Schema{
                             type: :array,
                             description: "The repetition attempts for this test case (when run with retry-on-failure).",
                             items: %Schema{
                               type: :object,
                               properties: %{
                                 repetition_number: %Schema{
                                   type: :integer,
                                   description: "The repetition attempt number (1 = First Run, 2 = Retry 1, etc.)"
                                 },
                                 name: %Schema{
                                   type: :string,
                                   description: "The name of the repetition (e.g., 'First Run', 'Retry 1')."
                                 },
                                 status: %Schema{
                                   type: :string,
                                   description: "The status of this repetition attempt.",
                                   enum: ["success", "failure"]
                                 },
                                 duration: %Schema{
                                   type: :integer,
                                   description: "The duration of this repetition in milliseconds."
                                 }
                               },
                               required: [:repetition_number, :name, :status]
                             }
                           }
                         },
                         required: [:name, :status, :duration]
                       }
                     }
                   },
                   required: [:name, :status, :duration]
                 }
               }
             },
             required: [
               :type,
               :duration,
               :test_modules,
               :macos_version,
               :is_ci
             ]
           }
         ]
       }},
    responses: %{
      ok: {
        "The created run",
        "application/json",
        %Schema{
          oneOf: [Build, Test]
        }
      },
      unauthorized: {"You need to be authenticated to create a run", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      bad_request: {"The request parameters are invalid", "application/json", Error}
    }
  )

  def create(%{assigns: %{selected_project: selected_project}, body_params: body_params} = conn, _params) do
    body_params = RemoteURL.strip_credentials_from_params(body_params)

    run_params =
      body_params
      |> Map.put(:project, selected_project)
      |> Map.put(:ran_by_account, Authentication.authenticated_subject_account(conn))
      |> Map.merge(Tuist.ReportActor.attributes(conn))

    case Map.get(body_params, :type, "build") do
      "build" ->
        case get_or_create_build(run_params) do
          {:ok, build} ->
            Tuist.VCS.enqueue_vcs_pull_request_comment(%{
              git_commit_sha: build.git_commit_sha,
              git_ref: build.git_ref,
              git_remote_url_origin: Map.get(body_params, :git_remote_url_origin),
              project_id: selected_project.id
            })

            conn
            |> put_status(:ok)
            |> json(%{
              type: "build",
              id: build.id,
              actor: build |> Tuist.ReportActor.preload() |> Tuist.ReportActor.actor(),
              duration: build.duration,
              project_id: build.project_id,
              url: url(~p"/#{selected_project.account.name}/#{selected_project.name}/builds/build-runs/#{build.id}")
            })

          {:error, _changeset} ->
            conn |> put_status(:bad_request) |> json(%{message: "The request parameters are invalid"})
        end

      "test" ->
        case get_or_create_test(run_params) do
          {:ok, test_run} ->
            conn
            |> put_status(:ok)
            |> json(%{
              type: "test",
              id: test_run.id,
              actor: test_run |> Tuist.ReportActor.preload() |> Tuist.ReportActor.actor(),
              duration: test_run.duration,
              project_id: test_run.project_id,
              url: url(~p"/#{selected_project.account.name}/#{selected_project.name}/tests/test-runs/#{test_run.id}")
            })

          {:error, _changeset} ->
            conn |> put_status(:bad_request) |> json(%{message: "The request parameters are invalid"})
        end

      _ ->
        conn |> put_status(:bad_request) |> json(%{message: "Invalid run type"})
    end
  end

  defp get_or_create_build(params) do
    case Builds.get_build(params.id, project_id: params.project.id) do
      {:ok, build} ->
        {:ok, build}

      {:error, :not_found} ->
        custom_metadata = Map.get(params, :custom_metadata, %{})

        build_attrs = %{
          id: params.id,
          duration: params.duration,
          macos_version: Map.get(params, :macos_version),
          xcode_version: Map.get(params, :xcode_version),
          is_ci: Map.get(params, :is_ci),
          model_identifier: Map.get(params, :model_identifier),
          scheme: Map.get(params, :scheme),
          configuration: Map.get(params, :configuration),
          project_id: params.project.id,
          account_id: if(params.ran_by_account, do: params.ran_by_account.id, else: 0),
          actor_account_id: params.actor_account_id,
          actor_user_id: params.actor_user_id,
          claimed_actor_id: params.claimed_actor_id,
          submission_auth: params.submission_auth,
          status: Map.get(params, :status, "success"),
          category: Map.get(params, :category),
          git_branch: Map.get(params, :git_branch),
          git_commit_sha: Map.get(params, :git_commit_sha),
          git_ref: Map.get(params, :git_ref),
          ci_run_id: Map.get(params, :ci_run_id),
          ci_project_handle: Map.get(params, :ci_project_handle),
          ci_host: Map.get(params, :ci_host),
          ci_provider: Map.get(params, :ci_provider),
          issues: Map.get(params, :issues, []),
          files: Map.get(params, :files, []),
          targets: Map.get(params, :targets, []),
          cacheable_tasks: Map.get(params, :cacheable_tasks, []),
          cas_outputs: Map.get(params, :cas_outputs, []),
          custom_tags: Map.get(custom_metadata, :tags, []),
          custom_values: Map.get(custom_metadata, :values, %{})
        }

        build_attrs
        |> Builds.create_build()
        |> handle_build_creation_result(params.id, params.project.id)
    end
  end

  defp handle_build_creation_result({:ok, build}, _build_id, _project_id), do: {:ok, build}

  defp handle_build_creation_result({:error, changeset}, build_id, project_id) do
    if Keyword.has_key?(changeset.errors, :id) do
      case Builds.get_build(build_id, project_id: project_id) do
        {:ok, build} -> {:ok, build}
        {:error, :not_found} -> {:error, :creation_failed}
      end
    else
      {:error, changeset}
    end
  end

  defp get_or_create_test(params) do
    test_id = Map.get(params, :id, UUIDv7.generate())

    case Tests.get_test(test_id) do
      {:ok, test_run} ->
        {:ok, test_run}

      {:error, :not_found} ->
        Tests.create_test(%{
          id: test_id,
          duration: params.duration,
          macos_version: Map.get(params, :macos_version),
          xcode_version: Map.get(params, :xcode_version),
          is_ci: Map.get(params, :is_ci),
          model_identifier: Map.get(params, :model_identifier),
          scheme: Map.get(params, :scheme),
          project_id: params.project.id,
          account_id: if(params.ran_by_account, do: params.ran_by_account.id, else: 0),
          actor_account_id: params.actor_account_id,
          actor_user_id: params.actor_user_id,
          claimed_actor_id: params.claimed_actor_id,
          submission_auth: params.submission_auth,
          status: Map.get(params, :status),
          git_branch: Map.get(params, :git_branch),
          git_commit_sha: Map.get(params, :git_commit_sha),
          git_ref: Map.get(params, :git_ref),
          ran_at: Map.get(params, :ran_at, NaiveDateTime.utc_now()),
          ci_run_id: Map.get(params, :ci_run_id),
          ci_project_handle: Map.get(params, :ci_project_handle),
          ci_host: Map.get(params, :ci_host),
          ci_provider: Map.get(params, :ci_provider),
          test_modules: Map.get(params, :test_modules, []),
          test_cases: Map.get(params, :test_cases, []),
          build_run_id: Map.get(params, :build_run_id)
        })
    end
  end

  defp filters_from_params(params) do
    equality_filters =
      [:name, :git_ref, :git_branch, :git_commit_sha, :is_ci]
      |> Enum.map(&%{field: &1, op: :==, value: Map.get(params, &1)})
      |> Enum.filter(&(&1.value != nil))

    equality_filters ++ status_filters(Map.get(params, :status))
  end

  defp status_filters(nil), do: []
  defp status_filters("success"), do: [%{field: :status, op: :==, value: 0}]
  defp status_filters("failure"), do: [%{field: :status, op: :==, value: 1}]

  defp validate_cursors(params) do
    if Enum.all?([:after, :before], &valid_cursor?(Map.get(params, &1))) do
      :ok
    else
      {:error, "`after` and `before` must be cursors returned by a previous response."}
    end
  end

  defp valid_cursor?(nil), do: true

  defp valid_cursor?(cursor) do
    case Flop.Cursor.decode(cursor) do
      {:ok, decoded} -> Enum.sort(Map.keys(decoded)) == Enum.sort(@cursor_order_fields)
      :error -> false
    end
  end

  defp ran_at_filters(params) do
    from = Map.get(params, :from)
    to = Map.get(params, :to)

    with :ok <- validate_range_order(from, to),
         {:ok, start_datetime} <- unix_to_datetime(from),
         {:ok, end_datetime} <- unix_to_datetime(to) do
      {:ok, ran_at_filter(:>=, start_datetime) ++ ran_at_filter(:<=, end_datetime)}
    else
      {:error, message} -> {:error, message}
      :error -> {:error, "`from` and `to` must be valid Unix timestamps."}
    end
  end

  defp validate_range_order(from, to) when is_integer(from) and is_integer(to) and to < from,
    do: {:error, "`to` must be greater than or equal to `from`."}

  defp validate_range_order(_from, _to), do: :ok

  defp unix_to_datetime(nil), do: {:ok, nil}

  defp unix_to_datetime(unix) do
    case DateTime.from_unix(unix) do
      {:ok, datetime} -> {:ok, datetime}
      {:error, _reason} -> :error
    end
  end

  defp ran_at_filter(_op, nil), do: []
  defp ran_at_filter(op, datetime), do: [%{field: :ran_at, op: op, value: datetime}]

  defp status_to_string(0), do: "success"
  defp status_to_string(1), do: "failure"
  defp status_to_string(nil), do: "success"
  defp status_to_string(status) when is_atom(status), do: Atom.to_string(status)
  defp status_to_string(status), do: to_string(status)
end
