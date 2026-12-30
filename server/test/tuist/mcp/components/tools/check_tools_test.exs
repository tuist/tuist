defmodule Tuist.MCP.Components.Tools.CheckToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.MCP.Components.Tools.CancelCheckRun
  alias Tuist.MCP.Components.Tools.GetCheckRun
  alias Tuist.MCP.Components.Tools.ListCheckRuns
  alias Tuist.MCP.Components.Tools.RerunCheckRun
  alias Tuist.MCP.Components.Tools.StartCheckRun
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Dispatch
  alias Tuist.Sandboxes.RepositorySetups
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @sha String.duplicate("b", 40)

  setup %{conn: conn} do
    stub(Tuist.VCS, :installation_repository, fn _, name -> {:ok, %{id: 1, full_name: name}} end)
    stub(Environment, :runners_available?, fn -> true end)
    stub(Allowance, :exhausted?, fn _ -> false end)

    stub(Client, :get_repository, fn _, _ ->
      {:ok, %{"private" => false, "full_name" => "acme/app", "default_branch" => "main"}}
    end)

    stub(RepositorySetups, :config, fn _, _, _ -> {:ok, nil} end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool", requested_dispatch_label: label, platform: :linux, vcpus: 4, memory_gb: 16}}
    end)

    user = AccountsFixtures.user_fixture(preload: [:account])
    account_id = user.account.id

    # The flag cache is VM-wide, so enabling :ci for real would race other async tests.
    stub(FunWithFlags, :enabled?, fn
      :ci, [for: actor] -> actor.id == account_id
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    ProjectsFixtures.project_fixture(account_id: user.account.id, vcs_connection: [repository_full_handle: "acme/app"])

    %{
      conn: assign(conn, :current_subject, user),
      user: user,
      handles: %{"account_handle" => user.account.name}
    }
  end

  test "an agent starts a run, follows it, cancels it and reruns it", context do
    %{conn: conn, handles: handles, user: user} = context

    assert %{"structuredContent" => %{"run" => %{"id" => id, "status" => "planning", "event" => "manual"}}} =
             StartCheckRun.call(conn, Map.merge(handles, %{"repository" => "acme/app", "revision" => @sha}))

    user_id = user.id
    assert %{created_by_user_id: ^user_id} = Tuist.Repo.get!(Tuist.Checks.Run, id)

    run = Map.put(handles, "check_run_id", id)
    assert %{"structuredContent" => %{"runs" => [%{"id" => ^id}]}} = ListCheckRuns.call(conn, handles)
    assert %{"structuredContent" => %{"run" => %{"id" => ^id, "jobs" => []}}} = GetCheckRun.call(conn, run)
    assert %{"structuredContent" => %{"run" => %{"status" => "cancelled"}}} = CancelCheckRun.call(conn, run)

    assert %{"structuredContent" => %{"run" => %{"id" => rerun, "status" => "planning"}}} =
             RerunCheckRun.call(conn, run)

    assert rerun != id
    assert %{"isError" => true} = GetCheckRun.call(conn, %{run | "check_run_id" => UUIDv7.generate()})
  end

  test "an account without the :ci flag has no checks", %{conn: conn, handles: handles} do
    stub(FunWithFlags, :enabled?, fn
      :ci, _opts -> false
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    assert %{"isError" => true} = ListCheckRuns.call(conn, handles)

    assert %{"isError" => true} =
             StartCheckRun.call(conn, Map.merge(handles, %{"repository" => "acme/app", "revision" => @sha}))
  end

  test "someone outside the account can't start or read runs", %{conn: conn, handles: handles} do
    conn = assign(conn, :current_subject, AccountsFixtures.user_fixture(preload: [:account]))

    assert %{"isError" => true} =
             StartCheckRun.call(conn, Map.merge(handles, %{"repository" => "acme/app", "revision" => @sha}))

    assert %{"isError" => true} = ListCheckRuns.call(conn, handles)
  end
end
