defmodule Tuist.MCP.Components.Tools.RunnerInteractiveTools do
  @moduledoc false
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.ShellCommands
  alias Tuist.Sandboxes

  require Logger

  @max_output_bytes 65_536
  @default_timeout_seconds 30

  # The same permission as the dashboard terminal and VNC: both reach the
  # job's secrets. It needs a user, because a shell session is opened in a
  # user's name (`InteractiveSessions.request_shell/3`).
  def execute(conn, args) do
    with {:ok, account} <-
           MCPTool.resolve_and_authorize_account(args, conn.assigns, :interactive_access, :runners),
         {:runners, true} <- {:runners, Environment.runners_available?()},
         {:user, %User{} = user} <- {:user, conn.assigns[:current_user]},
         {:ok, job} <- Jobs.get_for_account(account.id, args["workflow_job_id"]),
         :ok <- requestable(job) do
      # Logged before it runs, like a sandbox guest action: the session row
      # records the user, and this line records the action and the client.
      Logger.info(
        "runners: mcp exec in job #{job.workflow_job_id} of account #{account.id} by " <>
          Sandboxes.guest_actor(MCPTool.authenticated_subject(conn.assigns), bearer(conn))
      )

      timeout_ms = Map.get(args, "timeout_seconds", @default_timeout_seconds) * 1000

      case ShellCommands.run(job, account, user, args["command"],
             timeout_ms: timeout_ms,
             max_output_bytes: @max_output_bytes
           ) do
        {:ok, result} -> {:ok, Map.put(result, :workflow_job_id, job.workflow_job_id)}
        {:error, reason} -> {:error, error_text(reason)}
      end
    else
      {:runners, false} -> {:error, "Runners are not enabled for this account."}
      {:user, _} -> {:error, "Reaching into a runner job needs a user's sign-in, not an account token."}
      {:error, :not_found} -> {:error, "Runner job not found: #{args["workflow_job_id"]}"}
      {:error, reason} when is_atom(reason) -> {:error, error_text(reason)}
      {:error, _message} = error -> error
    end
  end

  defp requestable(job) do
    cond do
      InteractiveSessions.shell_requestable?(job) -> :ok
      job.status in ["claimed", "running"] -> {:error, :unsupported_platform}
      true -> {:error, :job_not_running}
    end
  end

  defp bearer(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end

  defp error_text(:job_not_running),
    do: "code: job_not_running\nThe job is not claimed or running, so nothing runs to reach into."

  defp error_text(:unsupported_platform), do: "code: unsupported_platform\nCommands need a macOS or Linux runner job."

  defp error_text(:pod_unavailable), do: "code: pod_unavailable\nThe job has no runner VM yet. Try again shortly."

  defp error_text(:shell_in_use),
    do:
      "code: shell_in_use\nSomeone has a terminal open on this job. Try again after they close it, or ask them to run the command."

  defp error_text(:runner_unreachable),
    do:
      "code: runner_unreachable\nThe job's shell agent did not connect within 30 seconds. The VM may be overloaded or its runner image may predate interactive shells."

  defp error_text(reason) when reason in [:shell_exited, :runner_disconnected],
    do: "code: runner_disconnected\nThe job's shell went away, most likely because the job ended."

  defp error_text(reason), do: "code: failed\n#{inspect(reason)}"
end

defmodule Tuist.MCP.Components.Tools.RunRunnerJobCommand do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "run_runner_job_command",
    title: "Run Command in Runner Job",
    read_only_hint: false,
    untrusted_output: true,
    destructive_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle."},
        "workflow_job_id" => %{"type" => "integer", "description" => "The workflow job identifier."},
        "command" => %{
          "type" => "string",
          "minLength" => 1,
          "maxLength" => 16_384,
          "description" => "A bash script, run with /bin/bash as the job's user, with stdin from /dev/null."
        },
        "timeout_seconds" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 120,
          "description" => "How long the command may run before it is interrupted. Defaults to 30."
        }
      },
      "required" => ["account_handle", "workflow_job_id", "command"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "workflow_job_id" => %{"type" => "integer"},
        "exit_status" => %{
          "type" => ["integer", "null"],
          "description" => "The command's exit status; null when it timed out."
        },
        "output" => %{
          "type" => "string",
          "description" => "Its stdout and stderr together, the last 64 KiB when longer."
        },
        "output_truncated" => %{"type" => "boolean"},
        "timed_out" => %{"type" => "boolean"}
      },
      "required" => ["workflow_job_id", "exit_status", "output", "output_truncated", "timed_out"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Components.Tools.RunnerInteractiveTools
  alias Tuist.MCP.Tool

  @impl EMCP.Tool
  def description,
    do:
      "Run a bash command in a claimed or running CI runner job's VM, as the job's user, and return its exit status and output, such as to see why a job or a UI test is stuck: `ps`, `log show --last 2m`, `xcrun simctl list devices booted`. On macOS runners, `/opt/axe/axe describe-ui --udid <udid>` prints a booted simulator's on-screen UI as an accessibility tree, which tells what a UI test is looking at without a screenshot. The command reaches everything the job can, including its secrets, and can change the job's outcome, so run only what the user's task needs. Each call opens the job's interactive shell; it fails with `shell_in_use` while a person has a terminal open on the job, and after a person closes one it first waits up to 60 seconds for them to reconnect. The shell is hung up when the command returns, so don't leave processes running in the background. Every call is logged. Requires an account member with interactive runner access."

  @impl EMCP.Tool
  def call(conn, args) do
    with :ok <- Tool.validate_input(__MODULE__, args),
         {:ok, result} <- RunnerInteractiveTools.execute(conn, args) do
      Tool.json_response(result, __MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end
