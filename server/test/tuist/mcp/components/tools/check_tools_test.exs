defmodule Tuist.MCP.Components.Tools.CheckToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Checks.Run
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
    assert %{created_by_user_id: ^user_id} = Tuist.Repo.get!(Run, id)

    run = Map.put(handles, "workflow_run_id", id)
    assert %{"structuredContent" => %{"runs" => [%{"id" => ^id}]}} = ListCheckRuns.call(conn, handles)
    assert %{"structuredContent" => %{"run" => %{"id" => ^id, "jobs" => []}}} = GetCheckRun.call(conn, run)
    assert %{"structuredContent" => %{"run" => %{"status" => "cancelled"}}} = CancelCheckRun.call(conn, run)

    assert %{"structuredContent" => %{"run" => %{"id" => rerun, "status" => "planning"}}} =
             RerunCheckRun.call(conn, run)

    assert rerun != id
    assert %{"isError" => true} = GetCheckRun.call(conn, %{run | "workflow_run_id" => UUIDv7.generate()})
  end

  test "a runner credential cannot inherit its issuer's secret access", %{conn: conn, handles: handles, user: user} do
    {:ok, run} =
      Tuist.Checks.start_run(user.account, %{
        repository: "acme/app",
        event: "vcs.ref_changed",
        ref: "refs/heads/main",
        revision: @sha,
        definition_revision: @sha,
        trusted: true,
        idempotency_key: "push"
      })

    subject = %AuthenticatedAccount{
      account: user.account,
      all_projects: true,
      issued_by: user,
      scopes: ["account:runners:write"],
      token_id: Ecto.UUID.generate()
    }

    conn = conn |> assign(:current_subject, subject) |> assign(:current_user, user)
    args = Map.put(handles, "workflow_run_id", run.id)
    assert %{"structuredContent" => %{"run" => %{"status" => "cancelled"}}} = CancelCheckRun.call(conn, args)
    assert %{"isError" => true} = RerunCheckRun.call(conn, args)
    assert [%{action: "cancelled", resource_id: id, actor: actor}] = Tuist.Accounts.Audit.list(user.account)
    assert id == run.id
    assert actor["token_id"] == subject.token_id
    assert actor["issued_by_user_id"] == user.id

    {:ok, manual} = Tuist.Checks.start_requested_run(user.account, %{repository: "acme/app", revision: @sha})

    assert %{"structuredContent" => %{"run" => %{"id" => id}}} =
             RerunCheckRun.call(conn, %{args | "workflow_run_id" => manual.id})

    rerun = Tuist.Repo.get!(Run, id)
    refute rerun.trusted
    assert {rerun.created_by_token_id, rerun.created_by_user_id} == {subject.token_id, user.id}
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

  test "public readers see only confirmed public runs before pagination", %{conn: conn, handles: handles, user: user} do
    account = user.account |> Ecto.Changeset.change(visibility: :public) |> Tuist.Repo.update!()
    attrs = %{repository: "acme/app", revision: @sha}
    {:ok, %{id: public_id}} = Tuist.Checks.start_requested_run(account, attrs)

    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => false, "visibility" => "internal", "full_name" => name, "default_branch" => "main"}}
    end)

    {:ok, %{id: internal_id}} = Tuist.Checks.start_requested_run(account, attrs)
    reader = assign(conn, :current_subject, AccountsFixtures.user_fixture(preload: [:account]))
    run = Map.put(handles, "workflow_run_id", internal_id)
    assert %{"structuredContent" => %{"run" => %{"id" => ^internal_id}}} = GetCheckRun.call(conn, run)
    assert %{"isError" => true} = GetCheckRun.call(reader, run)

    assert %{"structuredContent" => %{"runs" => [%{"id" => ^public_id}], "next_cursor" => nil}} =
             ListCheckRuns.call(reader, Map.put(handles, "page_size", 1))
  end

  test "a token limited to some projects reaches only their repositories' runs", %{
    conn: conn,
    handles: handles,
    user: user
  } do
    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => name != "acme/docs", "full_name" => name, "default_branch" => "main"}}
    end)

    stub(Tuist.GitHub.App, :create_scoped_installation_token, fn _, _, _ -> {:ok, "fixture"} end)

    web =
      ProjectsFixtures.project_fixture(account_id: user.account.id, vcs_connection: [repository_full_handle: "acme/web"])

    {:ok, app} = Tuist.Checks.start_requested_run(user.account, %{repository: "acme/app", revision: @sha})
    {:ok, %{id: web_id}} = Tuist.Checks.start_requested_run(user.account, %{repository: "acme/web", revision: @sha})
    {:ok, %{id: docs_id}} = Tuist.Checks.start_requested_run(user.account, %{repository: "acme/docs", revision: @sha})

    subject = %AuthenticatedAccount{
      account: user.account,
      all_projects: false,
      project_ids: [web.id],
      scopes: ["account:runners:write"],
      token_id: Ecto.UUID.generate()
    }

    conn = assign(conn, :current_subject, subject)
    app_run = Map.put(handles, "workflow_run_id", app.id)

    docs_run = %{app_run | "workflow_run_id" => docs_id}

    assert %{"structuredContent" => %{"runs" => [%{"id" => ^docs_id}, %{"id" => ^web_id}]}} =
             ListCheckRuns.call(conn, handles)

    assert %{"structuredContent" => %{"run" => %{"id" => ^docs_id}}} = GetCheckRun.call(conn, docs_run)
    assert %{"isError" => true} = CancelCheckRun.call(conn, docs_run)
    assert %{"isError" => true} = RerunCheckRun.call(conn, docs_run)

    assert %{"structuredContent" => %{"run" => %{"id" => ^web_id}}} =
             GetCheckRun.call(conn, %{app_run | "workflow_run_id" => web_id})

    assert %{"isError" => true} = GetCheckRun.call(conn, app_run)
    assert %{"isError" => true} = CancelCheckRun.call(conn, app_run)
    assert %{"isError" => true} = RerunCheckRun.call(conn, app_run)

    assert %{"isError" => true} =
             StartCheckRun.call(conn, Map.merge(handles, %{"repository" => "acme/app", "revision" => @sha}))

    assert %{status: "planning"} = Tuist.Repo.get!(Run, app.id)
  end

  test "someone outside the account can't start or read runs", %{conn: conn, handles: handles} do
    conn = assign(conn, :current_subject, AccountsFixtures.user_fixture(preload: [:account]))

    assert %{"isError" => true} =
             StartCheckRun.call(conn, Map.merge(handles, %{"repository" => "acme/app", "revision" => @sha}))

    assert %{"isError" => true} = ListCheckRuns.call(conn, handles)
  end
end
