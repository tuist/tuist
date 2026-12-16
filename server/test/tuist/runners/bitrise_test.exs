defmodule Tuist.Runners.BitriseTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import Mimic

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Bitrise
  alias Tuist.Runners.Bitrise.Build
  alias Tuist.Runners.Bitrise.Client
  alias Tuist.Runners.Bitrise.ReportToken
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.CacheVolumes.Usage
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.JobSteps
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.WorkflowJob
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @stack "agent-pool-ios"

  setup :verify_on_exit!

  setup do
    stub(Catalog, :default_xcode_version, fn -> nil end)
    stub(Allowance, :exhausted?, fn _account -> false end)
    stub(Client, :get_build_steps, fn _connection, _app, _slug -> {:ok, []} end)

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "bitrise-org-#{System.unique_integer([:positive])}",
        preload: [:account]
      )

    [profile] = Profiles.list_for_account(account)
    label = Profile.dispatch_label(profile)

    stub(Dispatch, :resolve_dispatch_target, fn _account, [^label] ->
      {:ok, %{pool_name: "pool-macos", requested_dispatch_label: label, platform: :macos, vcpus: 6, memory_gb: 14}}
    end)

    {:ok, connection} = Bitrise.upsert_connection(account.id, %{workspace_slug: "n26-workspace", api_token: "secret"})

    {:ok, _pool} =
      Bitrise.save_pool(account.id, %{stack_identifier: @stack, profile_label: label, intro_secret: "intro"})

    %{account: account, connection: connection, label: label}
  end

  defp remote_build(overrides \\ %{}) do
    Map.merge(
      %{
        build_slug: "build-#{System.unique_integer([:positive])}",
        app_slug: "app-ios",
        app_title: "ios-app",
        stack_identifier: @stack,
        build_number: 7,
        status: 0,
        abort_reason: nil,
        branch: "main",
        tag: "",
        pull_request_id: 0,
        commit_hash: "abc123",
        triggered_workflow: "primary",
        triggered_at: DateTime.utc_now(),
        started_on_worker_at: nil,
        finished_at: nil
      },
      overrides
    )
  end

  defp lifecycle(build_slug) do
    Repo.one(
      from(w in WorkflowJob,
        join: b in Build,
        on: b.workflow_job_id == w.workflow_job_id,
        where: b.build_slug == ^build_slug
      )
    )
  end

  describe "poll/1" do
    test "queues builds waiting on a connected pool", %{connection: connection, account: account, label: label} do
      waiting = remote_build()
      started = remote_build(%{started_on_worker_at: DateTime.utc_now()})
      elsewhere = remote_build(%{stack_identifier: "osx-xcode-26.0.x"})

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting, started, elsewhere]} end)

      assert {:ok, 1} = Bitrise.poll(connection)

      row = lifecycle(waiting.build_slug)
      assert row.provider == "bitrise"
      assert row.status == "queued"
      assert row.account_id == account.id
      assert row.fleet_name == "pool-macos"
      assert row.requested_dispatch_label == label
      assert row.workflow_job_id >= 3_000_000_000_000_000
      assert row.head_branch == "main"
      assert row.workflow_name == "primary"

      refute lifecycle(started.build_slug)
      refute lifecycle(elsewhere.build_slug)
    end

    test "queues a build whose shape exceeds the account's whole limit", %{
      connection: connection,
      account: account
    } do
      # The pool's target is 6 vCPU / 14 GB on macOS.
      {:ok, _} =
        Concurrency.update_limits(account, %{
          runner_linux_vcpus_limit: 16,
          runner_linux_memory_gb_limit: 64,
          runner_macos_vcpus_limit: 5,
          runner_macos_memory_gb_limit: 14
        })

      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)

      assert {:ok, 1} = Bitrise.poll(connection)
      assert lifecycle(waiting.build_slug).status == "queued"
    end

    test "reports waiting builds refused while the allowance is exhausted", %{connection: connection} do
      stub(Allowance, :exhausted?, fn _account -> true end)
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [remote_build(), remote_build()]} end)
      ref = :telemetry_test.attach_event_handlers(self(), [[:tuist, :runners, :dispatch, :refused]])

      assert {:error, :allowance_exhausted} = Bitrise.poll(connection)

      assert_received {[:tuist, :runners, :dispatch, :refused], ^ref, %{count: 2},
                       %{provider: "bitrise", reason: "allowance_exhausted"}}
    end

    test "does not queue a build twice", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)

      assert {:ok, 1} = Bitrise.poll(connection)
      assert {:ok, 0} = Bitrise.poll(connection)
      assert Repo.aggregate(from(b in Build, where: b.build_slug == ^waiting.build_slug), :count) == 1
    end

    test "completes a finished build it ran with Bitrise's window", %{connection: connection, account: account} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)

      build = Repo.get_by!(Build, build_slug: waiting.build_slug)
      started_at = DateTime.add(DateTime.utc_now(), -600, :second)
      finished_at = DateTime.add(DateTime.utc_now(), -60, :second)

      {:ok, _session} =
        RunnerSessions.open(%{
          workflow_job_id: build.workflow_job_id,
          account_id: account.id,
          fleet_name: "pool-macos",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          pod_name: "pod-bitrise-1",
          runner_name: "runner-bitrise-1",
          started_at: started_at
        })

      build |> Ecto.Changeset.change(runner_name: "runner-bitrise-1") |> Repo.update!()

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)

      expect(Client, :get_build, fn _connection, "app-ios", slug ->
        assert slug == waiting.build_slug
        {:ok, remote_build(%{build_slug: slug, status: 2, started_on_worker_at: started_at, finished_at: finished_at})}
      end)

      assert {:ok, 0} = Bitrise.poll(connection)

      row = lifecycle(waiting.build_slug)
      assert row.status == "completed"
      assert row.conclusion == "failure"

      session = Repo.one(from(s in RunnerSession, where: s.runner_name == "runner-bitrise-1"))
      assert session.executed_workflow_job_id == build.workflow_job_id
      assert DateTime.compare(session.job_started_at, started_at) == :eq
      assert DateTime.compare(session.job_ended_at, finished_at) == :eq
    end

    test "records the settled build's steps from Bitrise's step summary", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)
      build = Repo.get_by!(Build, build_slug: waiting.build_slug)

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)

      stub(Client, :get_build, fn _connection, _app, slug ->
        {:ok,
         remote_build(%{
           build_slug: slug,
           status: 2,
           started_on_worker_at: ~U[2026-12-15 10:00:00.000000Z],
           finished_at: ~U[2026-12-15 10:09:00.000000Z]
         })}
      end)

      expect(Client, :get_build_steps, fn _connection, "app-ios", slug ->
        assert slug == waiting.build_slug

        {:ok,
         [
           %{
             name: "Git Clone",
             status: "success",
             started_at: ~U[2026-12-15 10:00:05.000000Z],
             finished_at: ~U[2026-12-15 10:00:17.000000Z]
           },
           %{
             name: "Xcode Test",
             status: "failed",
             started_at: ~U[2026-12-15 10:00:17.000000Z],
             finished_at: ~U[2026-12-15 10:08:40.000000Z]
           },
           %{name: "Deploy", status: "skipped", started_at: nil, finished_at: nil}
         ]}
      end)

      assert {:ok, 0} = Bitrise.poll(connection)

      assert [
               %{number: 1, name: "Git Clone", status: "completed", conclusion: "success"} = clone,
               %{number: 2, name: "Xcode Test", conclusion: "failure"},
               %{number: 3, name: "Deploy", conclusion: "skipped", started_at: nil}
             ] = JobSteps.list_for_job(build.workflow_job_id)

      assert DateTime.diff(clone.completed_at, clone.started_at) == 12
    end

    test "completes the build when its step summary cannot be read", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)

      stub(Client, :get_build, fn _connection, _app, slug ->
        {:ok,
         remote_build(%{
           build_slug: slug,
           status: 1,
           started_on_worker_at: ~U[2026-12-15 10:00:00.000000Z],
           finished_at: ~U[2026-12-15 10:09:00.000000Z]
         })}
      end)

      stub(Client, :get_build_steps, fn _connection, _app, _slug -> {:error, :forbidden} end)

      assert {:ok, 0} = Bitrise.poll(connection)
      assert %{status: "completed", conclusion: "success"} = lifecycle(waiting.build_slug)
    end

    test "leaves a build whose read failed for the next pass", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)
      stub(Client, :get_build, fn _connection, _app, _slug -> {:error, {:transport, :timeout}} end)

      assert {:ok, 0} = Bitrise.poll(connection)
      assert lifecycle(waiting.build_slug).status == "queued"
    end

    test "settles finished builds but queues nothing while runners are disabled", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)

      cancelled_while_queued = remote_build()
      stub(Environment, :runners_available?, fn -> false end)
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [cancelled_while_queued]} end)

      stub(Client, :get_build, fn _connection, _app, slug ->
        {:ok, remote_build(%{build_slug: slug, status: 3})}
      end)

      assert {:error, :runners_disabled} = Bitrise.poll(connection)
      assert lifecycle(waiting.build_slug).conclusion == "cancelled"
      refute lifecycle(cancelled_while_queued.build_slug)
    end

    test "reports a connection with no pools", %{account: account, connection: connection} do
      [pool] = Bitrise.list_pools(account.id)
      :ok = Bitrise.delete_pool(account.id, pool.id)

      assert {:error, :no_pools} = Bitrise.poll(connection)
    end

    test "stops the pass when the API token is rejected", %{connection: connection} do
      stub(Client, :list_unfinished_builds, fn _connection -> {:error, :unauthorized} end)

      assert {:error, :unauthorized} = Bitrise.poll(connection)
    end
  end

  describe "mint_acquisition/2" do
    test "returns the pool's intro secret and a report token", %{connection: connection, account: account} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)
      build = Repo.get_by!(Build, build_slug: waiting.build_slug)

      assert {:ok, %{intro_secret: "intro", report_token: token}} =
               Bitrise.mint_acquisition(account.id, build.workflow_job_id)

      assert {:ok, %{workflow_job_id: id, account_id: account_id}} = ReportToken.verify(token)
      assert id == build.workflow_job_id
      assert account_id == account.id
    end

    test "fails for another account's build", %{connection: connection} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)
      build = Repo.get_by!(Build, build_slug: waiting.build_slug)

      assert {:error, :not_found} = Bitrise.mint_acquisition(build.account_id + 1, build.workflow_job_id)
    end
  end

  describe "record_build_started/3" do
    setup %{connection: connection, account: account} do
      claimed = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [claimed]} end)
      assert {:ok, 1} = Bitrise.poll(connection)
      build = Repo.get_by!(Build, build_slug: claimed.build_slug)

      {:ok, _session} =
        RunnerSessions.open(%{
          workflow_job_id: build.workflow_job_id,
          account_id: account.id,
          fleet_name: "pool-macos",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          pod_name: "pod-bitrise-start",
          runner_name: "runner-bitrise-start",
          started_at: DateTime.utc_now()
        })

      %{claimed: %{workflow_job_id: build.workflow_job_id, account_id: account.id}, build: build}
    end

    test "binds the claimed build when the agent took it", %{claimed: claimed, build: build, account: account} do
      account_id = account.id
      workflow_job_id = build.workflow_job_id

      expect(Dispatch, :record_execution, fn "runner-bitrise-start", ^workflow_job_id, ^account_id ->
        {:ok, :matched}
      end)

      assert :ok = Bitrise.record_build_started(claimed, build.build_slug, build.app_slug)
      assert Repo.get!(Build, workflow_job_id).runner_name == "runner-bitrise-start"
    end

    test "queues and binds a build no poll has seen yet", %{claimed: claimed, account: account} do
      account_id = account.id
      unseen = remote_build(%{started_on_worker_at: DateTime.utc_now()})

      expect(Client, :get_build, fn _connection, "app-ios", slug ->
        assert slug == unseen.build_slug
        {:ok, unseen}
      end)

      expect(Dispatch, :record_execution, fn "runner-bitrise-start", workflow_job_id, ^account_id ->
        assert workflow_job_id == Repo.get_by!(Build, build_slug: unseen.build_slug).workflow_job_id
        {:ok, :mismatch}
      end)

      assert :ok = Bitrise.record_build_started(claimed, unseen.build_slug, "app-ios")
      assert lifecycle(unseen.build_slug).provider == "bitrise"
    end

    test "refuses a build on a stack the account did not connect", %{claimed: claimed} do
      foreign = remote_build(%{stack_identifier: "osx-xcode-26.0.x"})
      stub(Client, :get_build, fn _connection, _app, _slug -> {:ok, foreign} end)
      reject(Dispatch, :record_execution, 3)

      assert {:error, :invalid_build} = Bitrise.record_build_started(claimed, foreign.build_slug, "app-ios")
      refute Repo.get_by(Build, build_slug: foreign.build_slug)
    end
  end

  describe "cache volumes" do
    setup %{connection: connection, account: account} do
      stub(Environment, :runner_cache_volumes_enabled?, fn _platform -> true end)

      # Bitrise as the test sees it: every build started so far, running.
      bitrise = start_supervised!({Agent, fn -> %{} end})
      running_builds = fn -> Agent.get(bitrise, & &1) end

      stub(Client, :get_build, fn _connection, "app-ios", slug ->
        with :error <- Map.fetch(running_builds.(), slug), do: {:error, :not_found}
      end)

      start_build = fn remote ->
        stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [remote | Map.values(running_builds.())]} end)
        assert {:ok, 1} = Bitrise.poll(connection)
        build = Repo.get_by!(Build, build_slug: remote.build_slug)
        pod = "pod-#{remote.build_slug}"

        {:ok, _session} =
          RunnerSessions.open(%{
            workflow_job_id: build.workflow_job_id,
            account_id: account.id,
            fleet_name: "pool-linux",
            platform: :linux,
            vcpus: 4,
            memory_gb: 16,
            pod_name: pod,
            node_name: "node-1",
            runner_name: "runner-#{remote.build_slug}",
            started_at: DateTime.utc_now()
          })

        claimed = %{workflow_job_id: build.workflow_job_id, account_id: account.id}
        assert :ok = Bitrise.record_build_started(claimed, remote.build_slug, remote.app_slug)

        running = %{remote | started_on_worker_at: DateTime.utc_now()}
        Agent.update(bitrise, &Map.put(&1, remote.build_slug, running))

        params = %{
          "pod_name" => pod,
          "pod_uid" => pod,
          "node_name" => "node-1",
          "key" => "android-sdk",
          "architecture" => "amd64",
          "uid" => 1001
        }

        {build, running, params}
      end

      %{start_build: start_build}
    end

    test "a branch build saves only after the poll records that it succeeded", %{
      connection: connection,
      start_build: start_build
    } do
      {build, running, params} = start_build.(remote_build(%{branch: "feature"}))

      assert {:ok, %{can_publish: true, read_only_reason: nil} = use} = CacheVolumes.allocate(params)

      assert %{"scope_id" => "app-ios", "writer_branch" => "feature"} =
               Repo.get!(Build, build.workflow_job_id).cache_volume_identity

      ended = %{"state" => "active", "gone" => true, "warm" => false, "size_bytes" => 1024, "capacity_bytes" => 2048}

      # The VM is gone, but Bitrise still lists the build as running.
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [running]} end)
      assert {:ok, 0} = Bitrise.poll(connection)
      assert {:ok, %{action: "wait"}} = CacheVolumes.report("node-1", use.id, ended)

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)

      stub(Client, :get_build, fn _connection, "app-ios", _slug ->
        {:ok, %{running | status: 1, finished_at: DateTime.utc_now()}}
      end)

      assert {:ok, 0} = Bitrise.poll(connection)
      assert {:ok, %{action: "seal"}} = CacheVolumes.report("node-1", use.id, ended)
    end

    test "a build Bitrise aborted never saves", %{connection: connection, start_build: start_build} do
      {_build, running, params} = start_build.(remote_build(%{branch: "feature"}))
      assert {:ok, %{can_publish: true} = use} = CacheVolumes.allocate(params)

      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, []} end)

      # 4 is Bitrise's "aborted with success".
      stub(Client, :get_build, fn _connection, "app-ios", _slug ->
        {:ok, %{running | status: 4, finished_at: DateTime.utc_now()}}
      end)

      assert {:ok, 0} = Bitrise.poll(connection)
      ended = %{"state" => "active", "gone" => true, "warm" => false, "size_bytes" => 1024, "capacity_bytes" => 2048}
      assert {:ok, %{action: action}} = CacheVolumes.report("node-1", use.id, ended)
      refute action in ["seal", "wait"]
    end

    test "pull request and tag builds read the app's volume without saving it", %{start_build: start_build} do
      {_build, _running, params} = start_build.(remote_build(%{branch: "feature"}))
      assert {:ok, %{can_publish: true} = branch_use} = CacheVolumes.allocate(params)

      for {change, reason} <- [{%{pull_request_id: 12}, "pull_request"}, {%{tag: "1.0.0"}, "tag"}] do
        {_build, _running, params} = start_build.(remote_build(Map.merge(%{branch: "feature"}, change)))

        assert {:ok, %{can_publish: false, read_only_reason: ^reason} = use} = CacheVolumes.allocate(params)
        assert Repo.get!(Usage, use.id).volume_id == Repo.get!(Usage, branch_use.id).volume_id
      end
    end
  end

  describe "orphan_status/1" do
    setup %{connection: connection, account: account} do
      waiting = remote_build()
      stub(Client, :list_unfinished_builds, fn _connection -> {:ok, [waiting]} end)
      assert {:ok, 1} = Bitrise.poll(connection)
      build = Repo.get_by!(Build, build_slug: waiting.build_slug)

      %{orphan: %{workflow_job_id: build.workflow_job_id, account_id: account.id}}
    end

    test "folds Bitrise's build status into the sweep's vocabulary", %{orphan: orphan} do
      stub(Client, :get_build, fn _connection, _app, slug -> {:ok, remote_build(%{build_slug: slug})} end)
      assert {:ok, {"queued", ""}} = Bitrise.orphan_status(orphan)

      stub(Client, :get_build, fn _connection, _app, slug ->
        {:ok, remote_build(%{build_slug: slug, started_on_worker_at: DateTime.utc_now()})}
      end)

      assert {:ok, {"in_progress", ""}} = Bitrise.orphan_status(orphan)

      stub(Client, :get_build, fn _connection, _app, slug -> {:ok, remote_build(%{build_slug: slug, status: 1})} end)
      assert {:ok, {"completed", "success"}} = Bitrise.orphan_status(orphan)

      stub(Client, :get_build, fn _connection, _app, _slug -> {:error, :not_found} end)
      assert {:ok, {"completed", ""}} = Bitrise.orphan_status(orphan)
    end
  end

  describe "connect/3" do
    setup %{account: account} do
      :ok = Bitrise.delete_connection(account.id)
      :ok
    end

    test "connects the one workspace a workspace token sees", %{account: account} do
      expect(Client, :list_workspaces, fn "bitwat_token" ->
        {:ok, [%{slug: "6f7fab30975d4c3a", name: "Acme"}]}
      end)

      assert {:ok, connection} = Bitrise.connect(account.id, " bitwat_token ")
      assert connection.workspace_slug == "6f7fab30975d4c3a"
      assert connection.workspace_name == "Acme"
      assert connection.api_token == "bitwat_token"
    end

    test "asks which workspace when the token sees several", %{account: account} do
      workspaces = [%{slug: "a1", name: "Acme"}, %{slug: "b2", name: "Beta"}]
      stub(Client, :list_workspaces, fn _token -> {:ok, workspaces} end)

      assert {:choose_workspace, ^workspaces} = Bitrise.connect(account.id, "pat")
      assert Bitrise.get_connection(account.id) == nil

      assert {:ok, %{workspace_slug: "b2", workspace_name: "Beta"}} = Bitrise.connect(account.id, "pat", "b2")
    end

    test "refuses a rotated token that cannot see the connected workspace", %{account: account} do
      stub(Client, :list_workspaces, fn
        "first" -> {:ok, [%{slug: "a1", name: "Acme"}]}
        "other" -> {:ok, [%{slug: "b2", name: "Beta"}]}
      end)

      assert {:ok, _connection} = Bitrise.connect(account.id, "first")
      assert {:error, :workspace_not_visible} = Bitrise.connect(account.id, "other")
      assert Bitrise.get_connection(account.id).api_token == "first"
    end

    test "passes Bitrise's refusal through and stores nothing", %{account: account} do
      stub(Client, :list_workspaces, fn _token -> {:error, :unauthorized} end)

      assert {:error, :unauthorized} = Bitrise.connect(account.id, "revoked")
      assert {:error, :invalid_token} = Bitrise.connect(account.id, "  ")
      assert Bitrise.get_connection(account.id) == nil
    end
  end

  describe "available_pools/1" do
    test "lists the connected workspace's self-hosted pools", %{account: account} do
      pools = [%{stack_identifier: @stack, name: "tuist-macos"}]

      expect(Client, :list_self_hosted_pools, fn %{workspace_slug: "n26-workspace"} -> {:ok, pools} end)

      assert {:ok, ^pools} = Bitrise.available_pools(account.id)
    end
  end

  describe "save_pool/2" do
    test "refuses a profile the account does not have", %{account: account} do
      assert {:error, :unknown_profile} =
               Bitrise.save_pool(account.id, %{stack_identifier: "other", profile_label: "missing", intro_secret: "x"})
    end

    test "replaces the pool already bound to a stack", %{account: account, label: label} do
      {:ok, _pool} =
        Bitrise.save_pool(account.id, %{stack_identifier: @stack, profile_label: label, intro_secret: "rotated"})

      assert [%{intro_secret: "rotated"}] = Bitrise.list_pools(account.id)
    end
  end

  describe "record_poll_result/2" do
    test "records a rejected token on the connection", %{connection: connection} do
      {:ok, connection} = Bitrise.record_poll_result(connection, {:error, :unauthorized})

      assert connection.last_error == "Bitrise rejected the API token."
    end

    test "does not record a connection without pools as an error", %{connection: connection} do
      {:ok, connection} = Bitrise.record_poll_result(connection, {:error, :unauthorized})
      {:ok, connection} = Bitrise.record_poll_result(connection, {:error, :no_pools})

      assert connection.last_error == nil
      assert connection.last_error_at == nil
      assert connection.last_polled_at
    end
  end
end
