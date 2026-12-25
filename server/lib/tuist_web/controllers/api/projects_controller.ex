defmodule TuistWeb.API.ProjectsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.Projects
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.Project
  alias TuistWeb.API.Schemas.ProjectBuildSystem
  alias TuistWeb.Authentication
  alias TuistWeb.RateLimit
  alias TuistWeb.RemoteIp

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  tags ["Projects"]

  operation(:create,
    summary: "Create a new project.",
    operation_id: "createProject",
    request_body:
      {"Projects params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           full_handle: %Schema{
             type: :string,
             description: "The full handle of the project that should be created.",
             example: "tuist/tuist"
           },
           name: %Schema{
             type: :string,
             description: "The name of the project that should be created.",
             deprecated: true
           },
           organization: %Schema{
             type: :string,
             description:
               "Organization to create the project with. If not specified, the project will be created with the current user's personal account.",
             deprecated: true
           },
           build_system: ProjectBuildSystem.schema()
         }
       }},
    responses: %{
      ok: {"The project was created", "application/json", Project},
      bad_request: {"The account was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error}
    }
  )

  def create(%{body_params: body_params} = conn, _params) do
    organization_handle = Map.get(body_params, :organization, nil)
    project_handle = Map.get(body_params, :name, nil)
    full_handle = Map.get(body_params, :full_handle, nil)
    build_system = Map.get(body_params, :build_system, nil)
    # Keep existing projects and older clients on the same stored build-system identity.
    build_system = if build_system == "struo", do: "once", else: build_system

    handles =
      if is_nil(project_handle) do
        Projects.get_project_and_account_handles_from_full_handle(full_handle)
      else
        if is_nil(organization_handle) do
          {:ok, %{project_handle: project_handle, account_handle: default_account_handle(conn)}}
        else
          {:ok, %{project_handle: project_handle, account_handle: organization_handle}}
        end
      end

    case handles do
      {:error, :invalid_full_handle} ->
        conn
        |> put_status(:bad_request)
        |> json(%Error{
          message: "The project full handle #{full_handle} is not in the format of account-handle/project-handle."
        })

      {:ok, %{account_handle: nil}} ->
        conn |> put_status(:bad_request) |> json(%Error{message: "Specify an organization to create the project in."})

      {:ok, handles} ->
        create_project_with_project_and_account_handles(conn, handles, build_system)
    end
  end

  # Older clients omit the organization. Never default to a different membership.
  defp default_account_handle(conn) do
    case Authentication.authenticated_subject(conn) do
      %Accounts.User{} = user -> default_user_handle(user)
      %Accounts.AuthenticatedAccount{issued_by: %Accounts.User{} = user, all_projects: true} -> default_user_handle(user)
      _ -> Authentication.authenticated_subject_account(conn).name
    end
  end

  defp default_user_handle(%Accounts.User{account: %Accounts.Account{name: name}}), do: name
  defp default_user_handle(%Accounts.User{identity_id: nil}), do: nil

  defp default_user_handle(user) do
    case Accounts.get_account_by_id(user.identity_id) do
      {:ok, account} -> account.name
      {:error, :not_found} -> nil
    end
  end

  defp create_project_with_project_and_account_handles(
         conn,
         %{project_handle: project_handle, account_handle: account_handle},
         build_system
       ) do
    subject = Authentication.authenticated_subject(conn)
    account = Accounts.get_account_by_handle(account_handle)

    cond do
      is_nil(account) ->
        conn
        |> put_status(:not_found)
        |> json(%Error{message: "The account #{account_handle} was not found"})

      Accounts.organization_deleted?(account) ->
        conn
        |> put_status(:forbidden)
        |> json(%Error{
          message:
            "The organization #{account.name} was deleted. Choose another organization or create one with 'tuist organization create'."
        })

      Authorization.authorize(:project_create, subject, account) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%Error{
          message: "You don't have permission to create projects for the #{account.name} account."
        })

      Projects.get_project_by_account_and_project_handles(
        account_handle,
        project_handle
      ) ->
        conn
        |> put_status(:bad_request)
        |> json(%Error{message: "Project already exists."})

      true ->
        opts =
          if build_system == nil do
            []
          else
            [build_system: String.to_existing_atom(build_system)]
          end

        case Projects.create_project(
               %{name: project_handle, account: account},
               Keyword.put(opts, :origin, RemoteIp.origin(conn))
             ) do
          {:ok, project} ->
            conn
            |> put_status(:ok)
            |> json(
              project_response(project, Projects.get_project_slug_from_id(project.id), include_repository_url: true)
            )

          {:error, %Ecto.Changeset{} = changeset} ->
            message =
              changeset
              |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
              |> Enum.flat_map(fn {_key, value} -> value end)
              |> hd()

            conn
            |> put_status(:bad_request)
            |> json(%Error{message: message})
        end
    end
  end

  operation(:index,
    summary: "List projects the authenticated user has access to.",
    operation_id: "listProjects",
    responses: %{
      ok:
        {"List of projects", "application/json",
         %Schema{
           type: :object,
           properties: %{
             projects: %Schema{
               type: :array,
               items: Project
             }
           },
           required: [:projects]
         }},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error}
    }
  )

  def index(conn, _params) do
    subject = Authentication.authenticated_subject(conn)

    if is_nil(subject) do
      conn
      |> put_status(:unauthorized)
      |> json(%Error{message: "You need to be authenticated to access this resource."})
    else
      projects =
        subject
        |> Projects.get_all_project_accounts()
        |> Enum.map(fn project_account ->
          project_response(project_account.project, project_account.handle)
        end)

      conn
      |> put_status(:ok)
      |> json(%{projects: projects})
    end
  end

  operation(:show,
    summary: "Returns a project based on the handle.",
    operation_id: "showProject",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the account that the project belongs to."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The name of the project to show"
      ]
    ],
    responses: %{
      ok: {"The project to show", "application/json", Project},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      not_found: {"The project was not found", "application/json", Error}
    }
  )

  def show(%{path_params: %{"account_handle" => account_handle, "project_handle" => project_handle}} = conn, _params) do
    subject = Authentication.authenticated_subject(conn)
    account = Accounts.get_account_by_handle(account_handle)

    project =
      if is_nil(account),
        do: nil,
        else: Projects.get_project_by_account_and_project_handles(account.name, project_handle)

    cond do
      is_nil(account) ->
        conn
        |> put_status(:not_found)
        |> json(%Error{message: "Account #{account_handle} not found."})

      is_nil(project) ->
        conn
        |> put_status(:not_found)
        |> json(%Error{message: "Project #{account_handle}/#{project_handle} not found."})

      Authorization.authorize(:project_read, subject, project) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%Error{
          message: "You don't have permission to read the #{project.name} project."
        })

      true ->
        if user = Authentication.current_user(conn) do
          Tuist.PubSub.broadcast(%{user: user}, "projects.#{project.id}", :show)
        end

        conn
        |> put_status(:ok)
        |> json(project_response(project, "#{account.name}/#{project.name}", include_repository_url: true))
    end
  end

  operation(:update,
    summary: "Updates a project",
    description: "Updates a project with given parameters.",
    operation_id: "updateProject",
    parameters: [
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
        description: "The handle of the project to update."
      ]
    ],
    request_body:
      {"Project update params", "application/json",
       %Schema{
         type: :object,
         properties: %{
           default_branch: %Schema{
             type: :string,
             description: "The default branch for the project."
           },
           sandbox_prebuild_interval_hours: %Schema{
             type: :integer,
             enum: [0 | Tuist.Projects.Project.sandbox_prebuild_intervals()],
             description:
               "Prebuild schedule in hours: 6, 24 (daily), 168 (weekly), or 0 to disable. Omit to leave unchanged."
           },
           visibility: %Schema{
             type: :string,
             enum: ["public", "private"],
             description:
               "The visibility of the project. Public projects are visible to everyone, private projects are only visible to the project's members."
           }
         }
       }},
    responses: %{
      ok: {"The updated project", "application/json", Project},
      not_found: {"The project with the given account and project handles was not found", "application/json", Error},
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      bad_request: {"The request is invalid", "application/json", Error}
    }
  )

  def update(
        %{
          path_params: %{"account_handle" => account_handle, "project_handle" => project_handle},
          body_params: body_params
        } = conn,
        _params
      ) do
    project = Projects.get_project_by_account_and_project_handles(account_handle, project_handle)

    update_project(conn, %{
      project: project,
      subject: Authentication.authenticated_subject(conn),
      account_handle: account_handle,
      project_handle: project_handle,
      body_params: body_params
    })
  end

  defp update_project(conn, %{
         project: project,
         subject: subject,
         account_handle: account_handle,
         project_handle: project_handle,
         body_params: body_params
       }) do
    cond do
      is_nil(project) ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Project #{account_handle}/#{project_handle} was not found."})

      Authorization.authorize(:project_update, subject, project) != :ok ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          message: "The authenticated subject is not authorized to perform this action."
        })

      true ->
        attrs = Map.take(body_params, [:default_branch, :visibility, :sandbox_prebuild_interval_hours])

        attrs =
          if attrs[:sandbox_prebuild_interval_hours] == 0,
            do: Map.put(attrs, :sandbox_prebuild_interval_hours, nil),
            else: attrs

        case Projects.update_project(project, attrs) do
          {:ok, project} ->
            conn
            |> put_status(:ok)
            |> json(project_response(project, "#{account_handle}/#{project_handle}", include_repository_url: true))

          {:error, changeset} ->
            message =
              changeset
              |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
              |> Enum.flat_map(fn {_key, value} -> value end)
              |> hd()

            conn
            |> put_status(:bad_request)
            |> json(%Error{message: message})
        end
    end
  end

  defp project_response(project, full_name, opts \\ []) do
    response = %{
      id: project.id,
      full_name: full_name,
      token: "",
      default_branch: project.default_branch,
      visibility: project.visibility,
      sandbox_prebuild_interval_hours: project.sandbox_prebuild_interval_hours
    }

    # Clients shipped before the Project response schema stopped enumerating
    # build systems (iOS/macOS app, CLI, Android app) fail to decode the whole
    # response on any other value, and treat a missing one as xcode. Remove
    # once those clients have aged out.
    response =
      if project.build_system in [:xcode, :gradle, :bazel] do
        Map.put(response, :build_system, project.build_system)
      else
        response
      end

    if Keyword.get(opts, :include_repository_url, false) do
      Map.put(response, :repository_url, Projects.get_repository_url(project))
    else
      response
    end
  end

  operation(:delete,
    summary: "Deletes a project with a given id.",
    operation_id: "deleteProject",
    parameters: [
      id: [
        in: :path,
        type: :integer,
        required: true,
        description: "The id of the project to delete."
      ]
    ],
    responses: %{
      no_content: "The project was successfully deleted.",
      unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      not_found: {"The project was not found", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def delete(%{path_params: %{"id" => id}} = conn, _params) do
    subject = Authentication.authenticated_subject(conn)
    project_account = Projects.get_project_account_by_project_id(id)
    project = project_account && project_account.project

    # The caller names the project only by its sequential id. A project the caller can't
    # read answers exactly like a missing one, and both count as denials, so iterating ids
    # reveals neither other tenants' handles nor which ids exist.
    cond do
      is_nil(project) or Authorization.authorize(:project_read, subject, project) != :ok ->
        deny(conn, :not_found, "Project not found.")

      Authorization.authorize(:project_delete, subject, project) != :ok ->
        deny(conn, :forbidden, "You don't have permission to delete this project.")

      true ->
        Projects.delete_project(project)

        send_resp(conn, :no_content, "")
    end
  end

  defp deny(conn, status, message) do
    case RateLimit.Authorization.hit(conn) do
      {:allow, _count} ->
        conn
        |> put_status(status)
        |> json(%Error{message: message})

      {:deny, milliseconds_until_next_window} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(ceil(milliseconds_until_next_window / 1000)))
        |> put_resp_header("x-tuist-throttle-reason", "authorization")
        |> put_status(:too_many_requests)
        |> json(%Error{message: "You have made too many unauthorized requests. Please try again later."})
    end
  end
end
