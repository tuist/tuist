defmodule TuistWeb.API.GradleController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Gradle
  alias Tuist.IdempotentRequests
  alias Tuist.VCS.RemoteURL
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.GradleExecution
  alias TuistWeb.API.Schemas.PaginationMetadata
  alias TuistWeb.API.Schemas.ReportActor
  alias TuistWeb.Headers
  alias TuistWeb.Plugs.GradleReportPublishingPlug
  alias TuistWeb.Plugs.ReportActorPlug

  plug(GradleReportPublishingPlug, :preflight when action == :create_build)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.LoaderPlug when action != :create_build)
  plug(GradleReportPublishingPlug when action == :create_build)
  plug(ReportActorPlug when action == :create_build)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :build when action != :create_build)

  tags ["Gradle"]

  operation(:create_build,
    summary: "Create a Gradle build with task data.",
    description:
      "Credentials are required unless the self-hosted instance enables network-trusted report publishing. Without credentials the server assigns the report ID and suppresses privileged automation. x-tuist-actor-id supplies optional, unverified attribution.",
    security: [%{"authorization" => []}, %{}],
    operation_id: "createGradleBuild",
    parameters: [
      "x-tuist-actor-id": ReportActor.header(),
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
      ]
    ],
    request_body:
      {"Gradle build data", "application/json",
       %Schema{
         type: :object,
         properties: %{
           id: %Schema{type: :string, nullable: true, description: "Client-provided build ID (UUID)."},
           duration_ms: %Schema{type: :integer, minimum: 0, description: "Build duration in milliseconds."},
           started_at: %Schema{
             type: :string,
             format: :"date-time",
             nullable: true,
             description: "Origin used to calculate build duration and align recorded operations and machine samples."
           },
           status: %Schema{type: :string, enum: ["success", "failure", "cancelled"], description: "Build status."},
           gradle_version: %Schema{type: :string, nullable: true, description: "Gradle version."},
           java_version: %Schema{type: :string, nullable: true, description: "Java version."},
           is_ci: %Schema{type: :boolean, description: "Whether the build ran on CI."},
           git_branch: %Schema{type: :string, nullable: true, description: "Git branch."},
           git_commit_sha: %Schema{type: :string, nullable: true, description: "Git commit SHA."},
           git_ref: %Schema{type: :string, nullable: true, description: "Git ref."},
           git_remote_url_origin: %Schema{
             type: :string,
             nullable: true,
             description: "Git remote URL origin."
           },
           root_project_name: %Schema{
             type: :string,
             nullable: true,
             description: "Root project name."
           },
           requested_tasks: %Schema{
             type: :array,
             items: %Schema{type: :string},
             nullable: true,
             description: "The tasks requested by the user (e.g., assembleRelease)."
           },
           custom_metadata: %Schema{
             type: :object,
             description: "Custom metadata for the build.",
             properties: %{
               tags: %Schema{
                 type: :array,
                 items: %Schema{type: :string, maxLength: 50, pattern: "^[a-zA-Z0-9_-]+$"},
                 maxItems: 50,
                 description: "Simple labels for filtering and grouping."
               },
               values: %Schema{
                 type: :object,
                 additionalProperties: %Schema{type: :string, maxLength: 500},
                 maxProperties: 64,
                 description: "Key-value pairs for structured build data."
               }
             }
           },
           configuration_cache: %Schema{
             type: :object,
             nullable: true,
             description: "Configuration cache status and invalidation diagnostics.",
             properties: %{
               status: %Schema{type: :string},
               entry_size: %Schema{type: :integer, nullable: true},
               load_duration_ms: %Schema{type: :integer, nullable: true},
               invalidation_reasons: %Schema{type: :array, items: %Schema{type: :string}}
             },
             required: [:status]
           },
           configuration_operations: %Schema{
             type: :array,
             nullable: true,
             description: "Settings, build, and project configuration operations.",
             items: %Schema{
               type: :object,
               properties: %{
                 phase: %Schema{type: :string, enum: ["build", "settings", "project"]},
                 build_path: %Schema{type: :string},
                 project_path: %Schema{type: :string, nullable: true},
                 duration_ms: %Schema{type: :integer},
                 started_at: %Schema{type: :string, format: :"date-time"},
                 failure: GradleExecution.failure()
               },
               required: [:phase, :build_path, :duration_ms, :started_at]
             }
           },
           artifact_transforms: %Schema{
             type: :array,
             nullable: true,
             description: "Artifact transforms executed while resolving dependencies.",
             items: %Schema{
               type: :object,
               properties: %{
                 transformer_name: %Schema{type: :string},
                 transform_action_class: %Schema{type: :string},
                 subject_name: %Schema{type: :string},
                 artifact_name: %Schema{type: :string},
                 consumer_project_path: %Schema{type: :string},
                 duration_ms: %Schema{type: :integer},
                 started_at: %Schema{type: :string, format: :"date-time"}
               },
               required: [
                 :transformer_name,
                 :transform_action_class,
                 :subject_name,
                 :artifact_name,
                 :consumer_project_path,
                 :duration_ms,
                 :started_at
               ]
             }
           },
           tasks: %Schema{
             type: :array,
             items: %Schema{
               type: :object,
               properties: %{
                 execution: GradleExecution.task(),
                 failure: GradleExecution.failure(),
                 task_path: %Schema{type: :string, description: "Task path (e.g., :app:compileKotlin)."},
                 task_type: %Schema{type: :string, nullable: true, description: "Task type class name."},
                 outcome: %Schema{
                   type: :string,
                   enum: [
                     "local_hit",
                     "remote_hit",
                     "cache_hit",
                     "up_to_date",
                     "executed",
                     "failed",
                     "skipped",
                     "no_source"
                   ],
                   description: "Task outcome."
                 },
                 cacheable: %Schema{type: :boolean, description: "Whether the task is cacheable."},
                 duration_ms: %Schema{type: :integer, nullable: true, description: "Task duration in milliseconds."},
                 cache_key: %Schema{type: :string, nullable: true, description: "Cache key for cacheable tasks."},
                 cache_artifact_size: %Schema{
                   type: :integer,
                   nullable: true,
                   description: "Size of cache artifact in bytes."
                 },
                 remote_cache_miss: %Schema{
                   type: :boolean,
                   nullable: true,
                   description: "Whether the remote cache was checked and did not contain the task output."
                 },
                 remote_cache_stored: %Schema{
                   type: :boolean,
                   nullable: true,
                   description: "Whether this build wrote the task output to the remote cache."
                 },
                 started_at: %Schema{
                   type: :string,
                   format: :"date-time",
                   nullable: true,
                   description: "When the task started executing."
                 }
               },
               required: [:task_path, :outcome]
             }
           },
           machine_metrics: %Schema{
             type: :array,
             description: "Machine performance metrics collected during the build.",
             items: %Schema{
               type: :object,
               properties: %{
                 timestamp: %Schema{type: :number, description: "Unix timestamp in seconds."},
                 cpu_usage_percent: %Schema{type: :number, description: "CPU usage percentage (0-100)."},
                 memory_used_bytes: %Schema{type: :integer, description: "Memory used in bytes."},
                 memory_total_bytes: %Schema{type: :integer, description: "Total memory in bytes."},
                 network_bytes_in: %Schema{type: :integer, description: "Network bytes received per second."},
                 network_bytes_out: %Schema{type: :integer, description: "Network bytes sent per second."},
                 disk_bytes_read: %Schema{type: :integer, description: "Disk bytes read per second."},
                 disk_bytes_written: %Schema{type: :integer, description: "Disk bytes written per second."},
                 disk_total_bytes: %Schema{type: :integer, minimum: 0, nullable: true},
                 disk_available_bytes: %Schema{type: :integer, minimum: 0, nullable: true}
               },
               required: [
                 :timestamp,
                 :cpu_usage_percent,
                 :memory_used_bytes,
                 :memory_total_bytes,
                 :network_bytes_in,
                 :network_bytes_out,
                 :disk_bytes_read,
                 :disk_bytes_written
               ]
             }
           }
         },
         required: [:duration_ms, :status, :tasks]
       }},
    responses: %{
      created:
        {"Build created", "application/json",
         %Schema{
           type: :object,
           properties: %{
             id: %Schema{type: :string, format: :uuid, description: "The build ID."},
             actor: ReportActor
           },
           required: [:id]
         }},
      bad_request: {"Invalid request", "application/json", Error},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  # A client retries a build whose response it lost. Builds and their tasks go to
  # tables that don't deduplicate, so a request carrying an id claims it first and
  # a retry gets the first request's response back without writing anything or
  # publishing `build.failed` again. Only authenticated requests keep their id.
  # The response is recorded as soon as the build row is written, with
  # `followed_up: false`, so a retry after one of the writes that follow it
  # failed replays it instead of writing the build again. Such a replay publishes
  # `build.failed` and queues the pull request comment, which both deduplicate,
  # then marks the claim followed up; the build's other rows stay as written.
  def create_build(%{assigns: %{selected_project: project}, body_params: body} = conn, _params) do
    authenticated? = TuistWeb.Authentication.authenticated?(conn)
    request_id = if authenticated?, do: body[:id]
    response = fn build_id -> %{id: build_id, actor: ReportActorPlug.actor(conn)} end

    create = fn record ->
      with {:ok, build_id} <-
             Gradle.create_build(build_attributes(conn, project, body),
               on_written: &record.(%{body: response.(&1), followed_up: false})
             ) do
        if authenticated?, do: enqueue_vcs_pull_request_comment(body, project)
        {:ok, %{body: response.(build_id), followed_up: true}}
      end
    end

    case IdempotentRequests.run("gradle_build", project.id, request_id, create) do
      {:ok, %{body: response}} ->
        conn
        |> put_status(:created)
        |> json(response)

      {:replayed, creation} ->
        conn
        |> put_status(:created)
        |> json(replay_build(conn, project, body, request_id, creation))

      {:error, :in_progress} ->
        conn
        |> put_status(:service_unavailable)
        |> put_resp_header("retry-after", "1")
        |> json(%{message: "A build with this id is still being created; retry this request"})

      {:error, _reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "The custom metadata is invalid."})
    end
  end

  defp replay_build(conn, project, body, request_id, %{body: response, followed_up: false} = creation) do
    Gradle.publish_build_failed(
      %{
        project_id: project.id,
        status: body.status,
        submission_auth: conn.assigns.report_actor.submission_auth,
        is_ci: body[:is_ci] || false,
        git_branch: body[:git_branch]
      },
      response.id
    )

    enqueue_vcs_pull_request_comment(body, project)
    IdempotentRequests.update_result("gradle_build", project.id, request_id, %{creation | followed_up: true})
    response
  end

  defp replay_build(_conn, _project, _body, _request_id, %{body: response}), do: response

  # Claims recorded before `followed_up` was tracked hold the response itself.
  defp replay_build(_conn, _project, _body, _request_id, response), do: response

  defp build_attributes(conn, project, body) do
    metadata = body[:custom_metadata] || %{}
    {id, account_id} = report_identity(conn, body)

    %{
      id: id,
      project_id: project.id,
      account_id: account_id,
      actor_account_id: conn.assigns.report_actor.actor_account_id,
      actor_user_id: conn.assigns.report_actor.actor_user_id,
      claimed_actor_id: conn.assigns.report_actor.claimed_actor_id,
      submission_auth: conn.assigns.report_actor.submission_auth,
      duration_ms: body.duration_ms,
      started_at: body[:started_at],
      status: body.status,
      gradle_version: body[:gradle_version],
      java_version: body[:java_version],
      tuist_version: Headers.get_build_integration_version(conn, :gradle),
      is_ci: body[:is_ci] || false,
      git_branch: body[:git_branch],
      git_commit_sha: body[:git_commit_sha],
      git_ref: body[:git_ref],
      root_project_name: body[:root_project_name],
      requested_tasks: body[:requested_tasks] || [],
      custom_tags: Map.get(metadata, :tags, []),
      custom_values: Map.get(metadata, :values, %{}),
      configuration_cache: body[:configuration_cache],
      configuration_operations: body[:configuration_operations] || [],
      artifact_transforms: body[:artifact_transforms] || [],
      tasks: build_tasks(body.tasks),
      machine_metrics: Map.get(body, :machine_metrics, [])
    }
  end

  defp report_identity(conn, body) do
    id = if TuistWeb.Authentication.authenticated?(conn), do: body[:id] || UUIDv7.generate(), else: UUIDv7.generate()

    account_id =
      case TuistWeb.Authentication.authenticated_subject_account(conn) do
        nil -> 0
        account -> account.id
      end

    {id, account_id}
  end

  defp build_tasks(tasks) do
    Enum.map(tasks, fn task ->
      %{
        execution: task[:execution],
        task_path: task.task_path,
        task_type: task[:task_type],
        outcome: task.outcome,
        cacheable: task[:cacheable] || false,
        duration_ms: task[:duration_ms] || 0,
        cache_key: task[:cache_key],
        cache_artifact_size: task[:cache_artifact_size],
        remote_cache_miss: task[:remote_cache_miss] || false,
        remote_cache_stored: task[:remote_cache_stored],
        started_at: task[:started_at],
        failure: task[:failure]
      }
    end)
  end

  defp enqueue_vcs_pull_request_comment(body, project) do
    Tuist.VCS.enqueue_vcs_pull_request_comment(%{
      git_commit_sha: body[:git_commit_sha],
      git_ref: body[:git_ref],
      git_remote_url_origin: RemoteURL.strip_credentials(body[:git_remote_url_origin]),
      project_id: project.id
    })
  end

  operation(:list_builds,
    summary: "List Gradle builds for a project.",
    operation_id: "listGradleBuilds",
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
      git_branch: [
        in: :query,
        type: :string,
        description: "Filter by git branch."
      ],
      status: [
        in: :query,
        type: %Schema{
          title: "GradleBuildStatus",
          type: :string,
          enum: ["success", "failure", "cancelled"]
        },
        description: "Filter by build status."
      ],
      tag: [
        in: :query,
        type: :string,
        description: "Filter by a custom build tag."
      ],
      page_size: [
        in: :query,
        type: %Schema{
          title: "GradleBuildsIndexPageSize",
          description: "The maximum number of builds to return in a single page.",
          type: :integer,
          default: 20,
          minimum: 1,
          maximum: 100
        }
      ],
      page: [
        in: :query,
        type: %Schema{
          title: "GradleBuildsIndexPage",
          description: "The page number to return.",
          type: :integer,
          default: 1,
          minimum: 1
        }
      ]
    ],
    responses: %{
      ok:
        {"List of Gradle builds", "application/json",
         %Schema{
           type: :object,
           properties: %{
             builds: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   id: %Schema{type: :string, format: :uuid},
                   actor: ReportActor,
                   duration_ms: %Schema{type: :integer},
                   status: %Schema{type: :string, enum: ["success", "failure", "cancelled"]},
                   tuist_version: %Schema{
                     type: :string,
                     nullable: true,
                     description: "The reporting Tuist Gradle plugin version."
                   },
                   gradle_version: %Schema{type: :string, nullable: true},
                   java_version: %Schema{type: :string, nullable: true},
                   is_ci: %Schema{type: :boolean},
                   git_branch: %Schema{type: :string, nullable: true},
                   git_commit_sha: %Schema{type: :string, nullable: true},
                   root_project_name: %Schema{type: :string, nullable: true},
                   requested_tasks: %Schema{type: :array, items: %Schema{type: :string}},
                   custom_metadata: %Schema{
                     type: :object,
                     properties: %{
                       tags: %Schema{type: :array, items: %Schema{type: :string}},
                       values: %Schema{type: :object, additionalProperties: %Schema{type: :string}}
                     }
                   },
                   configuration_cache_status: %Schema{type: :string, nullable: true},
                   configuration_cache_entry_size: %Schema{type: :integer, nullable: true},
                   configuration_cache_load_duration_ms: %Schema{type: :integer, nullable: true},
                   configuration_cache_invalidation_reasons: %Schema{type: :array, items: %Schema{type: :string}},
                   tasks_local_hit_count: %Schema{type: :integer},
                   tasks_remote_hit_count: %Schema{type: :integer},
                   tasks_cache_hit_count: %Schema{type: :integer},
                   tasks_up_to_date_count: %Schema{type: :integer},
                   tasks_executed_count: %Schema{type: :integer},
                   cacheable_tasks_count: %Schema{type: :integer},
                   cache_hit_rate: %Schema{type: :number, nullable: true},
                   inserted_at: %Schema{type: :string, format: :"date-time"}
                 }
               }
             },
             pagination_metadata: PaginationMetadata
           },
           required: [:builds, :pagination_metadata]
         }},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def list_builds(
        %{assigns: %{selected_project: project}, params: %{page_size: page_size, page: page} = params} = conn,
        _params
      ) do
    filters = [%{field: :project_id, op: :==, value: project.id}]

    filters =
      if Map.get(params, :git_branch) do
        filters ++ [%{field: :git_branch, op: :==, value: params.git_branch}]
      else
        filters
      end

    filters =
      if Map.get(params, :status) do
        filters ++ [%{field: :status, op: :==, value: params.status}]
      else
        filters
      end

    filters =
      if Map.get(params, :tag) do
        filters ++ [%{field: :custom_tags, op: :contains, value: params.tag}]
      else
        filters
      end

    {builds, meta} =
      Gradle.list_builds(project.id, %{
        filters: filters,
        order_by: [:inserted_at],
        order_directions: [:desc],
        page: page,
        page_size: page_size
      })

    json(conn, %{
      builds:
        Enum.map(builds, fn build ->
          %{
            id: build.id,
            actor: Tuist.ReportActor.actor(build),
            duration_ms: build.duration_ms,
            status: build.status,
            tuist_version: if(build.tuist_version != "", do: build.tuist_version),
            gradle_version: build.gradle_version,
            java_version: build.java_version,
            is_ci: build.is_ci,
            git_branch: build.git_branch,
            git_commit_sha: build.git_commit_sha,
            root_project_name: build.root_project_name,
            requested_tasks: build.requested_tasks,
            custom_metadata: %{tags: build.custom_tags, values: build.custom_values},
            configuration_cache_status: build.configuration_cache_status,
            configuration_cache_entry_size: build.configuration_cache_entry_size,
            configuration_cache_load_duration_ms: build.configuration_cache_load_duration_ms,
            configuration_cache_invalidation_reasons: build.configuration_cache_invalidation_reasons,
            tasks_local_hit_count: build.tasks_local_hit_count,
            tasks_remote_hit_count: build.tasks_remote_hit_count,
            tasks_cache_hit_count: build.tasks_cache_hit_count,
            tasks_up_to_date_count: build.tasks_up_to_date_count,
            tasks_executed_count: build.tasks_executed_count,
            cacheable_tasks_count: build.cacheable_tasks_count,
            cache_hit_rate: Gradle.cache_hit_rate(build),
            inserted_at: build.inserted_at
          }
        end),
      pagination_metadata: %{
        has_next_page: meta.has_next_page?,
        has_previous_page: meta.has_previous_page?,
        current_page: meta.current_page,
        page_size: meta.page_size,
        total_count: meta.total_count,
        total_pages: meta.total_pages
      }
    })
  end

  operation(:get_build,
    summary: "Get a Gradle build by ID.",
    operation_id: "getGradleBuild",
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
      build_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The build ID."
      ]
    ],
    responses: %{
      ok:
        {"Gradle build details", "application/json",
         %Schema{
           type: :object,
           properties: %{
             id: %Schema{type: :string, format: :uuid},
             actor: ReportActor,
             duration_ms: %Schema{type: :integer},
             status: %Schema{type: :string, enum: ["success", "failure", "cancelled"]},
             tuist_version: %Schema{
               type: :string,
               nullable: true,
               description: "The reporting Tuist Gradle plugin version."
             },
             gradle_version: %Schema{type: :string, nullable: true},
             java_version: %Schema{type: :string, nullable: true},
             is_ci: %Schema{type: :boolean},
             git_branch: %Schema{type: :string, nullable: true},
             git_commit_sha: %Schema{type: :string, nullable: true},
             git_ref: %Schema{type: :string, nullable: true},
             root_project_name: %Schema{type: :string, nullable: true},
             requested_tasks: %Schema{type: :array, items: %Schema{type: :string}},
             custom_metadata: %Schema{
               type: :object,
               properties: %{
                 tags: %Schema{type: :array, items: %Schema{type: :string}},
                 values: %Schema{type: :object, additionalProperties: %Schema{type: :string}}
               }
             },
             configuration_cache_status: %Schema{type: :string, nullable: true},
             configuration_cache_entry_size: %Schema{type: :integer, nullable: true},
             configuration_cache_load_duration_ms: %Schema{type: :integer, nullable: true},
             configuration_cache_invalidation_reasons: %Schema{type: :array, items: %Schema{type: :string}},
             configuration_operations: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   phase: %Schema{type: :string},
                   build_path: %Schema{type: :string},
                   project_path: %Schema{type: :string},
                   duration_ms: %Schema{type: :integer},
                   started_at: %Schema{type: :string, format: :"date-time"},
                   failure_message: %Schema{type: :string, nullable: true}
                 }
               }
             },
             failures: GradleExecution.failures(),
             artifact_transforms: %Schema{type: :array, items: %Schema{type: :object}},
             tasks_local_hit_count: %Schema{type: :integer},
             tasks_remote_hit_count: %Schema{type: :integer},
             tasks_cache_hit_count: %Schema{type: :integer},
             tasks_up_to_date_count: %Schema{type: :integer},
             tasks_executed_count: %Schema{type: :integer},
             tasks_failed_count: %Schema{type: :integer},
             tasks_skipped_count: %Schema{type: :integer},
             tasks_no_source_count: %Schema{type: :integer},
             cacheable_tasks_count: %Schema{type: :integer},
             cache_hit_rate: %Schema{type: :number, nullable: true},
             cache_download_bytes: %Schema{
               type: :integer,
               description: "Bytes of task outputs downloaded from the remote cache by the build."
             },
             cache_upload_bytes: %Schema{
               type: :integer,
               description: "Bytes of task outputs uploaded to the remote cache by the build."
             },
             inserted_at: %Schema{type: :string, format: :"date-time"},
             tasks: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   execution: GradleExecution.task(),
                   task_path: %Schema{type: :string},
                   task_type: %Schema{type: :string, nullable: true},
                   outcome: %Schema{type: :string},
                   cacheable: %Schema{type: :boolean},
                   duration_ms: %Schema{type: :integer},
                   cache_key: %Schema{type: :string, nullable: true},
                   cache_artifact_size: %Schema{type: :integer, nullable: true},
                   remote_cache_miss: %Schema{type: :boolean},
                   remote_cache_stored: %Schema{type: :boolean, nullable: true},
                   started_at: %Schema{type: :string, format: :"date-time", nullable: true},
                   failure_message: GradleExecution.failure_message()
                 }
               }
             }
           }
         }},
      not_found: {"Build not found", "application/json", Error},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def get_build(%{assigns: %{selected_project: project}, params: %{build_id: build_id}} = conn, _params) do
    case Gradle.get_build(build_id, project_id: project.id) do
      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Build not found."})

      {:ok, build} ->
        if build.project_id == project.id do
          tasks = Gradle.list_tasks_for_project(project.id, build_id)
          configuration_operations = Gradle.list_configuration_operations(build_id, 100, project.id)
          artifact_transforms = Gradle.list_artifact_transforms(build_id, 100, project.id)
          cache_aggregates = Gradle.task_cache_aggregates(build_id, project.id)

          json(conn, %{
            id: build.id,
            actor: Tuist.ReportActor.actor(build),
            duration_ms: build.duration_ms,
            status: build.status,
            tuist_version: if(build.tuist_version != "", do: build.tuist_version),
            gradle_version: build.gradle_version,
            java_version: build.java_version,
            is_ci: build.is_ci,
            git_branch: build.git_branch,
            git_commit_sha: build.git_commit_sha,
            git_ref: build.git_ref,
            root_project_name: build.root_project_name,
            requested_tasks: build.requested_tasks,
            custom_metadata: %{tags: build.custom_tags, values: build.custom_values},
            configuration_cache_status: build.configuration_cache_status,
            configuration_cache_entry_size: build.configuration_cache_entry_size,
            configuration_cache_load_duration_ms: build.configuration_cache_load_duration_ms,
            configuration_cache_invalidation_reasons: build.configuration_cache_invalidation_reasons,
            configuration_operations:
              Enum.map(configuration_operations, fn operation ->
                %{
                  phase: operation.phase,
                  build_path: operation.build_path,
                  project_path: operation.project_path,
                  duration_ms: operation.duration_ms,
                  started_at: operation.started_at,
                  failure_message: present(operation.failure_message)
                }
              end),
            failures: Gradle.list_failures(build),
            artifact_transforms:
              Enum.map(artifact_transforms, fn transform ->
                %{
                  transformer_name: transform.transformer_name,
                  transform_action_class: transform.transform_action_class,
                  subject_name: transform.subject_name,
                  artifact_name: transform.artifact_name,
                  consumer_project_path: transform.consumer_project_path,
                  duration_ms: transform.duration_ms,
                  started_at: transform.started_at
                }
              end),
            tasks_local_hit_count: build.tasks_local_hit_count,
            tasks_remote_hit_count: build.tasks_remote_hit_count,
            tasks_cache_hit_count: build.tasks_cache_hit_count,
            tasks_up_to_date_count: build.tasks_up_to_date_count,
            tasks_executed_count: build.tasks_executed_count,
            tasks_failed_count: build.tasks_failed_count,
            tasks_skipped_count: build.tasks_skipped_count,
            tasks_no_source_count: build.tasks_no_source_count,
            cacheable_tasks_count: build.cacheable_tasks_count,
            cache_hit_rate: Gradle.cache_hit_rate(build),
            cache_download_bytes: cache_aggregates.cache_download_bytes,
            cache_upload_bytes: cache_aggregates.cache_upload_bytes,
            inserted_at: build.inserted_at,
            tasks:
              Enum.map(tasks, fn task ->
                %{
                  execution: Gradle.task_execution_data(task),
                  task_path: task.task_path,
                  task_type: task.task_type,
                  outcome: task.outcome,
                  cacheable: task.cacheable,
                  duration_ms: task.duration_ms,
                  cache_key: task.cache_key,
                  cache_artifact_size: task.cache_artifact_size,
                  remote_cache_miss: task.remote_cache_miss,
                  remote_cache_stored: task.remote_cache_stored,
                  started_at: task.started_at,
                  failure_message: present(task.failure_message)
                }
              end)
          })
        else
          conn
          |> put_status(:not_found)
          |> json(%{message: "Build not found."})
        end
    end
  end

  defp present(""), do: nil
  defp present(value), do: value
end
