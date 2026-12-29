defmodule Tuist.BazelMigrations.Executor.SandboxTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.BazelMigrations.BazelMigration
  alias Tuist.BazelMigrations.Executor
  alias Tuist.BazelMigrations.GitHubApp
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Authentication

  @token "chatgpt-access-token-of-the-requester"

  setup do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    requester = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: requester, preload: [:account])
    other = AccountsFixtures.user_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(other, organization, role: :user)
    account = organization.account

    migration =
      Repo.insert!(%BazelMigration{
        account_id: account.id,
        user_id: requester.id,
        repository: "acme/private-engine",
        base_branch: "main",
        project_name: "engine",
        status: "running",
        consented_at: DateTime.utc_now(:second)
      })

    test = self()
    stub(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
    stub(Capacity, :place, fn _sandbox, _filter -> {:ok, "node-a"} end)
    stub(Capacity, :place, fn _sandbox, _filter, _opts -> {:ok, "node-a"} end)

    stub(Nodes, :call, fn
      "node-a", "create", _args, _opts ->
        {:ok, %{"template_tag" => "sha-1"}}

      "node-a", "exec", %{env: env} = args, opts ->
        send(test, {:exec, args[:cmd], env})

        if Map.has_key?(env || %{}, "TUIST_STDOUT_OFFSET"),
          do: opts[:on_stream] && opts[:on_stream].({:stdout, "exited 0 0 0 -\n"})

        {:ok, %{"exit_code" => 0}}

      "node-a", _op, _args, _opts ->
        {:ok, %{}}
    end)

    # The checkout's token is out of scope: the sandbox exists before it.
    stub(GitHubApp, :git_env, fn _repository -> {:error, :no_installation} end)
    {:error, :no_installation} = Executor.Sandbox.prepare(migration, :agent, [])
    sandbox = Sandboxes.get_sandbox_by_id(migration.id)
    workspace = %{sandbox: sandbox, repo: "/var/tmp/tuist-bazel/repo", work: "/w", skill: "/s"}

    # What `RunMigration` runs: the agent, with the requester's token in its environment.
    {:ok, 0} = Executor.Sandbox.run(workspace, ["codex", "exec", "migrate"], env: [{"ACCESS_TOKEN", @token}])

    %{account: account, other: other, requester: requester, migration: migration, sandbox: sandbox}
  end

  defp as(user), do: build_conn() |> Authentication.put_current_user(user) |> json()

  defp token(account),
    do:
      build_conn()
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:sandboxes:write"]})
      |> json()

  defp json(conn), do: put_req_header(conn, "content-type", "application/json")

  test "the agent's command still gets the requester's token, in a sandbox tied to its run",
       %{migration: migration, sandbox: sandbox} do
    assert sandbox.bazel_migration_id == migration.id
    refute Sandboxes.member_sandbox?(sandbox)
    assert_received {:exec, _cmd, %{"ACCESS_TOKEN" => @token, "TUIST_COMMAND" => "exec 'codex' 'exec' 'migrate'"}}
  end

  test "no member, the requester included, lists the run's sandbox or reaches inside it",
       %{account: account, other: other, requester: requester, sandbox: sandbox} do
    for user <- [other, requester] do
      assert %{"sandboxes" => listed} =
               user |> as() |> get(~p"/api/accounts/#{account.name}/sandboxes") |> json_response(:ok)

      refute sandbox.id in Enum.map(listed, & &1["id"])

      user
      |> as()
      |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/exec", %{command: "cat /proc/*/environ"})
      |> json_response(:not_found)

      # SSH and port URLs look the sandbox up by its id alone.
      assert {:error, :creator_only} = Ports.authorize(user, sandbox)
    end

    refute_received {:exec, ["/bin/bash", "-lc", "cat /proc/*/environ"], _env}
  end

  test "an account:sandboxes:write token doesn't reach inside the run's sandbox", %{account: account, sandbox: sandbox} do
    account
    |> token()
    |> post(~p"/api/accounts/#{account.name}/sandboxes/#{sandbox.id}/exec", %{command: "cat /proc/*/environ"})
    |> json_response(:not_found)

    refute_received {:exec, ["/bin/bash", "-lc", "cat /proc/*/environ"], _env}
  end

  test "a create through the account API can't hide a sandbox as a run's", %{account: account, migration: migration} do
    assert {:ok, sandbox} = Sandboxes.create_sandbox(account, %{platform: :linux, bazel_migration_id: migration.id})
    assert sandbox.bazel_migration_id == nil
  end

  test "releasing the agent's workspace deletes only its sandbox", %{migration: migration, sandbox: sandbox} do
    stub(GitHubApp, :git_env, fn _repository -> {:error, :no_installation} end)
    {:error, :no_installation} = Executor.Sandbox.prepare(migration, :validation, [])

    [validation] =
      Repo.all(from s in Sandbox, where: s.bazel_migration_id == ^migration.id and s.id != ^sandbox.id)

    assert :ok = Executor.Sandbox.release(migration, :agent)
    assert Sandboxes.get_sandbox_by_id(sandbox.id) == nil
    assert Sandboxes.get_sandbox_by_id(validation.id)
  end
end
