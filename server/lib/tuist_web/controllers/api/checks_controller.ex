defmodule TuistWeb.API.ChecksController do
  @moduledoc """
  An account's workflows (`Tuist.Checks`): starting, reading, cancelling and
  rerunning their runs. A run's jobs are runner jobs, whose logs the runners
  API returns by `workflow_job_id`.
  """
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Checks
  alias Tuist.Checks.Run
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.Authentication

  plug(TuistWeb.Plugs.LoaderPlug)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(AuthorizationPlug, {:account, :runners} when action in [:index, :show])

  # A run executes a repository's code on the account's runners, as a runner API job does.
  plug(AuthorizationPlug, {:account, :runners, :update} when action in [:create, :cancel, :rerun])

  plug(:require_checks)

  tags ["Workflows"]

  @path_parameters [
    account_handle: [in: :path, type: :string, required: true, description: "The handle of the account."]
  ]

  @run_parameters @path_parameters ++
                    [workflow_run_id: [in: :path, type: :string, required: true, description: "The id of the run."]]

  @sha %Schema{type: :string, pattern: "^[0-9a-f]{40}$", description: "A full commit SHA."}

  @job %Schema{
    title: "WorkflowRunJob",
    type: :object,
    properties: %{
      id: %Schema{type: :string},
      trigger: %Schema{type: :string, description: "The name of the trigger that started the job."},
      name: %Schema{type: :string, description: "What the job runs, such as `test //app:tests`."},
      verb: %Schema{type: :string, enum: ~w(build test run)},
      target: %Schema{type: :string, nullable: true, description: "Null when the job tests what the change affects."},
      os: %Schema{type: :string},
      arch: %Schema{type: :string},
      status: %Schema{type: :string, enum: ~w(queued running passed failed cancelled)},
      error: %Schema{type: :string, nullable: true, description: "Why the job could not be queued."},
      workflow_job_id: %Schema{
        type: :integer,
        nullable: true,
        description: "The runner job, whose logs the runners API returns."
      },
      started_at: %Schema{type: :string, format: :"date-time", nullable: true},
      finished_at: %Schema{type: :string, format: :"date-time", nullable: true}
    },
    required: [:id, :trigger, :name, :verb, :os, :arch, :status]
  }

  @run %Schema{
    title: "WorkflowRun",
    type: :object,
    properties: %{
      id: %Schema{type: :string},
      url: %Schema{type: :string, description: "The run's page on the dashboard."},
      repository: %Schema{type: :string, description: "The GitHub repository, such as `acme/app`."},
      status: %Schema{
        type: :string,
        enum: Run.statuses(),
        description: "`planning` while Struo reads which triggers the event starts, and `skipped` when it starts none."
      },
      error: %Schema{type: :string, nullable: true, description: "Why the run could not start its jobs."},
      event: %Schema{type: :string, enum: Run.events(), description: "The Struo event that started the run."},
      ref: %Schema{
        type: :string,
        description: "The ref the event is about: for a pull request, the branch it would merge into."
      },
      revision: %Schema{type: :string, description: "The commit the jobs run on."},
      base: %Schema{type: :string, nullable: true, description: "The commit changes are compared with."},
      definition_revision: %Schema{type: :string, description: "The commit the triggers were read from."},
      pull_request_number: %Schema{type: :integer, nullable: true},
      plan_workflow_job_id: %Schema{type: :integer, nullable: true, description: "The runner job that planned the run."},
      inserted_at: %Schema{type: :string, format: :"date-time"},
      finished_at: %Schema{type: :string, format: :"date-time", nullable: true},
      jobs: %Schema{type: :array, items: @job}
    },
    required: [:id, :url, :repository, :status, :event, :ref, :revision, :definition_revision, :inserted_at, :jobs]
  }

  @responses %{
    unauthorized: {"You need to be authenticated to access this resource", "application/json", Error},
    forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
    not_found: {"The account or run was not found", "application/json", Error}
  }

  operation(:index,
    summary: "List an account's workflow runs.",
    description: "Newest first. Pushes that started no trigger are left out.",
    operation_id: "listWorkflowRuns",
    parameters:
      @path_parameters ++
        [
          repository: [in: :query, type: :string, description: "Only runs of this repository, such as `acme/app`."],
          status: [
            in: :query,
            type: %Schema{type: :string, enum: Run.statuses()},
            description: "Only runs with this status."
          ],
          page_size: [
            in: :query,
            type: %Schema{type: :integer, minimum: 1, maximum: 100, default: 20},
            description: "The most runs to return."
          ],
          after: [in: :query, type: :string, description: "The `next_cursor` of the previous page."]
        ],
    responses:
      Map.put(
        @responses,
        :ok,
        {"The runs", "application/json",
         %Schema{
           title: "WorkflowRuns",
           type: :object,
           properties: %{
             runs: %Schema{type: :array, items: @run},
             next_cursor: %Schema{type: :string, nullable: true, description: "Null on the last page."}
           },
           required: [:runs, :next_cursor]
         }}
      )
  )

  def index(%{assigns: %{selected_account: account}} = conn, params) do
    {runs, cursor} =
      Checks.list_runs(account,
        private_repositories: Checks.private_repositories(Authentication.authenticated_subject(conn), account),
        repository: params[:repository],
        status: params[:status],
        page_size: params[:page_size],
        after: params[:after]
      )

    json(conn, %{runs: Enum.map(runs, &Checks.serialize_run(&1, account)), next_cursor: cursor})
  end

  operation(:create,
    summary: "Start a workflow run.",
    description:
      "Starts the triggers the event matches, at a commit pushed to one of the account's GitHub repositories. With `schedule`, an external scheduler starts the triggers declared for schedules.",
    operation_id: "createWorkflowRun",
    parameters: @path_parameters,
    request_body:
      {"The run", "application/json",
       %Schema{
         title: "CreateWorkflowRunRequest",
         type: :object,
         required: [:repository],
         properties: %{
           repository: %Schema{type: :string, description: "The GitHub repository, such as `acme/app`."},
           event: %Schema{type: :string, enum: ~w(manual schedule), default: "manual"},
           ref: %Schema{
             type: :string,
             description: "A full ref, such as `refs/heads/main`. Defaults to the default branch."
           },
           revision: %{@sha | description: "The commit to run. Defaults to the branch's head."},
           idempotency_key: %Schema{
             type: :string,
             minLength: 1,
             maxLength: 200,
             description: "Retrying with the same key returns the first run."
           }
         }
       }},
    responses:
      Map.merge(@responses, %{
        created: {"The run", "application/json", @run},
        bad_request: {"The run can't be started", "application/json", Error},
        service_unavailable: {"GitHub could not be reached. Try again", "application/json", Error}
      })
  )

  def create(%{assigns: %{selected_account: account}, body_params: body} = conn, _params) do
    attrs =
      body
      |> Map.take([:repository, :event, :ref, :revision, :idempotency_key])
      |> Map.put(:created_by_user_id, attributed_user_id(conn))

    private_repositories = Checks.private_repositories(Authentication.authenticated_subject(conn), account)
    account |> Checks.start_requested_run(attrs, private_repositories: private_repositories) |> render_started(conn)
  end

  operation(:show,
    summary: "Get a workflow run.",
    description: "The run and its jobs.",
    operation_id: "getWorkflowRun",
    parameters: @run_parameters,
    responses: Map.put(@responses, :ok, {"The run", "application/json", @run})
  )

  def show(%{assigns: %{selected_account: account}} = conn, %{workflow_run_id: run_id}) do
    with_run(conn, run_id, :read, &json(conn, Checks.serialize_run(&1, account)))
  end

  operation(:cancel,
    summary: "Cancel a workflow run.",
    description: "Cancels the run and its unfinished jobs. A finished run is returned unchanged.",
    operation_id: "cancelWorkflowRun",
    parameters: @run_parameters,
    responses: Map.put(@responses, :ok, {"The run", "application/json", @run})
  )

  def cancel(%{assigns: %{selected_account: account}} = conn, %{workflow_run_id: run_id}) do
    with_run(conn, run_id, :update, fn run ->
      {:ok, _run} = Checks.cancel_run(run, actor: Authentication.authenticated_subject(conn))
      {:ok, run} = Checks.get_run(account, run_id)
      json(conn, Checks.serialize_run(run, account))
    end)
  end

  operation(:rerun,
    summary: "Rerun a workflow run.",
    description: "Starts a new run of the same event at the same commits.",
    operation_id: "rerunWorkflowRun",
    parameters: @run_parameters,
    responses:
      Map.merge(@responses, %{
        created: {"The new run", "application/json", @run},
        bad_request: {"The run can't be started", "application/json", Error},
        service_unavailable: {"GitHub could not be reached. Try again", "application/json", Error}
      })
  )

  def rerun(conn, %{workflow_run_id: run_id}) do
    with_run(
      conn,
      run_id,
      :update,
      &(&1 |> Checks.rerun(Authentication.authenticated_subject(conn)) |> render_started(conn))
    )
  end

  # Changing a run takes its repository, not only the sight of its run.
  defp with_run(%{assigns: %{selected_account: account}} = conn, run_id, action, fun) do
    repositories = Checks.private_repositories(Authentication.authenticated_subject(conn), account)

    with {:ok, run} <- Checks.get_run(account, run_id, private_repositories: repositories),
         true <- action == :read or Checks.repository_permitted?(repositories, run.repository) do
      fun.(run)
    else
      _ -> conn |> put_status(:not_found) |> json(%{message: "The workflow run was not found."})
    end
  end

  defp render_started({:ok, run}, %{assigns: %{selected_account: account}} = conn) do
    {:ok, run} = Checks.get_run(account, run.id)
    conn |> put_status(:created) |> json(Checks.serialize_run(run, account))
  end

  defp render_started({:error, :secrets_access_required = reason}, conn),
    do: conn |> put_status(:forbidden) |> json(%{message: Checks.error_message(reason)})

  defp render_started({:error, :github_unavailable = reason}, conn),
    do: conn |> put_status(:service_unavailable) |> json(%{message: Checks.error_message(reason)})

  defp render_started({:error, reason}, conn),
    do: conn |> put_status(:bad_request) |> json(%{message: Checks.error_message(reason)})

  defp attributed_user_id(conn) do
    case Authentication.attributed_user(conn) do
      %{id: id} -> id
      nil -> nil
    end
  end

  defp require_checks(%{assigns: %{selected_account: account}} = conn, _opts) do
    if Checks.available?(account) do
      conn
    else
      conn |> put_status(:not_found) |> json(%{message: "Workflows are not available for this account."}) |> halt()
    end
  end
end
