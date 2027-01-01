defmodule TuistWeb.API.ChecksControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Environment
  alias Tuist.GitHub.App
  alias Tuist.GitHub.Client
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Dispatch
  alias Tuist.Sandboxes.RepositorySetups
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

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

    conn = put_req_header(conn, "content-type", "application/json")

    %{
      anonymous: conn,
      conn: Authentication.put_current_user(conn, user),
      user: user,
      account: user.account,
      url: "/api/accounts/#{user.account.name}/workflows"
    }
  end

  test "starts, reads, cancels and reruns a run", %{conn: conn, url: url, account: account} do
    run =
      conn |> post("#{url}/runs", %{repository: "acme/app", revision: @sha, idempotency_key: "k"}) |> json_response(201)

    assert %{"status" => "planning", "event" => "manual", "revision" => @sha, "jobs" => []} = run

    assert %{"id" => id} =
             conn
             |> post("#{url}/runs", %{repository: "acme/app", revision: @sha, idempotency_key: "k"})
             |> json_response(201)

    assert id == run["id"]

    Repo.insert!(%Job{
      run_id: id,
      trigger: "ci",
      position: 0,
      verb: "test",
      target: "//app:tests",
      configuration: %{"os" => "linux", "arch" => "x86_64"}
    })

    assert %{"jobs" => [%{"name" => "test //app:tests", "status" => "queued", "os" => "linux"}]} =
             conn |> get("#{url}/runs/#{id}") |> json_response(200)

    assert %{"runs" => [%{"id" => ^id}], "next_cursor" => nil} = conn |> get("#{url}/runs") |> json_response(200)
    assert %{"runs" => []} = conn |> get("#{url}/runs?status=passed") |> json_response(200)
    assert %{"runs" => []} = conn |> get("#{url}/runs?repository=acme/web") |> json_response(200)

    assert %{"status" => "cancelled"} = conn |> post("#{url}/runs/#{id}/cancel") |> json_response(200)
    assert %{"id" => rerun, "status" => "planning"} = conn |> post("#{url}/runs/#{id}/rerun") |> json_response(201)
    assert rerun != id
    assert {:ok, %{revision: @sha}} = Checks.get_run(account, rerun)
  end

  test "rejects malformed requests and unknown runs", %{conn: conn, url: url} do
    assert conn |> post("#{url}/runs", %{}) |> json_response(400)
    assert conn |> post("#{url}/runs", %{repository: "acme/app", revision: "main"}) |> json_response(400)

    assert conn
           |> post("#{url}/runs", %{repository: "acme/app", event: "vcs.ref_changed", revision: @sha})
           |> json_response(400)

    assert conn |> get("#{url}/runs/#{UUIDv7.generate()}") |> json_response(404)
    assert conn |> get("#{url}/runs/nonsense") |> json_response(404)
  end

  test "an account without the :ci flag has no checks", %{conn: conn, url: url} do
    stub(FunWithFlags, :enabled?, fn
      :ci, _opts -> false
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    assert conn |> get("#{url}/runs") |> json_response(404)
    assert conn |> post("#{url}/runs", %{repository: "acme/app", revision: @sha}) |> json_response(404)
  end

  test "outsiders can't use an account's checks", %{anonymous: anonymous, url: url} do
    outsider = Authentication.put_current_user(anonymous, AccountsFixtures.user_fixture(preload: [:account]))
    assert outsider |> get("#{url}/runs") |> json_response(403)
    assert outsider |> post("#{url}/runs", %{repository: "acme/app", revision: @sha}) |> json_response(403)
  end

  test "a public account's readers can read runs but not start or cancel them", %{
    anonymous: anonymous,
    url: url,
    account: account
  } do
    account |> Ecto.Changeset.change(visibility: :public) |> Repo.update!()
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    reader = Authentication.put_current_user(anonymous, AccountsFixtures.user_fixture(preload: [:account]))
    assert reader |> get("#{url}/runs/#{run.id}") |> json_response(200)
    assert reader |> post("#{url}/runs", %{repository: "acme/app", revision: @sha}) |> json_response(403)
    assert reader |> post("#{url}/runs/#{run.id}/cancel") |> json_response(403)
    assert reader |> post("#{url}/runs/#{run.id}/rerun") |> json_response(403)
  end

  test "a public account keeps private repository checks out of public reads", %{
    anonymous: anonymous,
    conn: owner,
    account: account,
    url: url
  } do
    account = account |> Ecto.Changeset.change(visibility: :public) |> Repo.update!()

    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => true, "full_name" => name, "default_branch" => "main"}}
    end)

    stub(App, :create_scoped_installation_token, fn _, _, _ -> {:ok, "fixture"} end)
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    payload = JSON.decode!(APIJobs.get_job(run.plan_workflow_job_id).payload)
    plan = %{"workflows" => %{"diagnostics" => [%{"message" => "struo.star:1: internal_rule"}]}}
    assert {:ok, _} = Checks.receive_plan(payload["secrets"]["TUIST_CHECKS_TOKEN"], plan)
    assert :ok = Checks.advance(run.id)
    path = "#{url}/runs/#{run.id}"
    assert %{"error" => "struo.star:1: internal_rule"} = owner |> get(path) |> json_response(200)

    assert anonymous |> get("#{url}/runs") |> json_response(401)
    assert anonymous |> get(path) |> json_response(401)
    reader = Authentication.put_current_user(anonymous, AccountsFixtures.user_fixture(preload: [:account]))
    assert %{"runs" => []} = reader |> get("#{url}/runs") |> json_response(200)
    assert reader |> get(path) |> json_response(404)
  end

  test "a token limited to some projects reaches only their repositories' runs", %{
    anonymous: anonymous,
    account: account,
    url: url
  } do
    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => name != "acme/docs", "full_name" => name, "default_branch" => "main"}}
    end)

    stub(App, :create_scoped_installation_token, fn _, _, _ -> {:ok, "fixture"} end)
    web = ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "Acme/Web"])
    {:ok, app_run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    {:ok, web_run} = Checks.start_requested_run(account, %{repository: "acme/web", revision: @sha})
    {:ok, docs_run} = Checks.start_requested_run(account, %{repository: "acme/docs", revision: @sha})

    {:ok, {_token, value}} =
      Tuist.Accounts.create_account_token(%{
        account: account,
        scopes: ["account:runners:write"],
        name: "web",
        all_projects: false,
        project_ids: [web.id]
      })

    token = put_req_header(anonymous, "authorization", "Bearer #{value}")
    job = &"/api/accounts/#{account.name}/runners/jobs/#{&1.plan_workflow_job_id}"
    logs = &"#{job.(&1)}/logs"
    {web_id, docs_id} = {web_run.id, docs_run.id}

    assert %{"runs" => [%{"id" => ^docs_id}, %{"id" => ^web_id}]} = token |> get("#{url}/runs") |> json_response(200)
    assert token |> get(logs.(docs_run)) |> json_response(404)
    assert token |> post("#{url}/runs/#{docs_run.id}/cancel") |> json_response(404)
    assert token |> post("#{job.(app_run)}/cancel") |> json_response(404)
    assert token |> get("#{url}/runs/#{web_run.id}") |> json_response(200)
    assert token |> get(logs.(web_run)) |> json_response(200)
    assert token |> get("#{url}/runs/#{app_run.id}") |> json_response(404)
    assert token |> get(logs.(app_run)) |> json_response(404)
    assert token |> post("#{url}/runs/#{app_run.id}/cancel") |> json_response(404)
    assert token |> post("#{url}/runs/#{app_run.id}/rerun") |> json_response(404)
    assert token |> post("#{url}/runs", %{repository: "acme/app", revision: @sha}) |> json_response(400)
    assert {:ok, %{status: "planning"}} = Checks.get_run(account, app_run.id)

    [app_job, web_job] =
      for {run, id} <- [{app_run, 71}, {web_run, 72}] do
        Repo.insert!(%Job{
          run_id: run.id,
          trigger: "ci",
          position: 0,
          verb: "test",
          target: "//:t",
          configuration: %{},
          workflow_job_id: id
        })
      end

    subject = Authentication.authenticated_subject(get(token, "#{url}/runs"))
    refute Checks.job_permitted?(subject, account, app_job.workflow_job_id)
    assert Checks.job_permitted?(subject, account, web_job.workflow_job_id)
    assert token |> post("#{url}/runs", %{repository: "acme/web", revision: @sha}) |> json_response(201)
  end

  test "the planning job's endpoint takes only its token", %{anonymous: conn} do
    assert conn |> post("/api/internal/checks/plan", %{}) |> json_response(401)

    assert conn
           |> put_req_header("authorization", "Bearer nope")
           |> post("/api/internal/checks/plan", %{})
           |> json_response(401)
  end
end
