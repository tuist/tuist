alias TuistWeb.API.Schemas.BundleSupportedPlatform

defmodule TuistWeb.API.BundlesController do
  use TuistWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias OpenApiSpex.Schema
  alias Tuist.Bundles
  alias Tuist.Bundles.Bundle
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Bundle
  alias TuistWeb.API.Schemas.BundleArtifact
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.ValidationError
  alias TuistWeb.Authentication

  plug(TuistWeb.Plugs.LoaderPlug)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :bundle)
  plug(:validate_tags_query_shape when action in [:index])

  plug(
    TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  tags(["Bundles"])

  operation(:index,
    summary: "List bundles for a project",
    operation_id: "listBundles",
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
      tags: [
        in: :query,
        schema: %Schema{
          type: :array,
          maxItems: 10,
          items: %Schema{type: :string, maxLength: 50, pattern: "^[a-zA-Z0-9_-]+$"}
        },
        style: :form,
        explode: false,
        description: "Filter by tags. Returns bundles containing ALL specified tags."
      ],
      page: [
        in: :query,
        type: :integer,
        required: false,
        description: "Page number for pagination."
      ],
      git_branch: [
        in: :query,
        type: :string,
        required: false,
        description: "Filter bundles by git branch."
      ],
      page_size: [
        in: :query,
        type: :integer,
        required: false,
        description: "Number of items per page."
      ]
    ],
    responses: %{
      ok:
        {"List of bundles", "application/json",
         %Schema{
           type: :object,
           properties: %{
             bundles: %Schema{
               type: :array,
               items: Bundle
             },
             meta: TuistWeb.API.Schemas.PaginationMetadata
           },
           required: [:bundles, :meta]
         }},
      bad_request: {"Invalid bundle filters", "application/json", Error},
      unauthorized: {"You need to be authenticated to list bundles", "application/json", Error},
      forbidden: {"You are not authorized to list bundles", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  defp validate_tags_query_shape(conn, _opts) do
    conn = fetch_query_params(conn)

    case conn.query_params["tags"] do
      value when is_nil(value) or is_binary(value) ->
        conn

      _ ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "tags must be a comma-separated string"})
        |> halt()
    end
  end

  def index(%{assigns: %{selected_project: selected_project}} = conn, params) do
    filters = [
      %{field: :project_id, op: :==, value: selected_project.id}
    ]

    filters =
      case Map.get(params, :git_branch) do
        nil -> filters
        branch -> [%{field: :git_branch, op: :==, value: branch} | filters]
      end

    filters =
      filters ++ Enum.map(Map.get(params, :tags, []), &%{field: :tag, op: :contains, value: &1})

    flop_params = %{
      filters: filters,
      order_by: [:inserted_at],
      order_directions: [:desc],
      page_size: Map.get(params, :page_size, 20)
    }

    flop_params =
      case Map.get(params, :page) do
        nil -> flop_params
        page -> Map.put(flop_params, :page, page)
      end

    {bundles, meta} =
      Bundles.list_bundles(flop_params, preload: [:uploaded_by_account, project: :account])

    conn
    |> put_status(:ok)
    |> json(%{
      bundles: Enum.map(bundles, &bundle_list_to_map/1),
      meta: %{
        has_next_page: meta.has_next_page?,
        has_previous_page: meta.has_previous_page?,
        current_page: meta.current_page,
        page_size: meta.page_size,
        total_count: meta.total_count,
        total_pages: meta.total_pages
      }
    })
  end

  operation(:show,
    summary: "Get a single bundle by ID",
    operation_id: "getBundle",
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
      bundle_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "The ID of the bundle."
      ]
    ],
    responses: %{
      ok: {"Bundle details", "application/json", Bundle},
      unprocessable_entity: {"Invalid request parameters", "application/json", Error},
      not_found: {"Bundle not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to view this bundle", "application/json", Error},
      forbidden: {"You are not authorized to view this bundle", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def show(%{assigns: %{selected_project: selected_project}} = conn, params) do
    bundle_id = params[:bundle_id]

    case Bundles.get_bundle(bundle_id,
           project_id: selected_project.id,
           preload: [:uploaded_by_account, project: :account]
         ) do
      {:ok, bundle} ->
        conn
        |> put_status(:ok)
        |> json(bundle_to_map(bundle))

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Bundle not found"})
    end
  end

  operation(:create,
    summary: "Create a new bundle with artifacts",
    operation_id: "createBundle",
    request_body:
      {"Bundle params", "application/json",
       %Schema{
         title: "BundleRequest",
         description: "Request schema for bundle creation",
         type: :object,
         properties: %{
           bundle: %Schema{
             type: :object,
             properties: %{
               app_bundle_id: %Schema{
                 type: :string,
                 description: "The bundle ID of the app"
               },
               name: %Schema{
                 type: :string,
                 description: "The name of the bundle"
               },
               supported_platforms: %Schema{
                 type: :array,
                 description: "List of supported platforms",
                 items: BundleSupportedPlatform
               },
               version: %Schema{
                 type: :string,
                 description: "The version of the bundle"
               },
               install_size: %Schema{
                 type: :integer,
                 description: "The bundle install size in bytes"
               },
               download_size: %Schema{
                 type: :integer,
                 description: "The bundle download size in bytes"
               },
               git_branch: %Schema{
                 type: :string,
                 description: "The git branch associated with the bundle."
               },
               git_commit_sha: %Schema{
                 type: :string,
                 description: "The git commit SHA associated with the bundle."
               },
               git_ref: %Schema{
                 type: :string,
                 description:
                   "Git reference of the repository. When run from CI in a pull request, this will be the remote reference to the pull request, such as `refs/pull/23958/merge`."
               },
               custom_metadata: %Schema{
                 type: :object,
                 properties: %{
                   tags: %Schema{
                     type: :array,
                     items: %Schema{type: :string, maxLength: 50, pattern: "^[a-zA-Z0-9_-]+$"},
                     maxItems: 10,
                     description: "Simple string labels for filtering/grouping (e.g., 'nightly', 'release')."
                   }
                 }
               },
               type: %Schema{
                 type: :string,
                 enum: ["ipa", "app", "xcarchive", "aab", "apk"],
                 description: "The type of the bundle"
               },
               artifacts: %Schema{
                 type: :array,
                 description: "The artifacts in this bundle",
                 items: BundleArtifact
               }
             },
             required: [
               :app_bundle_id,
               :name,
               :supported_platforms,
               :version,
               :install_size,
               :artifacts
             ]
           }
         },
         required: [:bundle]
       }},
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
    responses: %{
      ok: {"The bundle was created successfully", "application/json", Bundle},
      bad_request: {"Validation errors occurred", "application/json", ValidationError},
      unauthorized: {"You need to be authenticated to create a bundle", "application/json", Error},
      forbidden: {"You are not authorized to create a bundle", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def create(%{assigns: %{selected_project: selected_project}, body_params: body_params} = conn, _params) do
    bundle_params = body_params[:bundle]
    id = UUIDv7.generate()

    # Derive type if not provided for older CLI versions: :ipa if download_size is specified, :app otherwise
    type =
      Map.get(bundle_params, :type) ||
        derive_bundle_type(Map.get(bundle_params, :download_size))

    # Convert OpenApiSpex BundleArtifact structs to plain maps with atom keys
    artifacts =
      bundle_params
      |> Map.get(:artifacts, [])
      |> Enum.map(&struct_to_map/1)

    case Bundles.create_bundle(
           %{
             id: id,
             project_id: selected_project.id,
             app_bundle_id: Map.get(bundle_params, :app_bundle_id),
             name: Map.get(bundle_params, :name),
             install_size: Map.get(bundle_params, :install_size),
             download_size: Map.get(bundle_params, :download_size),
             supported_platforms: Map.get(bundle_params, :supported_platforms),
             version: Map.get(bundle_params, :version),
             artifacts: artifacts,
             git_branch: Map.get(bundle_params, :git_branch),
             git_commit_sha: Map.get(bundle_params, :git_commit_sha),
             git_ref: Map.get(bundle_params, :git_ref),
             custom_tags: get_in(bundle_params, [:custom_metadata, :tags]) || [],
             type: type,
             uploaded_by_account_id: Authentication.credited_account_id(conn),
             uploaded_by_user_id: get_in(Authentication.attributed_user(conn), [Access.key(:id)])
           },
           preload: [:uploaded_by_account, project: [:account]]
         ) do
      {:ok, %Bundles.Bundle{} = bundle} ->
        maybe_enqueue_threshold_check(bundle, selected_project)

        conn
        |> put_status(:ok)
        |> json(bundle_to_map(bundle))

      {:error, %Ecto.Changeset{} = changeset} ->
        fields =
          Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)

        conn
        |> put_status(:bad_request)
        |> json(%ValidationError{message: "Validation failed", fields: fields})
    end
  end

  # Convert OpenApiSpex structs to plain maps with atom keys, recursively
  defp struct_to_map(%BundleArtifact{} = artifact) do
    %{
      artifact_type: artifact.artifact_type,
      path: artifact.path,
      size: artifact.size,
      shasum: artifact.shasum,
      children: artifact.children && Enum.map(artifact.children, &struct_to_map/1)
    }
  end

  defp derive_bundle_type(download_size) when is_nil(download_size), do: "app"
  defp derive_bundle_type(_download_size), do: "ipa"

  defp bundle_list_to_map(bundle) do
    %{
      id: bundle.id,
      name: bundle.name,
      app_bundle_id: bundle.app_bundle_id,
      version: bundle.version,
      supported_platforms: bundle.supported_platforms,
      install_size: bundle.install_size,
      download_size: bundle.download_size,
      git_branch: bundle.git_branch,
      git_commit_sha: bundle.git_commit_sha,
      git_ref: bundle.git_ref,
      custom_metadata: %{tags: bundle.custom_tags},
      type: bundle.type,
      inserted_at: bundle.inserted_at,
      uploaded_by_account: uploader_name(bundle),
      url: url(~p"/#{bundle.project.account.name}/#{bundle.project.name}/bundles/#{bundle.id}")
    }
  end

  # Uploads nobody is credited for (`Authentication.credited_account_id/1`)
  # keep answering with the project's account, as the API requires a name.
  defp uploader_name(bundle) do
    Bundles.Bundle.uploader_name(bundle) || (bundle.uploaded_by_account || bundle.project.account).name
  end

  defp bundle_to_map(bundle) do
    artifacts =
      case bundle.artifacts do
        %Ecto.Association.NotLoaded{} -> []
        artifacts -> Enum.map(artifacts, &artifact_to_map/1)
      end

    %{
      id: bundle.id,
      name: bundle.name,
      app_bundle_id: bundle.app_bundle_id,
      version: bundle.version,
      supported_platforms: bundle.supported_platforms,
      install_size: bundle.install_size,
      download_size: bundle.download_size,
      git_branch: bundle.git_branch,
      git_commit_sha: bundle.git_commit_sha,
      git_ref: bundle.git_ref,
      custom_metadata: %{tags: bundle.custom_tags},
      type: bundle.type,
      inserted_at: bundle.inserted_at,
      uploaded_by_account: uploader_name(bundle),
      artifacts: artifacts,
      url: url(~p"/#{bundle.project.account.name}/#{bundle.project.name}/bundles/#{bundle.id}")
    }
  end

  defp maybe_enqueue_threshold_check(bundle, project) do
    if bundle.git_commit_sha && bundle.git_ref do
      %{
        bundle_id: bundle.id,
        project_id: project.id,
        git_commit_sha: bundle.git_commit_sha,
        bundle_name: bundle.name,
        git_ref: bundle.git_ref,
        install_size: bundle.install_size,
        download_size: bundle.download_size,
        type: bundle.type,
        supported_platforms: bundle.supported_platforms,
        custom_tags: bundle.custom_tags
      }
      |> Tuist.Bundles.Workers.BundleThresholdWorker.new()
      |> Oban.insert()
    end
  end

  defp artifact_to_map(artifact) do
    %{
      artifact_type: artifact.artifact_type,
      path: artifact.path,
      size: artifact.size,
      shasum: artifact.shasum,
      children:
        if(artifact.children && !Enum.empty?(artifact.children),
          do: Enum.map(artifact.children, &artifact_to_map/1)
        )
    }
  end
end
