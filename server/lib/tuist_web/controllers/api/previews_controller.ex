defmodule TuistWeb.API.PreviewsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.RackStorage
  alias Tuist.Projects.Project
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Storage
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadPart
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadParts
  alias TuistWeb.API.Schemas.ArtifactMultipartUploadUrl
  alias TuistWeb.API.Schemas.ArtifactUploadURL
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.PaginationMetadata
  alias TuistWeb.API.Schemas.PreviewSupportedPlatform
  alias TuistWeb.API.StorageError
  alias TuistWeb.Authentication
  alias TuistWeb.Helpers.PreviewInstallURLs

  @legacy_build_types [:app_bundle, :ipa, :apk]
  @legacy_platforms [
    :ios,
    :ios_simulator,
    :tvos,
    :tvos_simulator,
    :watchos,
    :watchos_simulator,
    :visionos,
    :visionos_simulator,
    :macos,
    :android
  ]

  plug(TuistWeb.Plugs.API.TransformQueryArrayParamsPlug, [:supported_platforms])

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.LoaderPlug)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :preview)

  tags(["Previews"])

  operation(:multipart_start,
    summary: "It initiates a multipart upload for a preview artifact.",
    description:
      "The endpoint returns an upload ID that can be used to generate URLs for the individual parts and complete the upload.",
    operation_id: "startPreviewsMultipartUpload",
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
      ]
    ],
    request_body:
      {"Preview upload request params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           display_name: %Schema{type: :string, description: "The display name of the preview."},
           type: %Schema{
             enum: ["app_bundle", "ipa", "apk", "executable"],
             type: :string,
             description: "The type of the preview to upload.",
             default: "app_bundle"
           },
           bundle_identifier: %Schema{
             type: :string,
             description: "The bundle identifier of the preview."
           },
           version: %Schema{
             type: :string,
             description: "The version of the preview."
           },
           supported_platforms: %Schema{
             type: :array,
             items: PreviewSupportedPlatform,
             description: "The supported platforms of the preview."
           },
           supported_architectures: %Schema{
             type: :array,
             items: %Schema{type: :string, pattern: "^(arm64|x86_64)$"},
             maxItems: 2,
             uniqueItems: true,
             description:
               "CPU architectures read from the executable. Omit or send an empty array for unknown or interpreter-based builds."
           },
           git_branch: %Schema{
             type: :string,
             description: "The git branch associated with the preview."
           },
           git_commit_sha: %Schema{
             type: :string,
             description: "The git commit SHA associated with the preview."
           },
           git_ref: %Schema{
             type: :string,
             description: "The git ref associated with the preview."
           },
           binary_id: %Schema{
             type: :string,
             description: "A unique identifier for the binary (Mach-O UUID for Apple platforms, SHA256 hash for Android)."
           },
           track: %Schema{
             type: :string,
             description: "The track for the preview (e.g., 'beta', 'nightly')."
           },
           release_notes: %Schema{
             type: :string,
             nullable: true,
             maxLength: 10_000,
             description: "Optional plain-text release notes describing this preview build."
           },
           build_version: %Schema{
             type: :string,
             description: "The build version of the app (CFBundleVersion for Apple platforms, versionCode for Android)."
           }
         }
       }},
    responses: %{
      ok:
        {"The upload has been started", "application/json",
         %Schema{
           title: "PreviewArtifactUpload",
           description:
             "The upload has been initiated and preview and upload unique identifier are returned to upload the various parts using multi-part uploads",
           type: :object,
           properties: %{
             status: %Schema{type: :string, default: "success", enum: ["success"]},
             data: %Schema{
               type: :object,
               description:
                 "Data that contains preview and upload unique identifier associated with the multipart upload to use when uploading parts",
               properties: %{
                 upload_id: %Schema{type: :string, description: "The upload ID"},
                 preview_id: %Schema{
                   type: :string,
                   description: "The id of the preview.",
                   deprecated: true
                 },
                 app_build_id: %Schema{type: :string, description: "The id of the app build."}
               },
               required: [:upload_id, :app_build_id]
             }
           },
           required: [:status, :data]
         }},
      conflict: {"An app build with the same binary ID and build version already exists", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error}
    }
  )

  def multipart_start(
        %{
          path_params: %{"account_handle" => account_handle, "project_handle" => project_handle},
          body_params: body_params,
          assigns: %{selected_project: selected_project}
        } = conn,
        _params
      ) do
    account =
      case Authentication.authenticated_subject(conn) do
        %Project{} = project -> project.account
        %User{} = user -> user.account
        %AuthenticatedAccount{account: account} -> account
      end

    supported_platforms = Map.get(body_params, :supported_platforms, [])
    type = body_params |> Map.get(:type) |> String.to_atom()

    preview_attrs = %{
      project_id: selected_project.id,
      bundle_identifier: Map.get(body_params, :bundle_identifier),
      version: Map.get(body_params, :version),
      git_commit_sha: Map.get(body_params, :git_commit_sha),
      created_by_account_id: account.id,
      display_name: Map.get(body_params, :display_name),
      git_branch: Map.get(body_params, :git_branch),
      git_ref: Map.get(body_params, :git_ref),
      supported_platforms: [],
      track: Map.get(body_params, :track),
      release_notes: Map.get(body_params, :release_notes)
    }

    remote_build = RemoteBuilds.preview_upload(Authentication.authenticated_subject(conn))
    {preview, preview_status} = upload_preview(remote_build, preview_attrs)

    binary_id = Map.get(body_params, :binary_id)
    build_version = Map.get(body_params, :build_version)

    case AppBuilds.start_app_build(%{
           preview_id: preview.id,
           project_id: selected_project.id,
           type: type,
           display_name: Map.get(body_params, :display_name),
           bundle_identifier: Map.get(body_params, :bundle_identifier),
           version: Map.get(body_params, :version),
           git_branch: Map.get(body_params, :git_branch),
           git_commit_sha: Map.get(body_params, :git_commit_sha),
           created_by_account_id: account.id,
           supported_platforms: supported_platforms,
           supported_architectures: Map.get(body_params, :supported_architectures, []),
           binary_id: binary_id,
           build_version: build_version
         }) do
      {:ok, app_build} ->
        start_app_build_upload(conn, app_build, account_handle, project_handle, selected_project)

      {:error, %Ecto.Changeset{errors: errors}} ->
        if Keyword.has_key?(errors, :binary_id) do
          if preview_status == :remote_build,
            do: RemoteBuilds.adopt_existing_preview(remote_build, preview, binary_id, build_version)

          duplicate_app_build(conn, binary_id, build_version)
        else
          raise "Unexpected error creating app build: #{inspect(errors)}"
        end
    end
  end

  # `preview.created` fires here — at the moment the preview row is actually
  # inserted — instead of on `multipart_complete`, so uploads tied to a reused
  # preview don't redeliver the event for an already-known resource. A remote
  # build's Preview fires none.
  defp upload_preview(nil, attrs) do
    {:ok, preview, status} = AppBuilds.find_or_create_preview(attrs)
    if status == :created, do: Tuist.Webhooks.Dispatcher.dispatch_preview_created(preview)
    {preview, status}
  end

  defp upload_preview(remote_build, attrs) do
    {:ok, preview, status} = remote_build_preview(remote_build, attrs)
    {preview, status}
  end

  defp duplicate_app_build(conn, binary_id, build_version) do
    conn
    |> put_status(:conflict)
    |> json(%{
      status: "error",
      code: "duplicate_app_build",
      message: "An app build with the same binary ID '#{binary_id}' and build version '#{build_version}' already exists."
    })
  end

  operation(:multipart_generate_url,
    summary: "It generates a signed URL for uploading a part.",
    description:
      "Given an upload ID and a part number, this endpoint returns a signed URL that can be used to upload a part of a multipart upload. The URL is short-lived and expires in 120 seconds.",
    operation_id: "generatePreviewsMultipartUploadURL",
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
      ]
    ],
    request_body:
      {"Artifact to generate a signed URL for", "application/json",
       %Schema{
         type: :object,
         properties: %{
           multipart_upload_part: ArtifactMultipartUploadPart,
           preview_id: %Schema{
             type: :string,
             description: "The id of the preview.",
             deprecated: true
           },
           app_build_id: %Schema{
             type: :string,
             description: "The id of the app build."
           }
         },
         required: [:multipart_upload_part, :preview_id]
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
          path_params: %{"account_handle" => account_handle, "project_handle" => project_handle},
          body_params:
            %{
              preview_id: preview_id,
              multipart_upload_part: %{part_number: part_number, upload_id: upload_id} = multipart_upload_part
            } = body_params
        } = conn,
        _params
      ) do
    # The preview_id is still used to support CLI version pre 4.54.0
    app_build_id = Map.get(body_params, :app_build_id, preview_id)
    expires_in = 120
    content_length = Map.get(multipart_upload_part, :content_length)

    case AppBuilds.app_build_by_id(app_build_id, project_id: selected_project.id) do
      {:ok, %{artifact_storage_key: key}} when is_binary(key) ->
        conn |> put_status(:conflict) |> json(%{message: "Published artifact content is immutable."})

      {:ok, app_build} ->
        object_key =
          AppBuilds.storage_key(%{
            account_handle: account_handle,
            project_handle: project_handle,
            app_build: app_build
          })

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

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Preview not found."})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: reason})
    end
  end

  operation(:multipart_complete,
    summary: "It completes a multi-part upload.",
    description: "Given the upload ID and all the parts with their ETags, this endpoint completes the multipart upload.",
    operation_id: "completePreviewsMultipartUpload",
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
      ]
    ],
    request_body:
      {"preview multipart upload completion", "application/json",
       %Schema{
         description: "The request body to complete the multipart upload of a preview.",
         type: :object,
         properties: %{
           multipart_upload_parts: ArtifactMultipartUploadParts,
           preview_id: %Schema{
             type: :string,
             description: "The id of the preview.",
             deprecated: true
           },
           app_build_id: %Schema{
             type: :string,
             description: "The id of the app build."
           }
         },
         required: [:multipart_upload_parts, :preview_id]
       }},
    responses: %{
      ok: {"The upload has been completed", "application/json", TuistWeb.API.Schemas.Preview},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project or preview doesn't exist", "application/json", Error}
    }
  )

  def multipart_complete(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{"account_handle" => account_handle, "project_handle" => project_handle},
          body_params:
            %{
              preview_id: preview_id,
              multipart_upload_parts: %ArtifactMultipartUploadParts{parts: parts, upload_id: upload_id}
            } = body_params
        } = conn,
        _params
      ) do
    # The preview_id is still used to support CLI version pre 4.54.0
    app_build_id = Map.get(body_params, :app_build_id, preview_id)

    case AppBuilds.app_build_by_id(app_build_id, project_id: selected_project.id, preload: [:preview]) do
      {:ok, %{artifact_storage_key: key}} when is_binary(key) ->
        conn |> put_status(:conflict) |> json(%{message: "Published artifact content is immutable."})

      {:ok, app_build} ->
        object_key =
          AppBuilds.storage_key(%{
            account_handle: account_handle,
            project_handle: project_handle,
            app_build: app_build
          })

        parts_list =
          Enum.map(parts, fn %{part_number: part_number, etag: etag} ->
            {part_number, etag}
          end)

        case Storage.multipart_complete_upload(object_key, upload_id, parts_list, selected_project.account) do
          :ok ->
            complete_app_build_upload(conn, app_build, account_handle, project_handle, selected_project)

          {:error, _reason} ->
            StorageError.render(conn)
        end

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Preview not found."})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: reason})
    end
  end

  # A remote build shares one Preview, private whatever the project's default
  # visibility, since it is built from uncommitted work. Each platform's
  # upload of the same build joins it.
  defp remote_build_preview(remote_build, attrs) do
    case remote_build.preview_id && AppBuilds.preview_by_id(remote_build.preview_id) do
      {:ok, preview} ->
        {:ok, preview, :reused}

      _ ->
        {:ok, preview} = AppBuilds.create_preview(Map.merge(attrs, %{track: attrs.track || "", visibility: :private}))
        {:ok, _remote_build} = RemoteBuilds.put_preview(remote_build, preview.id)
        {:ok, preview, :remote_build}
    end
  end

  defp start_app_build_upload(conn, app_build, account_handle, project_handle, selected_project) do
    object_key =
      AppBuilds.storage_key(%{
        account_handle: account_handle,
        project_handle: project_handle,
        app_build: app_build
      })

    case Storage.multipart_start(object_key, selected_project.account) do
      {:ok, upload_id} ->
        # We're returning app_build.id as preview_id, so we don't break CLI pre-4.54.0 version.
        json(conn, %{
          status: "success",
          data: %{upload_id: upload_id, preview_id: app_build.id, app_build_id: app_build.id}
        })

      {:error, _reason} ->
        StorageError.render(conn)
    end
  end

  defp complete_app_build_upload(conn, app_build, account_handle, project_handle, selected_project) do
    {:ok, _app_build} = AppBuilds.mark_upload_completed(app_build)
    AppBuilds.update_preview_with_app_build(app_build.preview.id, app_build)

    %{account_handle: account_handle, project_handle: project_handle, app_build: app_build}
    |> AppBuilds.storage_key()
    |> RackStorage.warm_upload(app_build, selected_project.account)

    # A remote build's Preview is the output of someone's edit loop, often an
    # agent's, so it notifies no one.
    if is_nil(RemoteBuilds.preview_upload(Authentication.authenticated_subject(conn))) do
      Tuist.Push.notify_new_preview(app_build.preview)

      data = %{"project_id" => selected_project.id, "preview_id" => app_build.preview.id}
      Tuist.Automations.ProjectSignals.dispatch("preview.published", selected_project.id, data)
    end

    Tuist.Analytics.preview_upload(Authentication.authenticated_subject(conn))

    {:ok, preview} =
      AppBuilds.preview_by_id(app_build.preview.id, preload: [:app_builds, :created_by_account])

    conn
    |> put_status(:ok)
    |> json(map_preview(conn, preview, account_handle, project_handle, selected_project.account))
  end

  operation(:show,
    summary: "Returns a preview with a given id.",
    description: "This endpoint returns a preview with a given id, including the url to download the preview.",
    operation_id: "getPreview",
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
      preview_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the preview."
      ]
    ],
    responses: %{
      ok: {"The preview exists and can be downloaded", "application/json", Schemas.Preview},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The preview does not exist", "application/json", Error},
      bad_request: {"The request is invalid", "application/json", Error}
    }
  )

  def show(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{
            "account_handle" => account_handle,
            "project_handle" => project_handle,
            "preview_id" => preview_id
          },
          params: _params
        } = conn,
        _args
      ) do
    case AppBuilds.preview_by_id(preview_id,
           project_id: selected_project.id,
           preload: [:app_builds, :created_by_account]
         ) do
      {:ok, preview} ->
        Tuist.Analytics.preview_download(Authentication.authenticated_subject(conn))

        response = map_preview(conn, preview, account_handle, project_handle, selected_project.account)

        if response.builds == [] and preview.app_builds != [] do
          conn
          |> put_status(:bad_request)
          |> json(%{message: "This preview requires a newer Tuist client with desktop preview support."})
        else
          # The URL field is deprecated but older CLI versions download it directly.
          response = if response.builds == [], do: response, else: %{response | url: hd(response.builds).url}
          json(conn, response)
        end

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Preview not found."})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: reason})
    end
  end

  operation(:index,
    summary: "List previews.",
    description: "This endpoint returns a list of previews for a given project.",
    operation_id: "listPreviews",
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
      display_name: [
        in: :query,
        type: :string,
        description: "The display name of previews."
      ],
      search: [
        in: :query,
        type: :string,
        description:
          "Match a literal substring of a preview's display name or full release notes, case-insensitively. Omit or pass an empty value for all previews."
      ],
      track: [
        in: :query,
        type: :string,
        description:
          "Only return previews on this track (case-insensitive). Omit or pass an empty value to return all tracks."
      ],
      specifier: [
        in: :query,
        type: :string,
        description: "The preview version specifier. Currently, accepts a commit SHA, branch name, or latest."
      ],
      supported_platforms: [
        in: :query,
        type: %Schema{
          type: :array,
          items: PreviewSupportedPlatform,
          description: "The supported platforms of the preview."
        }
      ],
      page_size: [
        in: :query,
        type: %Schema{
          title: "PreviewIndexPageSize",
          description: "The maximum number of preview to return in a single page.",
          type: :integer,
          default: 10,
          minimum: 1,
          maximum: 20
        }
      ],
      page: [
        in: :query,
        type: %Schema{
          title: "PreviewIndexPage",
          description: "The page number to return.",
          type: :integer,
          default: 1,
          minimum: 1
        }
      ],
      distinct_field: [
        in: :query,
        type: %Schema{
          type: :string,
          enum: ["bundle_identifier"]
        },
        description: "Distinct fields – no two previews will be returned with this field having the same value."
      ]
    ],
    responses: %{
      ok:
        {"Successful response for listing previews.", "application/json",
         %Schema{
           title: "PreviewsIndex",
           type: :object,
           properties: %{
             previews: %Schema{
               description: "Previews list.",
               type: :array,
               items: Schemas.Preview
             },
             pagination_metadata: PaginationMetadata
           },
           required: [:previews, :pagination_metadata]
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def index(
        %{
          assigns: %{selected_project: selected_project},
          params:
            %{account_handle: account_handle, project_handle: project_handle, page_size: page_size, page: page} = params
        } = conn,
        _params
      ) do
    filters = get_filters(selected_project, params)

    distinct =
      case Map.get(params, :distinct_field) do
        nil -> []
        field -> [String.to_atom(field)]
      end

    {previews, meta} =
      AppBuilds.list_previews(
        %{
          page: page,
          page_size: page_size,
          filters: filters,
          order_by: [:inserted_at],
          order_directions: [:desc]
        },
        distinct: distinct,
        search: Map.get(params, :search),
        supported_platforms: Map.get(params, :supported_platforms),
        preload: [:app_builds, :created_by_account]
      )

    json(conn, %{
      previews:
        Enum.map(
          previews,
          &map_preview(conn, &1, account_handle, project_handle, selected_project.account)
        ),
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

  operation(:tracks,
    summary: "List the available preview tracks for a project.",
    description:
      "Returns the total preview count and all nonempty tracks with their preview counts in the authorized project, independently of pagination, search, and active track filters. Track names are grouped case-insensitively and sorted. The total includes untracked previews.",
    operation_id: "listPreviewTracks",
    parameters: [
      account_handle: [in: :path, type: :string, required: true, description: "The handle of the account."],
      project_handle: [in: :path, type: :string, required: true, description: "The handle of the project."]
    ],
    responses: %{
      ok:
        {"Available preview tracks.", "application/json",
         %Schema{
           title: "PreviewTracks",
           type: :object,
           properties: %{
             total_count: %Schema{type: :integer, minimum: 0},
             tracks: %Schema{
               type: :array,
               items: %Schema{
                 title: "PreviewTrack",
                 type: :object,
                 properties: %{
                   name: %Schema{type: :string},
                   count: %Schema{type: :integer, minimum: 0}
                 },
                 required: [:name, :count]
               }
             }
           },
           required: [:total_count, :tracks]
         }},
      unauthorized: {"Authentication is required.", "application/json", Error},
      forbidden: {"The authenticated subject cannot read this project's previews.", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def tracks(%{assigns: %{selected_project: project}} = conn, _params) do
    json(conn, AppBuilds.list_preview_tracks(project))
  end

  operation(:latest,
    summary: "Get the latest preview for a binary.",
    description:
      "Given a binary ID (Mach-O UUID) and build version (CFBundleVersion), returns the latest preview on the same track (bundle identifier and git branch). Returns nil if no matching build is found.",
    operation_id: "getLatestPreview",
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
      binary_id: [
        in: :query,
        type: :string,
        required: true,
        description: "The Mach-O UUID of the running binary."
      ],
      build_version: [
        in: :query,
        type: :string,
        required: true,
        description: "The CFBundleVersion of the running app."
      ]
    ],
    responses: %{
      ok:
        {"The latest preview on the same track, or null if not found.", "application/json",
         %Schema{
           title: "LatestPreviewResponse",
           type: :object,
           properties: %{
             preview: Schemas.Preview
           }
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def latest(
        %{
          assigns: %{selected_project: selected_project},
          params: %{account_handle: account_handle, project_handle: project_handle, binary_id: binary_id} = params
        } = conn,
        _params
      ) do
    build_version = Map.get(params, :build_version)

    compatibility =
      if desktop_previews_supported?(conn),
        do: [],
        else: [supported_types: @legacy_build_types, supported_platforms: @legacy_platforms]

    case AppBuilds.latest_preview_for_binary_id_and_build_version(
           binary_id,
           build_version,
           selected_project,
           [preload: [:app_builds, :created_by_account]] ++ compatibility
         ) do
      {:ok, preview} ->
        response = map_preview(conn, preview, account_handle, project_handle, selected_project.account)
        json(conn, %{preview: response})

      {:error, :not_found} ->
        json(conn, %{preview: nil})
    end
  end

  defp get_filters(%Project{} = project, params) do
    specifier = Map.get(params, :specifier)

    filters = [
      %{field: :project_id, op: :==, value: project.id},
      %{field: :bundle_identifier, op: :not_empty, value: true}
    ]

    specifier_filters =
      cond do
        is_nil(specifier) -> []
        specifier == "latest" -> [%{field: :git_branch, op: :==, value: project.default_branch}]
        valid_git_commit_sha?(specifier) -> [%{field: :git_commit_sha, op: :==, value: specifier}]
        true -> [%{field: :git_branch, op: :==, value: specifier}]
      end

    filters = specifier_filters ++ filters

    filters =
      case Map.get(params, :display_name) do
        nil -> filters
        display_name -> [%{field: :display_name, op: :==, value: display_name} | filters]
      end

    case Map.get(params, :track) do
      track when track in [nil, ""] -> filters
      track -> [%{field: :track, op: :==, value: track} | filters]
    end
  end

  operation(:upload_icon,
    summary: "Uploads a preview icon.",
    description: "The endpoint uploads a preview icon.",
    operation_id: "uploadPreviewIcon",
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
      preview_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The preview identifier."
      ]
    ],
    responses: %{
      ok: {"The presigned upload URL", "application/json", ArtifactUploadURL},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project or preview doesn't exist", "application/json", Error}
    }
  )

  def upload_icon(
        %{
          assigns: %{selected_project: selected_project},
          params: %{account_handle: account_handle, project_handle: project_handle, preview_id: preview_id}
        } = conn,
        _params
      ) do
    case AppBuilds.preview_by_id(preview_id, project_id: selected_project.id) do
      {:ok, preview} ->
        expires_in = 3600

        upload_url =
          Storage.generate_upload_url(
            AppBuilds.icon_storage_key(%{
              account_handle: account_handle,
              project_handle: project_handle,
              preview_id: preview.id
            }),
            selected_project.account,
            expires_in: expires_in
          )

        json(conn, %{url: upload_url, expires_at: System.system_time(:second) + expires_in})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Preview not found."})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: reason})
    end
  end

  defp valid_git_commit_sha?(hash) do
    Regex.match?(~r/^[a-fA-F0-9]{40}$/, hash)
  end

  defp map_app_build(app_build, account_handle, project_handle, account, opts) do
    expires_in = Keyword.get(opts, :expires_in, 3600)

    key =
      AppBuilds.storage_key(%{
        account_handle: account_handle,
        project_handle: project_handle,
        app_build: app_build
      })

    %{
      id: app_build.id,
      url: Storage.generate_download_url(key, account, expires_in: expires_in),
      type: app_build.type,
      supported_platforms: app_build.supported_platforms,
      supported_architectures: app_build.supported_architectures,
      inserted_at: app_build.inserted_at,
      binary_id: app_build.binary_id,
      build_version: app_build.build_version
    }
  end

  operation(:delete,
    summary: "Deletes a preview.",
    description: "This endpoint deletes a preview with a given id.",
    operation_id: "deletePreview",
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
      preview_id: [
        in: :path,
        type: :string,
        required: true,
        description: "The id of the preview to delete."
      ]
    ],
    responses: %{
      no_content: "The preview was deleted",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The preview does not exist", "application/json", Error},
      bad_request: {"The request is invalid", "application/json", Error}
    }
  )

  def delete(
        %{
          assigns: %{selected_project: selected_project},
          path_params: %{
            "account_handle" => _account_handle,
            "project_handle" => _project_handle,
            "preview_id" => preview_id
          }
        } = conn,
        _params
      ) do
    case AppBuilds.preview_by_id(preview_id, project_id: selected_project.id) do
      {:ok, preview} ->
        AppBuilds.delete_preview!(preview)

        conn
        |> put_status(:no_content)
        |> json(%{})

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Preview not found."})

      {:error, reason} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: reason})
    end
  end

  defp desktop_previews_supported?(conn) do
    conn
    |> get_req_header("x-tuist-preview-capabilities")
    |> Enum.flat_map(&String.split(&1, ",", trim: true))
    |> Enum.any?(&(String.trim(&1) == "desktop"))
  end

  defp map_preview(conn, preview, account_handle, project_handle, account, opts \\ []) do
    # Shipped clients decode these fields as closed enums. Only clients that
    # explicitly opt in may receive new formats or platforms, including in a
    # mixed preview's upload-completion and update-check responses.
    preview =
      if desktop_previews_supported?(conn) do
        preview
      else
        builds =
          preview.app_builds
          |> Enum.filter(fn build ->
            build.type in @legacy_build_types and
              (build.supported_platforms == [] or Enum.any?(build.supported_platforms, &(&1 in @legacy_platforms)))
          end)
          |> Enum.map(fn build ->
            %{build | supported_platforms: Enum.filter(build.supported_platforms, &(&1 in @legacy_platforms))}
          end)

        build_platforms = Enum.flat_map(builds, & &1.supported_platforms)
        unknown_platforms? = Enum.any?(builds, &(&1.supported_platforms == []))

        supported_platforms =
          Enum.filter(preview.supported_platforms, fn platform ->
            platform in @legacy_platforms and (unknown_platforms? or platform in build_platforms)
          end)

        %{preview | app_builds: builds, supported_platforms: supported_platforms}
      end

    builds =
      preview.app_builds
      |> Enum.map(&map_app_build(&1, account_handle, project_handle, account, opts))
      |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime})

    device_url =
      if preview.supported_platforms == [:android] do
        PreviewInstallURLs.apk_url(account_handle, project_handle, preview)
      else
        PreviewInstallURLs.itms_services_url(account_handle, project_handle, preview)
      end

    %{
      id: preview.id,
      url: url(~p"/#{account_handle}/#{project_handle}/previews/#{preview.id}"),
      device_url: device_url,
      qr_code_url: url(~p"/#{account_handle}/#{project_handle}/previews/#{preview.id}/qr-code.png"),
      icon_url: PreviewInstallURLs.icon_url(account_handle, project_handle, preview),
      version: preview.version,
      bundle_identifier: preview.bundle_identifier,
      display_name: preview.display_name,
      git_commit_sha: preview.git_commit_sha,
      git_branch: preview.git_branch,
      track: preview.track,
      release_notes: preview.release_notes,
      builds: builds,
      supported_platforms: preview.supported_platforms,
      inserted_at: preview.inserted_at,
      created_by:
        preview.created_by_account &&
          %{
            id: preview.created_by_account.id,
            handle: preview.created_by_account.name
          },
      created_from_ci: is_nil(preview.created_by_account) || is_nil(preview.created_by_account.user_id)
    }
  end
end
