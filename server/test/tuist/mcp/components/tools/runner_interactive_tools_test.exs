defmodule Tuist.MCP.Components.Tools.RunnerInteractiveToolsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Environment
  alias Tuist.MCP.Components.Tools.RunnerInteractiveTools
  alias Tuist.MCP.Components.Tools.RunRunnerJobCommand
  alias Tuist.Repo
  alias Tuist.Runners.APIJobs.Job
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.ShellCommands
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    member = AccountsFixtures.user_fixture(preload: [:account])
    viewer = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)
    Accounts.add_user_to_organization(viewer, organization, role: :viewer)
    account = organization.account

    stub(Environment, :runners_available?, fn -> true end)

    stub(Jobs, :get_for_account, fn account_id, 42 when account_id == account.id ->
      {:ok, job(account, %{})}
    end)

    Logger.put_module_level(RunnerInteractiveTools, :info)
    on_exit(fn -> Logger.delete_module_level(RunnerInteractiveTools) end)

    %{account: account, member: member, viewer: viewer}
  end

  defp job(account, attrs) do
    Map.merge(
      %{
        account_id: account.id,
        workflow_job_id: 42,
        fleet_name: "macos-xcode-26-5",
        status: "running",
        pod_name: "tuist-macos-runner-1"
      },
      attrs
    )
  end

  defp args(account, extra), do: Map.merge(%{"account_handle" => account.name, "workflow_job_id" => 42}, extra)

  defp error_text(%{"isError" => true, "content" => [%{"text" => text}]}), do: text

  describe "run_runner_job_command" do
    test "runs the command as the member and logs the call and its outcome without the command", context do
      %{account: account, member: member} = context

      expect(ShellCommands, :run, fn job, ^account, ^member, "cat $SECRET_FILE", opts ->
        assert job.workflow_job_id == 42
        assert opts[:timeout_ms] == 5000
        opts[:on_start].(%{id: "5f0c6d1e-0000-4000-8000-000000000001"})
        {:ok, %{exit_status: 7, output: "hi\n", output_truncated: false, timed_out: false}}
      end)

      conn = %Plug.Conn{assigns: %{current_user: member}}

      log =
        capture_log([level: :info], fn ->
          result =
            RunRunnerJobCommand.call(conn, args(account, %{"command" => "cat $SECRET_FILE", "timeout_seconds" => 5}))

          assert result["structuredContent"] == %{
                   "workflow_job_id" => 42,
                   "exit_status" => 7,
                   "output" => "hi\n",
                   "output_truncated" => false,
                   "timed_out" => false
                 }
        end)

      # sha256("cat $SECRET_FILE"), computed outside the code under test.
      assert log =~
               "runners: mcp exec in job 42 of account #{account.id} by user #{member.id}: command sha256 " <>
                 "f76ecaae1376904eae6c40a7d58cc1e8da442f4ed15c0280d73d36820e48c584 (16 bytes)"

      assert log =~
               ~r/runners: mcp exec in job 42 of account #{account.id} by user #{member.id} finished in shell session 5f0c6d1e-0000-4000-8000-000000000001 after \d+ ms: exit status 7/

      refute log =~ "SECRET_FILE"
    end

    test "refuses a viewer without reaching the job", %{account: account, viewer: viewer} do
      reject(&ShellCommands.run/5)
      conn = %Plug.Conn{assigns: %{current_user: viewer}}

      assert error_text(RunRunnerJobCommand.call(conn, args(account, %{"command" => "true"}))) =~
               "You do not have access"
    end

    test "refuses an account token", %{account: account} do
      reject(&ShellCommands.run/5)
      token = %AuthenticatedAccount{account: account, scopes: ["account:runners:write"], all_projects: true}
      conn = %Plug.Conn{assigns: %{current_subject: token}}

      assert error_text(RunRunnerJobCommand.call(conn, args(account, %{"command" => "true"}))) =~
               "You do not have access"
    end

    test "refuses a remote build that receives the account's secrets, and no other job", context do
      %{account: account, member: member} = context
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      conn = %Plug.Conn{assigns: %{current_user: member}}

      expect(ShellCommands, :run, 2, fn _job, _account, _user, "env", _opts ->
        {:ok, %{exit_status: 0, output: "", output_truncated: false, timed_out: false}}
      end)

      run = fn -> RunRunnerJobCommand.call(conn, args(account, %{"command" => "env"})) end

      # A CI job, such as GitHub Actions', isn't a remote build.
      assert run.()["structuredContent"]["exit_status"] == 0

      Repo.insert!(%Job{
        workflow_job_id: 42,
        account_id: account.id,
        name: "build App",
        repository: "acme/app",
        repository_url: "https://github.com/acme/app.git",
        commit_sha: "abc123"
      })

      build =
        Repo.insert!(%RemoteBuild{
          workflow_job_id: 42,
          account_id: account.id,
          project_id: project.id,
          action: "build",
          scheme: "App",
          receives_secrets: true
        })

      assert error_text(run.()) =~ "code: holds_secrets"

      build |> Ecto.Changeset.change(receives_secrets: false) |> Repo.update!()
      assert run.()["structuredContent"]["exit_status"] == 0
    end

    test "refuses a check job that received the account's secrets, or still may", context do
      %{account: account, member: member} = context
      conn = %Plug.Conn{assigns: %{current_user: member}}
      result = {:ok, %{exit_status: 0, output: "", output_truncated: false, timed_out: false}}
      stub(ShellCommands, :run, fn _job, _account, _user, "env", _opts -> result end)

      for {status, trusted?, plans?, delivered?, allowed?} <- [
            {"claimed", true, false, false, false},
            {"claimed", false, false, false, true},
            {"running", true, false, true, false},
            {"running", true, false, false, true},
            {"running", false, true, false, false}
          ] do
        stub(Jobs, :get_for_account, fn _account_id, 42 -> {:ok, job(account, %{status: status})} end)
        stub(Tuist.Checks, :trusted_job?, fn 42 -> trusted? end)
        stub(Tuist.Checks, :plans_trusted_run?, fn 42 -> plans? end)
        stub(Tuist.Secrets, :delivered?, fn 42 -> delivered? end)
        response = RunRunnerJobCommand.call(conn, args(account, %{"command" => "env"}))

        if allowed?,
          do: assert(response["structuredContent"]["exit_status"] == 0),
          else: assert(error_text(response) =~ "code: holds_secrets")
      end
    end

    test "refuses a job that is no longer running", %{account: account, member: member} do
      stub(Jobs, :get_for_account, fn _account_id, 42 -> {:ok, job(account, %{status: "completed"})} end)
      reject(&ShellCommands.run/5)
      conn = %Plug.Conn{assigns: %{current_user: member}}

      assert error_text(RunRunnerJobCommand.call(conn, args(account, %{"command" => "true"}))) =~
               "code: job_not_running"
    end
  end
end
