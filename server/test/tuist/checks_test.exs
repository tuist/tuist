defmodule Tuist.ChecksTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import Mimic

  alias Tuist.Accounts.AccountToken
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Checks.Workers.AdvanceRunWorker
  alias Tuist.Checks.Workers.StartRunWorker
  alias Tuist.Environment
  alias Tuist.GitHub.App
  alias Tuist.GitHub.Client
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Sandboxes.Repositories
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Secrets
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @base String.duplicate("a", 40)
  @head String.duplicate("b", 40)
  @newer String.duplicate("c", 40)

  setup :verify_on_exit!

  setup do
    test_pid = self()

    stub(VCS, :installation_repository, fn _installation, name ->
      if String.downcase(name) == "acme/app",
        do: {:ok, %{id: 1, full_name: "acme/app"}},
        else: {:error, :repository_not_accessible}
    end)

    stub(Environment, :runners_available?, fn -> true end)
    stub(Environment, :github_app_configured?, fn -> true end)
    stub(Allowance, :exhausted?, fn _ -> false end)

    stub(Client, :get_repository, fn _installation, _repository ->
      {:ok, %{"id" => 1, "private" => false, "full_name" => "acme/app", "default_branch" => "main"}}
    end)

    stub(Client, :create_check_run, fn params ->
      send(test_pid, {:check, params})
      {:ok, %{"id" => 77}}
    end)

    stub(Client, :update_check_run, fn params ->
      send(test_pid, {:check, params})
      {:ok, %{"id" => 77}}
    end)

    stub(RepositorySetups, :config, fn _account, "acme/app", _kind -> {:ok, nil} end)
    stub(Repositories, :read_file, fn _account_id, "acme/app", "struo.star", _revision -> {:ok, "trigger()"} end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool", requested_dispatch_label: label, platform: :linux, vcpus: 4, memory_gb: 16}}
    end)

    admin = AccountsFixtures.user_fixture()
    %{account: account} = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    account_id = account.id

    # The flag cache is VM-wide, so enabling :ci for real would race other async tests.
    stub(FunWithFlags, :enabled?, fn
      :ci, [for: actor] -> actor.id == account_id
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    project =
      ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/app"])

    # The account's default profiles, so which one a job gets is up to each test.
    Repo.delete_all(from(p in Profile, where: p.account_id == ^account.id))
    Repo.insert!(%Profile{account_id: account.id, name: "linux", platform: :linux, vcpus: 4, memory_gb: 16})

    installation =
      Repo.preload(project, vcs_connection: :github_app_installation).vcs_connection.github_app_installation

    %{account: account, admin: admin, project: project, installation_id: installation.installation_id}
  end

  defp push(revision \\ @head, ref \\ "refs/heads/main") do
    {"push",
     %{
       "ref" => ref,
       "before" => @base,
       "after" => revision,
       "repository" => %{"full_name" => "acme/app", "default_branch" => "main"}
     }}
  end

  defp pull_request(revision \\ @head, opts \\ []) do
    {"pull_request",
     %{
       "action" => Keyword.get(opts, :action, "opened"),
       "number" => 7,
       "pull_request" => %{
         "head" => %{"sha" => revision, "repo" => %{"id" => Keyword.get(opts, :head_repository, 1)}},
         "base" => %{"sha" => @base, "ref" => Keyword.get(opts, :into, "main"), "repo" => %{"id" => 1}},
         "updated_at" => Keyword.get(opts, :at, "2026-12-01T10:00:00Z")
       },
       "changes" => Keyword.get(opts, :changes, %{}),
       "repository" => %{"full_name" => "acme/app"}
     }}
  end

  # Runs the worker a webhook enqueues, and returns the account's runs, newest
  # first. `current` is the pull request as GitHub has it by then.
  defp deliver({event, params}, %{account: account, installation_id: installation_id}, current \\ nil) do
    {_event, current} = current || {event, params}

    stub(Client, :get_pull_request, fn %{repository_full_handle: "acme/app", pr_number: 7} ->
      {:ok, current["pull_request"]}
    end)

    case StartRunWorker.args_from_webhook(event, params) do
      nil ->
        :ok

      args ->
        args = args |> Map.put("installation_id", String.to_integer(installation_id)) |> JSON.encode!() |> JSON.decode!()
        assert :ok = StartRunWorker.perform(%Oban.Job{args: args})
    end

    Repo.all(from(r in Run, where: r.account_id == ^account.id, order_by: [desc: r.id]))
  end

  defp payload(workflow_job_id), do: workflow_job_id |> APIJobs.get_job() |> Map.fetch!(:payload) |> JSON.decode!()

  defp entry(verb, target, overrides \\ %{}) do
    configuration = %{"os" => "linux", "arch" => "x86_64", "tokens" => [], "platform" => nil, "flags" => %{}}
    %{"verb" => verb, "target" => target, "configuration" => Map.merge(configuration, overrides)}
  end

  defp plan(triggers, started \\ nil) do
    started = started || Enum.map(triggers, &elem(&1, 0))

    %{
      "workflows" => %{
        "workflows" => for({id, _} <- triggers, do: %{"source" => "trigger", "id" => id, "started" => id in started}),
        "diagnostics" => []
      },
      "triggers" => %{"triggers" => for({id, invoke} <- triggers, do: %{"id" => id, "invoke" => invoke})}
    }
  end

  # Posts the plan as the planning job does, and completes that job.
  defp post_plan(run, plan) do
    token = payload(run.plan_workflow_job_id)["secrets"]["TUIST_CHECKS_TOKEN"]
    assert {:ok, _run} = Checks.receive_plan(token, plan)
    complete(run.plan_workflow_job_id, "success")
    drain()
    reload(run)
  end

  defp complete(workflow_job_id, conclusion), do: {:ok, _job} = Jobs.complete(workflow_job_id, conclusion)
  defp drain, do: Oban.drain_queue(queue: :checks, with_recursion: true)

  defp reload(run), do: Run |> Repo.get!(run.id) |> Repo.preload(:jobs)

  test "a push plans its commit, runs each invoked target on its own runner and passes", context do
    [run] = deliver(push(), context)
    assert %{status: "planning", event: "vcs.ref_changed", trusted: true, base: @base} = run

    planning = APIJobs.get_job(run.plan_workflow_job_id)
    assert planning.commit_sha == @head

    assert JSON.decode!(payload(run.plan_workflow_job_id)["env"]["TUIST_CHECKS_EVENT"]) == %{
             "event" => "vcs.ref_changed",
             "ref" => "refs/heads/main",
             "revision" => @head,
             "base" => @base
           }

    # `nightly` is declared but this event doesn't start it.
    run =
      post_plan(
        run,
        plan([{"ci", [entry("build", "//app"), entry("test", "//app:tests")]}, {"nightly", [entry("run", "//soak")]}], [
          "ci"
        ])
      )

    assert %{status: "running", jobs: [build, test]} = run
    assert {build.verb, build.target, build.trigger, build.status} == {"build", "//app", "ci", "queued"}
    assert test.target == "//app:tests"
    assert payload(build.workflow_job_id)["script"] =~ "'struo' 'build' '//app' '--config' 'os=linux'"

    Checks.job_started(build.workflow_job_id)
    assert %{status: "running", started_at: %DateTime{}} = Repo.get!(Job, build.id)

    complete(build.workflow_job_id, "success")
    drain()
    # One job is still queued.
    assert reload(run).status == "running"

    complete(test.workflow_job_id, "success")
    drain()
    assert %{status: "passed", finished_at: %DateTime{}} = reload(run)
    assert_received {:check, %{conclusion: "success"}}
  end

  test "one failed job fails the run, after the others finish", context do
    [run] = deliver(push(), context)
    %{jobs: [first, second]} = run = post_plan(run, plan([{"ci", [entry("build", "//a"), entry("build", "//b")]}]))

    complete(first.workflow_job_id, "failure")
    drain()
    assert reload(run).status == "running"

    complete(second.workflow_job_id, "success")
    drain()
    assert reload(run).status == "failed"
    assert_received {:check, %{conclusion: "failure", output: %{title: "1 of 2 targets failed"}}}
  end

  test "a pull request is planned from its base commit and never writes the cache", context do
    [run] = deliver(pull_request(), context)
    assert %{event: "vcs.change_proposed", trusted: false, pull_request_number: 7, ref: "refs/heads/main"} = run
    assert APIJobs.get_job(run.plan_workflow_job_id).commit_sha == @base

    %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
    runner_job = APIJobs.get_job(job.workflow_job_id)
    assert {runner_job.commit_sha, runner_job.ref} == {@head, "refs/pull/7/head"}

    {:ok, acquisition} = APIJobs.mint_acquisition(context.account.id, job.workflow_job_id)
    assert "tuist_" <> _ = acquisition["secrets"]["TUIST_TOKEN"]
    assert acquisition["env"]["STRUO_CACHE_READ_ONLY"] == "true"
    token = Repo.get!(AccountToken, Repo.get!(Job, job.id).token_id)
    assert "project:cache:read" in token.scopes
    refute Enum.any?(token.scopes, &String.contains?(&1, "cache:write"))

    # The token ends with the job.
    complete(job.workflow_job_id, "success")
    assert Repo.get(AccountToken, token.id) == nil
  end

  test "only a push to the default branch writes the cache", context do
    for {ref, writes} <- [{"refs/heads/main", true}, {"refs/heads/feature", false}, {"refs/tags/main", false}] do
      [run | _] = deliver(push(@head, ref), context)
      %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
      {:ok, _acquisition} = APIJobs.mint_acquisition(context.account.id, job.workflow_job_id)
      token = Repo.get!(AccountToken, Repo.get!(Job, job.id).token_id)
      assert {ref, "project:cache:write" in token.scopes} == {ref, writes}
      # Other repositories' jobs read the account's own cache.
      refute "account:cache:write" in token.scopes
    end
  end

  test "forks, deleted refs, irrelevant actions and other accounts' repositories start nothing", context do
    assert [] = deliver(pull_request(@head, head_repository: 2), context)
    assert [] = deliver(pull_request(@head, action: "labeled"), context)
    assert [] = deliver(push(String.duplicate("0", 40)), context)
    # Another account's installation delivers for a repository of the same name.
    assert [] = deliver(push(), %{context | installation_id: "999999999"})
  end

  test "an account without the :ci flag starts nothing", context do
    stub(FunWithFlags, :enabled?, fn
      :ci, _opts -> false
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    assert [] = deliver(push(), context)
    assert [] = deliver(pull_request(), context)

    assert {:error, :checks_unavailable} =
             Checks.start_requested_run(context.account, %{repository: "acme/app", revision: @head})
  end

  test "a commit without a struo.star starts nothing, and an unreadable one is tried again", context do
    # A pull request's triggers are its base's, so adding the file doesn't start any yet.
    stub(Repositories, :read_file, fn _, _, "struo.star", revision ->
      {:ok, if(revision == @head, do: "trigger()")}
    end)

    assert [] = deliver(pull_request(), context)
    assert [_run] = deliver(push(), context)

    stub(Repositories, :read_file, fn _, _, _, _ -> {:error, :unavailable} end)
    {event, params} = push(@newer)
    args = event |> StartRunWorker.args_from_webhook(params) |> Map.put("installation_id", context.installation_id)
    assert {:error, :unavailable} = StartRunWorker.perform(%Oban.Job{args: args})
  end

  test "a repository needs no project, and its jobs then get no token", context do
    Repo.delete!(context.project)
    [run] = deliver(push(), context)
    assert %{repository: "acme/app", trusted: true} = run
    %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))

    {:ok, acquisition} = APIJobs.mint_acquisition(context.account.id, job.workflow_job_id)
    refute Map.has_key?(acquisition["secrets"], "TUIST_TOKEN")
    assert acquisition["env"]["TUIST_URL"]
  end

  test "only the jobs of a push to the default branch receive the repository's vaults", context do
    %{account: account} = context
    stub(VCS, :installation_repository, fn _, "acme/app" -> {:ok, %{id: 1, full_name: "acme/app"}} end)
    actor = Secrets.actor(AccountsFixtures.user_fixture(), :dashboard)
    {:ok, vault} = Secrets.create_vault(account, "ci", actor)
    {:ok, vault} = Secrets.put_secret(vault, "NPM_TOKEN", "s3cret", actor)
    {:ok, _} = Secrets.connect(vault, "workflows", "acme/app", actor)

    for {event, receives?} <- [
          {push(), true},
          {push(@head, "refs/heads/feature"), false},
          {pull_request(), false}
        ] do
      [run | _] = deliver(event, context)
      {:ok, planning} = APIJobs.mint_acquisition(account.id, run.plan_workflow_job_id)
      refute Map.has_key?(planning["secrets"], "NPM_TOKEN")

      %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
      {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
      assert acquisition["secrets"]["NPM_TOKEN"] == if(receives?, do: "s3cret")
      assert acquisition["secrets"]["TUIST_TOKEN"]
      assert is_binary(acquisition["env"]["TUIST_SECRETS_NOTICE"]) == not receives?
      assert Checks.trusted_job?(job.workflow_job_id) == receives?
      refute acquisition["script"] =~ "s3cret"
    end

    # An authorized rerun of a push stays trusted.
    pushed = Repo.one!(from(r in Run, where: r.account_id == ^account.id and r.trusted))
    {:ok, rerun} = Checks.rerun(pushed, context.admin)
    %{jobs: [job]} = post_plan(rerun, plan([{"ci", [entry("build", "//app")]}]))
    {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
    assert acquisition["secrets"]["NPM_TOKEN"] == "s3cret"
  end

  for {scopes, expected} <- [{["account:runners:write"], 403}, {["account:runners:write", "account:secrets:write"], 201}] do
    test "trusted rerun with #{inspect(scopes)} after a vault is connected", %{account: account} = context do
      [original] = deliver(push(), context)
      # Model main reset to the parent of the pushed revision.
      stub(Client, :get_branch, fn _, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => @base}}} end)
      stub(Client, :compare_commits, fn %{base: @head, head: @base} -> {:ok, %{"status" => "behind"}} end)
      actor = Secrets.actor(context.admin, :dashboard)
      {:ok, vault} = Secrets.create_vault(account, "ci", actor)
      {:ok, vault} = Secrets.put_secret(vault, "TEST_VALUE", "fixture", actor)
      {:ok, _} = Secrets.connect(vault, "workflows", "acme/app", actor)

      {:ok, {token, value}} =
        Tuist.Accounts.create_account_token(%{
          account: account,
          scopes: unquote(scopes),
          name: "rerun",
          all_projects: true
        })

      url = "/api/accounts/#{account.name}/workflows/runs/#{original.id}/rerun"

      conn =
        Phoenix.ConnTest.build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer #{value}")
        |> Phoenix.ConnTest.dispatch(Tuist.Web.endpoint(), :post, url)

      assert conn.status == unquote(expected)

      if conn.status == 201 do
        rerun = Repo.get!(Run, JSON.decode!(conn.resp_body)["id"])
        assert rerun.revision == original.revision
        assert rerun.created_by_token_id == token.id
        %{jobs: [job]} = post_plan(rerun, plan([{"ci", [entry("build", "//app")]}]))
        {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
        assert acquisition["secrets"]["TEST_VALUE"] == "fixture"
        event = Repo.get_by!(Secrets.Event, workflow_job_id: job.workflow_job_id, type: "delivered")
        audit = Enum.find(Tuist.Accounts.Audit.list(account), &(&1.resource_id == rerun.id))
        assert {event.user_id, event.token_id, event.token_name} == {nil, token.id, token.name}
        assert audit.action == "rerun"
        assert audit.actor["token_id"] == token.id
        assert audit.metadata["original_run_id"] == original.id
      else
        assert [^original] = Repo.all(from r in Run, where: r.account_id == ^account.id)
      end
    end
  end

  test "a repository that took over another one's name gets neither its events nor its reruns", context do
    {event, params} = push()
    [run] = deliver({event, put_in(params, ["repository", "id"], 1)}, context)

    stub(Client, :get_repository, fn _, _ ->
      {:ok, %{"id" => 2, "private" => false, "full_name" => "acme/app", "default_branch" => "main"}}
    end)

    assert {:error, :unknown_repository} = Checks.rerun(run, context.admin)
    {event, params} = push(@newer)
    assert [%{id: id}] = deliver({event, put_in(params, ["repository", "id"], 1)}, context)
    assert id == run.id
  end

  test "a job's token covers the projects of its own repository only", context do
    ProjectsFixtures.project_fixture(
      account_id: context.account.id,
      vcs_connection: [repository_full_handle: "acme/other"]
    )

    [run] = deliver(push(), context)
    %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
    {:ok, _acquisition} = APIJobs.mint_acquisition(context.account.id, job.workflow_job_id)
    token = AccountToken |> Repo.get!(Repo.get!(Job, job.id).token_id) |> Repo.preload(:projects)
    assert Enum.map(token.projects, & &1.id) == [context.project.id]
  end

  test "an installation with its own webhook secret is only reached by deliveries it signed", context do
    installation = Repo.get_by!(GitHubAppInstallation, installation_id: context.installation_id)
    installation |> Ecto.Changeset.change(webhook_secret: "secret") |> Repo.update!()
    assert [] = deliver(push(), context)
  end

  test "a redelivered webhook starts nothing new", context do
    [run] = deliver(push(), context)
    assert [%{id: id}] = deliver(push(), context)
    assert id == run.id
  end

  test "a pull request's newer commit cancels its older run, and rerunning the older one spares the newer", context do
    [old] = deliver(pull_request(), context)
    %{jobs: [old_job]} = old = post_plan(old, plan([{"ci", [entry("build", "//app")]}]))

    [new, _old] = deliver(pull_request(@newer, action: "synchronize"), context)
    drain()
    assert reload(old).status == "cancelled"
    assert Repo.get!(Job, old_job.id).status == "cancelled"
    assert %WorkflowJob{status: "cancelled"} = Repo.get!(WorkflowJob, old_job.workflow_job_id)

    {:ok, rerun} = Checks.rerun(old, context.admin)
    assert {rerun.revision, rerun.base, rerun.pull_request_number} == {@head, @base, 7}
    assert reload(new).status == "planning"
  end

  test "a pull request whose base branch changed runs the new branch's triggers", context do
    [old] = deliver(pull_request(), context)

    # Its title was edited.
    assert [_old] = deliver(pull_request(@head, action: "edited", at: "2026-12-01T10:01:00Z"), context)

    changed = [action: "edited", into: "release", changes: %{"base" => %{}}, at: "2026-12-01T10:02:00Z"]
    assert [new, _old] = deliver(pull_request(@head, changed), context)
    assert {new.ref, new.status} == {"refs/heads/release", "planning"}
    assert reload(old).status == "cancelled"

    # A result for one branch must not pass for another's.
    drain()
    assert_received {:check, %{name: "tuist/workflows/release"}}
    assert_received {:check, %{name: "tuist/workflows/main"}}
  end

  test "a force-push back to an earlier commit runs it again", context do
    [first] = deliver(pull_request(), context)
    [_second, _first] = deliver(pull_request(@newer, action: "synchronize", at: "2026-12-01T10:01:00Z"), context)

    assert [third, second, _first] =
             deliver(pull_request(@head, action: "synchronize", at: "2026-12-01T10:02:00Z"), context)

    assert {third.revision, third.status} == {@head, "planning"}
    assert {reload(first).status, second.status} == {"cancelled", "cancelled"}
  end

  test "a late webhook never replaces the run of a newer commit", context do
    newer = pull_request(@newer, action: "synchronize")
    [run] = deliver(newer, context)
    assert [%{id: id, status: "planning"}] = deliver(pull_request(), context, newer)
    assert id == run.id

    # Both were current when they were read, and the older one is stored last.
    attrs = %{
      repository: "acme/app",
      event: "vcs.change_proposed",
      ref: "refs/heads/main",
      revision: @head,
      base: @base,
      definition_revision: @base,
      pull_request_number: 7
    }

    [older, newer] = Enum.sort([UUIDv7.generate(), UUIDv7.generate()])
    {:ok, newer} = Checks.start_run(context.account, Map.merge(attrs, %{id: newer, idempotency_key: "newer"}))
    {:ok, older} = Checks.start_run(context.account, Map.merge(attrs, %{id: older, idempotency_key: "older"}))
    assert {reload(newer).status, reload(older).status} == {"planning", "cancelled"}
  end

  test "the GitHub check ends in the run's final state, whichever worker reports it", context do
    [run] = deliver(pull_request(), context)
    {:ok, _run} = Checks.cancel_run(run)
    # Two are queued by now: the run's start and its end.
    drain()

    received = fn received, checks ->
      receive do
        {:check, check} -> received.(received, [check | checks])
      after
        0 -> checks
      end
    end

    assert [%{conclusion: "cancelled"} | _] = received.(received, [])
  end

  test "an account that loses the :ci flag has its runs stopped", context do
    [planned] = deliver(push(), context)
    [running | _] = deliver(push(@newer), context)
    %{jobs: [job]} = post_plan(running, plan([{"ci", [entry("build", "//app")]}]))

    stub(FunWithFlags, :enabled?, fn
      :ci, _opts -> false
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    assert %{status: "failed", jobs: [], error: "Workflows are not available" <> _} =
             post_plan(planned, plan([{"ci", [entry("build", "//app")]}]))

    assert {:error, :checks_unavailable} = APIJobs.mint_acquisition(context.account.id, job.workflow_job_id)
    drain()
    assert %{status: "cancelled", error: "Workflows are not available" <> _} = reload(running)
    assert %WorkflowJob{status: "cancelled"} = Repo.get!(WorkflowJob, job.workflow_job_id)
  end

  test "a runner job that can't be created fails its own check job, not the run's transaction", context do
    # A default branch git allows and the runners' cached checkout doesn't.
    {event, params} = push(@head, "refs/heads/main+1")
    [run] = deliver({event, put_in(params, ["repository", "default_branch"], "main+1")}, context)
    assert %{status: "planning", trusted: true} = run
    assert APIJobs.get_job(run.plan_workflow_job_id).default_branch == nil

    installation = Repo.get_by!(GitHubAppInstallation, installation_id: context.installation_id)
    installation |> Ecto.Changeset.change(client_url: "http://github.internal") |> Repo.update!()

    assert %{status: "failed", jobs: [%{status: "failed", error: "The runner job could not be created."}]} =
             post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
  end

  test "a temporary GitHub error is tried again, and only the last try fails the run", context do
    down = fn _, _ -> {:error, "Unexpected status code: 502. Body: \"\""} end
    up = fn _, _ -> {:ok, %{"private" => false}} end
    {event, params} = push()
    args = event |> StartRunWorker.args_from_webhook(params) |> Map.put("installation_id", context.installation_id)

    for reason <- [
          "Unexpected status code: 502. Body: \"\"",
          "Rate limit exceeded: status 403.",
          "Request failed: :timeout"
        ] do
      stub(Client, :get_repository, fn _, _ -> {:error, reason} end)
      assert {:error, :github_unavailable} = StartRunWorker.perform(%Oban.Job{args: args})
    end

    stub(Client, :get_repository, up)
    [run] = deliver({event, params}, context)
    token = payload(run.plan_workflow_job_id)["secrets"]["TUIST_CHECKS_TOKEN"]
    {:ok, _run} = Checks.receive_plan(token, plan([{"ci", [entry("build", "//app")]}]))

    stub(Client, :get_repository, down)

    advance = fn attempt ->
      AdvanceRunWorker.perform(%Oban.Job{args: %{"run_id" => run.id}, attempt: attempt, max_attempts: 5})
    end

    assert {:error, :github_unavailable} = advance.(1)
    assert reload(run).status == "planning"
    stub(Client, :get_repository, up)
    assert :ok = advance.(2)
    assert %{status: "running", jobs: [%{status: "queued"}]} = reload(run)

    [other | _] = deliver(push(@newer), context)
    token = payload(other.plan_workflow_job_id)["secrets"]["TUIST_CHECKS_TOKEN"]
    {:ok, _run} = Checks.receive_plan(token, plan([{"ci", [entry("build", "//app")]}]))
    stub(Client, :get_repository, down)
    AdvanceRunWorker.perform(%Oban.Job{args: %{"run_id" => other.id}, attempt: 5, max_attempts: 5})
    assert %{status: "failed", error: "The repository could not be read from GitHub." <> _} = reload(other)
  end

  test "runs that were never told their jobs ended are caught up, and live ones left alone", context do
    ended = fn workflow_job_id, conclusion ->
      at = DateTime.add(DateTime.utc_now(), -20, :minute)

      Repo.update_all(from(w in WorkflowJob, where: w.workflow_job_id == ^workflow_job_id),
        set: [status: "completed", conclusion: conclusion, completed_at: at]
      )
    end

    age = fn run ->
      at = DateTime.utc_now() |> DateTime.add(-20, :minute) |> DateTime.truncate(:second)
      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [updated_at: at])
    end

    settle = fn ->
      count = Checks.settle_stale_runs()
      Oban.drain_queue(queue: :checks)
      count
    end

    # Still planning, then still running one of its two jobs.
    [run] = deliver(push(), context)
    age.(run)
    assert settle.() == 0
    assert reload(run).status == "planning"

    %{jobs: [first, second]} = run = post_plan(run, plan([{"ci", [entry("build", "//a"), entry("build", "//b")]}]))
    age.(run)
    ended.(first.workflow_job_id, "success")
    assert settle.() == 1
    assert %{status: "running", jobs: [%{status: "passed"}, %{status: "queued"}]} = reload(run)

    ended.(second.workflow_job_id, "failure")
    assert settle.() == 1
    assert %{status: "failed"} = reload(run)

    # The planning job ended without a plan.
    [lost | _] = deliver(push(@newer), context)
    age.(lost)
    ended.(lost.plan_workflow_job_id, "failure")
    assert settle.() == 1
    assert %{status: "failed", error: "The planning job finished without a plan." <> _} = reload(lost)
    assert settle.() == 0
  end

  test "a start that fails late leaves a run whose jobs another worker started", context do
    [run] = deliver(push(), context)
    run = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
    Checks.fail_run(run.id, "GitHub is down")
    assert %{status: "running", error: nil} = reload(run)
  end

  test "an event that starts no trigger is skipped, and only a pull request reports it", context do
    [run] = deliver(push(), context)
    assert post_plan(run, plan([{"ci", [entry("build", "//app")]}], [])).status == "skipped"
    refute_received {:check, _}
    assert {[], nil} = Checks.list_runs(context.account)

    [run | _] = deliver(pull_request(), context)
    assert post_plan(run, plan([], [])).status == "skipped"
    assert_received {:check, %{conclusion: "skipped"}}
  end

  test "a planning job that posts no plan fails the run", context do
    [run] = deliver(push(), context)
    complete(run.plan_workflow_job_id, "failure")
    drain()
    assert %{status: "failed", error: "The planning job finished without a plan." <> _} = reload(run)
  end

  test "a plan Tuist can't run fails the run with the reason", context do
    invalid = %{"workflows" => %{"diagnostics" => [%{"message" => "struo.star:3: unknown rule"}]}}

    for {plan, error} <- [
          {invalid, "struo.star:3: unknown rule"},
          {%{}, "Struo could not read"},
          # An option in place of a target would reach Struo's command line.
          {plan([{"ci", [entry("build", "--all")]}]), "an entry Tuist can't run"},
          {plan([{"ci", [entry("exec", "//app")]}]), "an entry Tuist can't run"}
        ] do
      {:ok, run} = Checks.start_requested_run(context.account, %{repository: "acme/app", revision: @head})
      run = post_plan(run, plan)
      assert run.status == "failed"
      assert run.error =~ error
      assert run.jobs == []
    end
  end

  test "a job without a machine or profile fails and the rest still run", context do
    [run] = deliver(push(), context)

    run =
      post_plan(
        run,
        plan([
          {"ci",
           [
             entry("build", "//windows", %{"os" => "windows"}),
             entry("build", "//ios", %{"os" => "macos", "arch" => "aarch64"}),
             entry("build", "//app")
           ]}
        ])
      )

    assert %{status: "running", jobs: [windows, ios, app]} = run
    assert {windows.status, ios.status, app.status} == {"failed", "failed", "queued"}
    assert ios.error =~ "macOS runner profile"

    complete(app.workflow_job_id, "success")
    drain()
    assert reload(run).status == "failed"
  end

  test "a repository Tuist can't read fails the run instead of queueing a job that can't clone", context do
    stub(Client, :get_repository, fn _, _ -> {:ok, %{"private" => true}} end)

    stub(App, :create_scoped_installation_token, fn _, ["app"], %{"contents" => "read"} ->
      {:error, "Failed to get installation token"}
    end)

    [run] = deliver(push(), context)
    assert %{status: "failed", plan_workflow_job_id: nil} = run
    assert run.error =~ "can't read this repository's contents"
  end

  test "a table names the runner profile and the script a job prepares with", context do
    Repo.insert!(%Profile{account_id: context.account.id, name: "z-large", platform: :linux, vcpus: 8, memory_gb: 32})

    stub(RepositorySetups, :config, fn _, _, :checks_linux ->
      {:ok, %{prepare: "ci/prepare", profile: "z-large"}}
    end)

    test_pid = self()

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      send(test_pid, {:label, label})
      {:ok, %{pool_name: "pool", requested_dispatch_label: label, platform: :linux, vcpus: 8, memory_gb: 32}}
    end)

    [run] = deliver(push(), context)
    %{jobs: [job]} = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))
    assert payload(job.workflow_job_id)["script"] =~ "./'ci/prepare'\n"
    assert_received {:label, label}
    assert label =~ "z-large"
  end

  test "a repository's tuist.toml sets up each platform's jobs on their own" do
    toml = ~s([workflows.linux]\nprepare = "ci/prepare"\nprofile = "large"\n)
    assert {:ok, %{prepare: "ci/prepare", profile: "large"}} = RepositorySetups.parse(toml, :checks_linux)
    assert {:ok, %{prepare: nil, profile: nil}} = RepositorySetups.parse(toml, :checks_macos)

    for invalid <- [~s(prepare = "../outside"), ~s(prepare = "/etc/passwd"), "profile = 3"] do
      assert {invalid, {:error, :invalid_repository_config}} ==
               {invalid, RepositorySetups.parse("[workflows.linux]\n" <> invalid, :checks_linux)}
    end
  end

  test "an affected entry tests the files the change touches, and every test when GitHub can't list them", context do
    affected = %{plan([]) | "triggers" => %{"triggers" => [%{"id" => "ci", "invoke" => [affected_entry()]}]}}

    affected =
      put_in(affected, ["workflows", "workflows"], [%{"source" => "trigger", "id" => "ci", "started" => true}])

    stub(Client, :compare_commits, fn %{base: @base, head: @head} ->
      {:ok, %{"files" => [%{"filename" => "new.ex", "previous_filename" => "it's old.ex"}]}}
    end)

    [run] = deliver(pull_request(), context)
    %{jobs: [%{target: nil} = job]} = post_plan(run, affected)
    assert payload(job.workflow_job_id)["script"] =~ ~S('--changed-path=new.ex' '--changed-path=it'\''s old.ex')

    stub(Client, :compare_commits, fn _ -> {:error, :unavailable} end)
    [run | _] = deliver(push(), context)
    %{jobs: [job]} = post_plan(run, affected)
    assert payload(job.workflow_job_id)["script"] =~ "'struo' 'test' '--all'"
  end

  defp affected_entry, do: "test" |> entry(nil) |> Map.put("affected", true)

  test "a plan token is good for its own planning run only", context do
    [run] = deliver(push(), context)
    token = payload(run.plan_workflow_job_id)["secrets"]["TUIST_CHECKS_TOKEN"]
    assert {:error, :invalid} = Checks.receive_plan(token <> "x", plan([]))

    {:ok, _run} = Checks.cancel_run(run)
    {:ok, _run} = Checks.receive_plan(token, plan([{"ci", [entry("build", "//app")]}]))
    drain()
    assert %{status: "cancelled", plan: nil, jobs: []} = reload(run)
  end

  test "cancelling a run cancels its queued jobs and leaves a finished run alone", context do
    [run] = deliver(push(), context)
    %{jobs: [job]} = run = post_plan(run, plan([{"ci", [entry("build", "//app")]}]))

    {:ok, _run} = Checks.cancel_run(run)
    drain()
    assert %{status: "cancelled", jobs: [%{status: "cancelled"}]} = reload(run)
    assert %WorkflowJob{status: "cancelled"} = Repo.get!(WorkflowJob, job.workflow_job_id)

    run |> reload() |> Ecto.Changeset.change(status: "passed") |> Repo.update!()
    assert {:ok, %{status: "passed"}} = Checks.cancel_run(run)
  end

  describe "start_requested_run/2" do
    test "runs the default branch's head, once per idempotency key", %{account: account} do
      stub(Client, :get_branch, fn _, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => @newer}}} end)
      attrs = %{repository: "Acme/App", idempotency_key: "k"}

      assert {:ok, %{event: "manual", repository: "acme/app", revision: @newer, trusted: false} = run} =
               Checks.start_requested_run(account, attrs)

      assert {:ok, %{id: id}} = Checks.start_requested_run(account, attrs)
      assert id == run.id
    end

    test "refuses what it can't run", %{account: account} do
      stub(Client, :get_branch, fn _, _, _ -> {:error, :not_found} end)
      attrs = %{repository: "acme/app"}
      assert {:error, :unknown_ref} = Checks.start_requested_run(account, Map.put(attrs, :ref, "refs/heads/gone"))

      assert {:error, %Ecto.Changeset{}} =
               Checks.start_requested_run(account, Map.merge(attrs, %{ref: "main", revision: @head}))

      # A name that would reach another GitHub endpoint is never requested.
      # Nor is a public repository that the installation doesn't cover.
      for repository <- [nil, "acme", "../app", "acme/..", "acme/app/branches", "someone/public"] do
        assert {:error, :unknown_repository} = Checks.start_requested_run(account, %{repository: repository})
      end
    end
  end

  test "lists an account's runs a page at a time, newest first, or one repository's", %{account: account} do
    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => false, "full_name" => name, "default_branch" => "main"}}
    end)

    stub(RepositorySetups, :config, fn _, _, _ -> {:ok, nil} end)

    stub(VCS, :installation_repository, fn _, name -> {:ok, %{id: 1, full_name: name}} end)

    [third, second, first] =
      for repository <- ["acme/app", "acme/app", "acme/web"] do
        {:ok, run} = Checks.start_requested_run(account, %{repository: repository, revision: @head})
        run.id
      end

    assert {[%{id: ^first}, %{id: ^second}], cursor} = Checks.list_runs(account, page_size: 2)
    assert {[%{id: ^third}], nil} = Checks.list_runs(account, page_size: 2, after: cursor)
    assert {[%{id: ^first}], nil} = Checks.list_runs(account, repository: "Acme/Web")
    assert {[], nil} = Checks.list_runs(account, status: "passed")
    assert Checks.repositories(account) == ["acme/app", "acme/web"]

    update = fn id, fields -> Repo.update_all(from(r in Run, where: r.id == ^id), set: fields) end
    started = ~U[2026-12-01 10:00:00Z]
    other_revision = String.duplicate("c", 40)

    update.(first,
      status: "passed",
      ref: "refs/heads/feat/a_b",
      inserted_at: started,
      finished_at: DateTime.add(started, 60)
    )

    update.(second,
      status: "failed",
      pull_request_number: 142,
      inserted_at: started,
      finished_at: DateTime.add(started, 90)
    )

    update.(third, revision: other_revision, ref: "refs/tags/v1", inserted_at: started)

    ids = fn opts ->
      {runs, false} = Checks.list_runs_page(account, opts)
      Enum.map(runs, & &1.id)
    end

    assert ids.([]) == [first, second, third]
    assert ids.(sort_order: :asc) == [third, second, first]
    assert ids.(sort_by: :repository, sort_order: :asc) == [second, third, first]
    # The run that hasn't finished is last in either order.
    assert ids.(sort_by: :duration, sort_order: :desc) == [second, first, third]
    assert ids.(sort_by: :duration, sort_order: :asc) == [first, second, third]

    assert ids.(status: {:!=, "passed"}) == [second, third]
    assert ids.(status: {:==, "failed"}, repository: "Acme/App") == [second]
    assert ids.(event: {:!=, "manual"}) == []

    assert ids.(search: "#142") == [second]
    assert ids.(search: "A_B") == [first]
    assert ids.(search: "a%b") == []
    assert ids.(search: "v1") == [third]
    assert ids.(search: "CCCC") == [third]
    # A pull request's target branch isn't what the table shows, and neither is the ref's prefix.
    assert ids.(search: "main") == []
    assert ids.(search: "refs/") == []

    %{account: other} = AccountsFixtures.organization_fixture(preload: [:account])
    assert {:error, :not_found} = Checks.get_run(other, first)
  end

  test "analytics count the runs of the period, per day and against the period before", %{account: account} do
    insert = fn inserted_at, seconds, status, attrs ->
      Repo.insert!(
        struct!(
          %Run{
            account_id: account.id,
            repository: "acme/app",
            idempotency_key: "run-#{System.unique_integer()}",
            event: "manual",
            ref: "refs/heads/main",
            revision: @head,
            definition_revision: @head,
            status: status,
            inserted_at: inserted_at,
            finished_at: if(seconds, do: DateTime.add(inserted_at, seconds))
          },
          attrs
        )
      )
    end

    insert.(~U[2026-03-01 23:59:59Z], 100, "passed", public_repository: true)
    insert.(~U[2026-03-02 00:00:00Z], 300, "failed", repository: "acme/other")
    insert.(~U[2026-03-02 10:00:00Z], 5, "cancelled", [])
    insert.(~U[2026-03-04 00:00:00Z], nil, "running", [])
    # Pushes that start nothing aren't listed, so they aren't counted.
    insert.(~U[2026-03-02 11:00:00Z], 5, "skipped", event: "vcs.ref_changed")
    # The period before, and outside both.
    insert.(~U[2026-02-28 12:00:00Z], 400, "passed", [])
    insert.(~U[2026-02-28 13:00:00Z], 400, "failed", [])
    insert.(~U[2026-02-25 23:59:59Z], 1, "failed", [])

    period = {~U[2026-03-01 00:00:00Z], ~U[2026-03-04 00:00:00Z]}
    stats = Checks.runs_analytics(account, period)

    assert stats.bucket == :day
    assert stats.runs.dates == [~D[2026-03-01], ~D[2026-03-02], ~D[2026-03-03], ~D[2026-03-04]]
    assert %{count: 4, trend: 100.0, values: [1, 2, 0, 1]} = stats.runs
    assert %{count: 1, trend: +0.0, values: [0, 1, 0, 0]} = stats.failed
    assert %{avg: 200_000, p50: 200_000, p90: 280_000, p99: 298_000, trend_avg: -50.0} = stats.duration
    assert stats.duration.avg_values == [100_000, 300_000, 0, 0]

    assert %{runs: %{count: 1, values: [1, 0, 0, 0]}, failed: %{count: 0}, duration: %{avg: 100_000}} =
             Checks.runs_analytics(account, period, private_repositories: [])

    assert %{runs: %{count: 1}, failed: %{count: 1}} = Checks.runs_analytics(account, period, repository: "Acme/Other")

    hourly = Checks.runs_analytics(account, {~U[2026-03-01 23:30:00Z], ~U[2026-03-02 10:30:00Z]})
    assert hourly.bucket == :hour
    assert hourly.runs.values == [1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    assert List.first(hourly.runs.dates) == ~U[2026-03-01 23:00:00Z]

    %{account: other} = AccountsFixtures.organization_fixture(preload: [:account])
    assert %{runs: %{count: 0}, duration: %{avg: 0, p99: 0}} = Checks.runs_analytics(other, period)
  end
end
