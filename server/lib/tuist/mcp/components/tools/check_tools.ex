defmodule Tuist.MCP.Components.Tools.CheckTools do
  @moduledoc "What the workflow run tools share (`Tuist.Checks`)."

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Checks
  alias Tuist.Checks.Run
  alias Tuist.MCP.Authorization
  alias Tuist.MCP.Tool, as: MCPTool

  def account_properties do
    %{
      "account_handle" => %{"type" => "string", "description" => "The account handle (organization or user)."}
    }
  end

  @doc "The input of a tool that takes one run."
  def run_input_schema do
    %{
      "type" => "object",
      "properties" =>
        Map.put(account_properties(), "workflow_run_id", %{
          "type" => "string",
          "description" => "The id of the workflow run."
        }),
      "required" => ["account_handle", "workflow_run_id"],
      "additionalProperties" => false
    }
  end

  def output_schema(properties) do
    %{
      "type" => "object",
      "properties" => properties,
      "required" => Map.keys(properties),
      "additionalProperties" => false
    }
  end

  def run_schema do
    output_schema(%{
      "id" => %{"type" => "string"},
      "url" => %{"type" => "string"},
      "repository" => %{"type" => "string"},
      "status" => %{
        "type" => "string",
        "enum" => Run.statuses(),
        "description" => "skipped means the event starts no trigger."
      },
      "error" => %{"type" => ["string", "null"], "description" => "Why the run could not start its jobs."},
      "event" => %{"type" => "string", "enum" => Run.events()},
      "ref" => %{"type" => "string"},
      "revision" => %{"type" => "string", "description" => "The commit the jobs run on."},
      "base" => %{"type" => ["string", "null"]},
      "definition_revision" => %{"type" => "string", "description" => "The commit the triggers were read from."},
      "pull_request_number" => %{"type" => ["integer", "null"]},
      "plan_workflow_job_id" => %{
        "type" => ["integer", "null"],
        "description" => "The runner job that planned the run. Read its log when a run failed without jobs."
      },
      "inserted_at" => %{"type" => "string"},
      "finished_at" => %{"type" => ["string", "null"]},
      "jobs" => %{"type" => "array", "items" => job_schema()}
    })
  end

  defp job_schema do
    output_schema(%{
      "id" => %{"type" => "string"},
      "trigger" => %{"type" => "string"},
      "name" => %{"type" => "string"},
      "verb" => %{"type" => "string"},
      "target" => %{"type" => ["string", "null"]},
      "os" => %{"type" => "string"},
      "arch" => %{"type" => "string"},
      "status" => %{"type" => "string"},
      "error" => %{"type" => ["string", "null"]},
      "workflow_job_id" => %{
        "type" => ["integer", "null"],
        "description" => "Pass it to list_runner_job_logs to read the job's log."
      },
      "started_at" => %{"type" => ["string", "null"]},
      "finished_at" => %{"type" => ["string", "null"]}
    })
  end

  @doc "The account the subject may `:read` or `:update` runners of, when it has workflows."
  def authorize(arguments, assigns, action) do
    with {:ok, account} <- MCPTool.resolve_and_authorize_account(arguments, assigns, action, :runners) do
      if Checks.available?(account),
        do: {:ok, account},
        else: {:error, "Workflows are not available for this account."}
    end
  end

  @doc """
  `Checks.private_repositories/2` of the request. Only a token limited to some
  projects gets a list; anyone else reads all of them as far as the request
  does (`Tuist.MCP.Authorization.authorize_request/4`), which includes a Tuist
  operator calling through Atlas.
  """
  def private_repositories(assigns, account) do
    case MCPTool.authenticated_subject(assigns) do
      %AuthenticatedAccount{all_projects: false} = subject ->
        Checks.private_repositories(subject, account)

      _subject ->
        if Authorization.authorize_request(assigns, :read, account, :runners_check_logs), do: :all, else: []
    end
  end

  @doc "The run, when the subject may see it and, to `:update` it, act on its repository."
  def get_run(%{"workflow_run_id" => run_id} = arguments, assigns, action) do
    with {:ok, account} <- authorize(arguments, assigns, action),
         repositories = private_repositories(assigns, account),
         {:ok, run} <- Checks.get_run(account, run_id, private_repositories: repositories),
         true <- (action == :read or Checks.repository_permitted?(repositories, run.repository)) || {:error, :not_found} do
      {:ok, account, run}
    else
      {:error, :not_found} -> {:error, "The workflow run was not found."}
      {:error, _message} = error -> error
    end
  end

  @doc "The result of a tool that starts or changes a run."
  def run_result({:ok, %Run{id: id}}, account) do
    {:ok, run} = Checks.get_run(account, id)
    {:ok, %{run: Checks.serialize_run(run, account)}}
  end

  def run_result({:error, reason}, _account), do: {:error, Checks.error_message(reason)}

  def user_id(%{current_user: %User{id: id}}), do: id
  def user_id(%{current_subject: %User{id: id}}), do: id
  def user_id(%{current_subject: %AuthenticatedAccount{issued_by: %User{id: id}}}), do: id
  def user_id(_assigns), do: nil
end

defmodule Tuist.MCP.Components.Tools.ListCheckRuns do
  @moduledoc "List an account's workflow runs, newest first."

  use Tuist.MCP.Tool,
    name: "list_workflow_runs",
    title: "List Workflow Runs",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(Tuist.MCP.Components.Tools.CheckTools.account_properties(), %{
          "repository" => %{"type" => "string", "description" => "Only runs of this repository, such as acme/app."},
          "status" => %{
            "type" => "string",
            "enum" => Tuist.Checks.Run.statuses(),
            "description" => "Only runs with this status."
          },
          "page_size" => %{
            "type" => "integer",
            "minimum" => 1,
            "maximum" => 100,
            "description" => "The most runs to return (default 20)."
          },
          "after" => %{"type" => "string", "description" => "The next_cursor of the previous page."}
        }),
      "required" => ["account_handle"],
      "additionalProperties" => false
    },
    output_schema:
      Tuist.MCP.Components.Tools.CheckTools.output_schema(%{
        "runs" => %{"type" => "array", "items" => Tuist.MCP.Components.Tools.CheckTools.run_schema()},
        "next_cursor" => %{"type" => ["string", "null"]}
      })

  alias Tuist.Checks
  alias Tuist.MCP.Components.Tools.CheckTools

  @impl EMCP.Tool
  def description,
    do:
      "List the runs of the triggers an account's repositories declare in their root struo.star, newest first, with each run's jobs. " <>
        "Pushes that started no trigger are left out."

  def execute(conn, arguments) do
    with {:ok, account} <- CheckTools.authorize(arguments, conn.assigns, :read) do
      {runs, cursor} =
        Checks.list_runs(account,
          private_repositories: CheckTools.private_repositories(conn.assigns, account),
          repository: arguments["repository"],
          status: arguments["status"],
          page_size: arguments["page_size"],
          after: arguments["after"]
        )

      {:ok, %{runs: Enum.map(runs, &Checks.serialize_run(&1, account)), next_cursor: cursor}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.GetCheckRun do
  @moduledoc "Get a workflow run and its jobs."

  use Tuist.MCP.Tool,
    name: "get_workflow_run",
    title: "Get Workflow Run",
    read_only_hint: true,
    schema: Tuist.MCP.Components.Tools.CheckTools.run_input_schema(),
    output_schema:
      Tuist.MCP.Components.Tools.CheckTools.output_schema(%{
        "run" => Tuist.MCP.Components.Tools.CheckTools.run_schema()
      })

  alias Tuist.Checks
  alias Tuist.MCP.Components.Tools.CheckTools

  @impl EMCP.Tool
  def description,
    do: "Get a workflow run's status and jobs. Read a job's log with list_runner_job_logs and its workflow_job_id."

  def execute(conn, arguments) do
    with {:ok, account, run} <- CheckTools.get_run(arguments, conn.assigns, :read) do
      {:ok, %{run: Checks.serialize_run(run, account)}}
    end
  end
end

defmodule Tuist.MCP.Components.Tools.StartCheckRun do
  @moduledoc "Start the triggers a manual or schedule event matches."

  use Tuist.MCP.Tool,
    name: "start_workflow_run",
    title: "Start Workflow Run",
    read_only_hint: false,
    destructive_hint: false,
    schema: %{
      "type" => "object",
      "properties" =>
        Map.merge(Tuist.MCP.Components.Tools.CheckTools.account_properties(), %{
          "repository" => %{"type" => "string", "description" => "The GitHub repository, such as acme/app."},
          "event" => %{
            "type" => "string",
            "enum" => ["manual", "schedule"],
            "description" => "The Struo event whose triggers start. Defaults to manual."
          },
          "ref" => %{
            "type" => "string",
            "description" => "A full ref, such as refs/heads/main. Defaults to the default branch."
          },
          "revision" => %{
            "type" => "string",
            "pattern" => "^[0-9a-f]{40}$",
            "description" => "A pushed commit. Defaults to the branch's head."
          },
          "idempotency_key" => %{
            "type" => "string",
            "minLength" => 1,
            "maxLength" => 200,
            "description" => "Retrying with the same key returns the first run."
          }
        }),
      "required" => ["account_handle", "repository"],
      "additionalProperties" => false
    },
    output_schema:
      Tuist.MCP.Components.Tools.CheckTools.output_schema(%{
        "run" => Tuist.MCP.Components.Tools.CheckTools.run_schema()
      })

  alias Tuist.Checks
  alias Tuist.MCP.Components.Tools.CheckTools

  @impl EMCP.Tool
  def description,
    do:
      "Run the triggers a repository's root struo.star declares for the manual or schedule event, at a pushed commit. " <>
        "Follow it with get_workflow_run. It uses the account's runner minutes."

  def execute(conn, arguments) do
    with {:ok, account} <- CheckTools.authorize(arguments, conn.assigns, :update) do
      account
      |> Checks.start_requested_run(
        %{
          repository: arguments["repository"],
          event: arguments["event"],
          ref: arguments["ref"],
          revision: arguments["revision"],
          idempotency_key: arguments["idempotency_key"],
          created_by_user_id: CheckTools.user_id(conn.assigns)
        },
        private_repositories: CheckTools.private_repositories(conn.assigns, account)
      )
      |> CheckTools.run_result(account)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.CancelCheckRun do
  @moduledoc "Cancel a workflow run and its unfinished jobs."

  use Tuist.MCP.Tool,
    name: "cancel_workflow_run",
    title: "Cancel Workflow Run",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.MCP.Components.Tools.CheckTools.run_input_schema(),
    output_schema:
      Tuist.MCP.Components.Tools.CheckTools.output_schema(%{
        "run" => Tuist.MCP.Components.Tools.CheckTools.run_schema()
      })

  alias Tuist.Checks
  alias Tuist.MCP.Components.Tools.CheckTools

  @impl EMCP.Tool
  def description, do: "Cancel a workflow run and its unfinished jobs. A finished run is returned unchanged."

  def execute(conn, arguments) do
    with {:ok, account, run} <- CheckTools.get_run(arguments, conn.assigns, :update) do
      run
      |> Checks.cancel_run(actor: Tuist.MCP.Tool.authenticated_subject(conn.assigns))
      |> CheckTools.run_result(account)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.RerunCheckRun do
  @moduledoc "Start a new run of a workflow run's event at the same commits."

  use Tuist.MCP.Tool,
    name: "rerun_workflow_run",
    title: "Rerun Workflow Run",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.MCP.Components.Tools.CheckTools.run_input_schema(),
    output_schema:
      Tuist.MCP.Components.Tools.CheckTools.output_schema(%{
        "run" => Tuist.MCP.Components.Tools.CheckTools.run_schema()
      })

  alias Tuist.Checks
  alias Tuist.MCP.Components.Tools.CheckTools

  @impl EMCP.Tool
  def description,
    do: "Start a new run of the same event at the same commits as a workflow run. It uses the account's runner minutes."

  def execute(conn, arguments) do
    with {:ok, account, run} <- CheckTools.get_run(arguments, conn.assigns, :update) do
      run |> Checks.rerun(Tuist.MCP.Tool.authenticated_subject(conn.assigns)) |> CheckTools.run_result(account)
    end
  end
end
