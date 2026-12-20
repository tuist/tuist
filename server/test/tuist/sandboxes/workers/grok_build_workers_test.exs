defmodule Tuist.Sandboxes.Workers.GrokBuildWorkersTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.GrokBuild.Client
  alias Tuist.Sandboxes.GrokBuildIntegration
  alias Tuist.Sandboxes.Workers.GrokBuildPollWorker
  alias Tuist.Sandboxes.Workers.GrokBuildSessionWorker

  setup do
    account = account_fixture()

    integration =
      Repo.insert!(%GrokBuildIntegration{
        account_id: account.id,
        api_key: "key_test",
        grok_team_id: "456",
        xcode_version: "26.1",
        max_sessions: 2
      })

    %{account: account, integration: integration, ours: "tuist-#{integration.id}-0011223344556677"}
  end

  defp start_args(integration, agent_id, worker_id, pool) do
    integration
    |> GrokBuildSessionWorker.new_start(agent_id, worker_id, pool, "token-#{agent_id}")
    |> Ecto.Changeset.get_change(:args)
  end

  defp stub_queues(queues) do
    stub(Client, :pending_requests, fn "key_test", pool -> {:ok, Map.get(queues, pool, [])} end)
  end

  describe "polling" do
    test "claims new agents with a session token, up to max_sessions counting agents already starting", %{
      integration: integration
    } do
      {:ok, _} =
        integration
        |> GrokBuildSessionWorker.new_start("busy", "tuist-#{integration.id}-aa", "tuist-linux", "t")
        |> Oban.insert()

      stub_queues(%{"tuist-macos" => [%{"id" => "a1"}, %{"id" => "a2"}]})

      expect(Client, :claim, fn "key_test", "a1", worker_id ->
        assert GrokBuildSessionWorker.own_worker?(integration, worker_id)
        {:ok, "session-a1"}
      end)

      assert {:ok, 1} = GrokBuildPollWorker.poll(integration)

      started = Enum.filter(all_enqueued(worker: GrokBuildSessionWorker), &(&1.args["agent_id"] == "a1"))
      assert [%{queue: "grok_build", args: %{"phase" => "start", "pool" => "tuist-macos"} = args}] = started
      # The session token never sits in the job in the clear.
      refute inspect(args) =~ "session-a1"
    end

    test "wakes the paused sandbox of a follow-up on one of Tuist's claims", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      sandbox_fixture(
        account: account,
        state: :paused,
        grok_build_integration_id: integration.id,
        grok_build_agent_id: "a1",
        grok_build_worker_id: ours
      )

      stub_queues(%{"tuist-linux" => [%{"id" => "a1", "claimedWorkerId" => ours}]})
      reject(&Client.claim/3)
      expect(Client, :session_token, fn "key_test", "a1", ^ours -> {:ok, "fresh"} end)

      assert {:ok, 1} = GrokBuildPollWorker.poll(integration)
      assert [%{args: %{"phase" => "start", "worker_id" => ^ours}}] = all_enqueued(worker: GrokBuildSessionWorker)
    end

    test "releases a claim of Tuist's whose sandbox is gone, and leaves other workers' claims alone", %{
      integration: integration,
      ours: ours
    } do
      stub_queues(%{
        "tuist-linux" => [
          %{"id" => "gone", "claimedWorkerId" => ours},
          %{"id" => "theirs", "claimedWorkerId" => "pw_someone_else"}
        ]
      })

      expect(Client, :release, fn "key_test", "gone" -> :ok end)
      reject(&Client.session_token/3)
      reject(&Client.claim/3)

      assert {:ok, 0} = GrokBuildPollWorker.poll(integration)
      assert all_enqueued(worker: GrokBuildSessionWorker) == []
    end

    test "leaves alone an agent whose session job is in flight, even when Grok Build lists it as waiting", %{
      integration: integration,
      ours: ours
    } do
      {:ok, _} = integration |> GrokBuildSessionWorker.new_start("a1", ours, "tuist-linux", "t") |> Oban.insert()

      # Its worker dropped for a moment, so the agent shows claimed-but-offline.
      stub_queues(%{"tuist-linux" => [%{"id" => "a1", "claimedWorkerId" => ours}, %{"id" => "a2"}]})
      reject(&Client.session_token/3)
      reject(&Client.release/2)
      expect(Client, :claim, fn "key_test", "a2", _ -> {:ok, "session-a2"} end)

      assert {:ok, 1} = GrokBuildPollWorker.poll(integration)
    end

    test "frees a claim whose answer was lost, so the agent comes back to the queue", %{integration: integration} do
      stub_queues(%{"tuist-linux" => [%{"id" => "a1"}]})
      expect(Client, :claim, fn "key_test", "a1", _ -> {:error, %Req.TransportError{reason: :timeout}} end)
      expect(Client, :release, fn "key_test", "a1" -> :ok end)

      assert {:ok, 0} = GrokBuildPollWorker.poll(integration)
      assert all_enqueued(worker: GrokBuildSessionWorker) == []
    end

    test "a claim another worker won is left to it", %{integration: integration} do
      stub_queues(%{"tuist-linux" => [%{"id" => "a1"}]})
      expect(Client, :claim, fn "key_test", "a1", _ -> {:error, :conflict} end)
      reject(&Client.release/2)

      assert {:ok, 0} = GrokBuildPollWorker.poll(integration)
    end

    test "the hourly cron queues a sweep per connected integration", %{integration: integration} do
      stub(Tuist.FeatureFlags, :grok_build_integration_enabled?, fn _ -> true end)

      assert :ok = perform_job(GrokBuildPollWorker, %{"sweep" => true})

      assert [%{args: %{"phase" => "sweep", "integration_id" => id}}] = all_enqueued(worker: GrokBuildSessionWorker)
      assert id == integration.id
    end

    test "a key Grok Build lets read but not claim reports an error", %{integration: integration} do
      stub_queues(%{"tuist-linux" => [%{"id" => "a1"}]})
      stub(Client, :claim, fn _, "a1", _ -> {:error, :unauthorized} end)

      assert :ok = perform_job(GrokBuildPollWorker, %{integration_id: integration.id})
      assert Repo.reload(integration).last_error =~ "agent scope"
    end
  end

  describe "start" do
    test "creates a Mac and runs the pool worker with the decrypted session token under the claim's worker ID", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      integration_id = integration.id

      expect(Sandboxes, :create_sandbox, fn _account, attrs, opts ->
        assert %{
                 platform: :darwin,
                 xcode_version: "26.1",
                 grok_build_integration_id: ^integration_id,
                 grok_build_agent_id: "a1",
                 grok_build_worker_id: ^ours
               } = attrs

        assert opts[:discard_refused]
        {:ok, sandbox_fixture(account: account, platform: :darwin)}
      end)

      expect(Commands, :start, fn _sandbox, %{command: script, env: env} ->
        assert script == GrokBuildSessionWorker.worker_script()
        assert env["GROK_BUILD_SESSION_TOKEN"] == "token-a1"
        assert env["GROK_BUILD_WORKER_ID"] == ours
        assert env["GROK_BUILD_POOL"] == "tuist-macos"
        assert env["TUIST_URL"]
        {:ok, %{id: Ecto.UUID.generate()}}
      end)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-macos"))

      assert [%{args: %{"phase" => "watch", "agent_id" => "a1", "worker_id" => ^ours, "created" => true}}] =
               all_enqueued(worker: GrokBuildSessionWorker)
    end

    test "wakes the paused sandbox of a follow-up with its files", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      paused =
        sandbox_fixture(
          account: account,
          state: :paused,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "a1",
          grok_build_worker_id: ours
        )

      paused_id = paused.id
      expect(Sandboxes, :ensure_running, fn %{id: ^paused_id} -> {:ok, %{paused | state: :running}} end)
      stub(Sandboxes, :extend, fn sandbox, _ -> {:ok, sandbox} end)
      reject(&Sandboxes.create_sandbox/3)
      reject(&Sandboxes.delete/1)
      expect(Commands, :start, fn %{id: ^paused_id}, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-linux"))

      assert [%{args: %{"phase" => "watch", "sandbox_id" => ^paused_id, "created" => false}}] =
               all_enqueued(worker: GrokBuildSessionWorker)
    end

    test "gives a new claim of the agent the sandbox an earlier claim left, with its files", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      earlier =
        sandbox_fixture(
          account: account,
          state: :paused,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "a1",
          grok_build_worker_id: "tuist-#{integration.id}-old"
        )

      earlier_id = earlier.id
      expect(Sandboxes, :ensure_running, fn %{id: ^earlier_id} = sandbox -> {:ok, %{sandbox | state: :running}} end)
      stub(Sandboxes, :extend, fn sandbox, _ -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      reject(&Sandboxes.create_sandbox/3)
      expect(Commands, :start, fn %{id: ^earlier_id}, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-linux"))
      # The next follow-up finds it under the new claim's worker.
      assert Repo.reload(earlier).grok_build_worker_id == ours
    end

    test "a sandbox that cannot start ends the waiting turn with the reason", %{integration: integration, ours: ours} do
      expect(Sandboxes, :create_sandbox, fn _, _, _ -> {:error, :no_capacity} end)
      reject(&Commands.start/2)
      expect(Client, :fail, fn "key_test", "a1", message -> assert message =~ "no machine is free" end)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-macos"))
      assert all_enqueued(worker: GrokBuildSessionWorker) == []
    end

    test "a wake with no machine free keeps the paused sandbox and its files", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      sandbox_fixture(
        account: account,
        state: :paused,
        grok_build_integration_id: integration.id,
        grok_build_agent_id: "a1",
        grok_build_worker_id: ours
      )

      expect(Sandboxes, :ensure_running, fn _ -> {:error, :no_capacity} end)
      reject(&Sandboxes.delete/1)
      expect(Client, :fail, fn "key_test", "a1", message -> assert message =~ "no machine is free" end)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-macos"))
    end

    test "a worker that cannot start pauses the sandbox it resumed", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      resumed =
        sandbox_fixture(
          account: account,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "a1",
          grok_build_worker_id: ours
        )

      resumed_id = resumed.id
      stub(Sandboxes, :extend, fn sandbox, _ -> {:ok, sandbox} end)
      expect(Commands, :start, fn _, _ -> {:error, :guest_unreachable} end)
      expect(Client, :fail, fn "key_test", "a1", _ -> :ok end)
      expect(Sandboxes, :pause, fn %{id: ^resumed_id} -> {:ok, resumed} end)
      reject(&Sandboxes.delete/1)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-linux"))
    end

    test "a worker that cannot start deletes the sandbox it created", %{
      account: account,
      integration: integration,
      ours: ours
    } do
      created = sandbox_fixture(account: account)
      created_id = created.id
      expect(Sandboxes, :create_sandbox, fn _, _, _ -> {:ok, created} end)
      expect(Commands, :start, fn _, _ -> {:error, :guest_unreachable} end)
      expect(Client, :fail, fn "key_test", "a1", _ -> :ok end)
      expect(Sandboxes, :delete, fn %{id: ^created_id} -> {:ok, created} end)
      reject(&Sandboxes.pause/1)

      assert :ok = perform_job(GrokBuildSessionWorker, start_args(integration, "a1", ours, "tuist-linux"))
    end
  end

  describe "watch and finish" do
    setup %{account: account, integration: integration, ours: ours} do
      sandbox =
        sandbox_fixture(
          account: account,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "a1",
          grok_build_worker_id: ours
        )

      args = %{
        "phase" => "watch",
        "integration_id" => integration.id,
        "agent_id" => "a1",
        "sandbox_id" => sandbox.id,
        "command_id" => Ecto.UUID.generate(),
        "worker_id" => ours,
        "pool" => "tuist-linux",
        "created" => true,
        "started_at_ms" => System.system_time(:millisecond) - 3_600_000
      }

      %{sandbox: sandbox, args: args}
    end

    test "keeps checking while the worker runs", %{args: args} do
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)
      expect(Commands, :read, fn _, _, _ -> {:ok, %{status: "running"}} end)

      assert {:snooze, 30} = perform_job(GrokBuildSessionWorker, args)
    end

    test "stops watching a sandbox that failed under the worker", %{args: args, sandbox: sandbox} do
      sandbox |> Ecto.Changeset.change(state: :error) |> Repo.update!()
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)
      # A failed guest answers no reads; the watch must not take that for a running worker.
      stub(Commands, :read, fn _, _, _ -> {:error, :guest_unreachable} end)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
      assert [%{args: %{"phase" => "finish"}}] = all_enqueued(worker: GrokBuildSessionWorker)
    end

    test "pauses an idle agent's sandbox and keeps its claim for the next follow-up", %{args: args, sandbox: sandbox} do
      sandbox_id = sandbox.id
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "IDLE"} end)
      expect(Sandboxes, :pause, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      reject(&Client.release/2)
      reject(&Client.fail/3)

      assert :ok = perform_job(GrokBuildSessionWorker, %{args | "phase" => "finish"})
    end

    test "deletes an archived agent's sandbox and releases its claim", %{args: args, sandbox: sandbox} do
      sandbox_id = sandbox.id
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ARCHIVED"} end)
      expect(Sandboxes, :delete, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.pause/1)
      expect(Client, :release, fn _, "a1" -> :ok end)

      assert :ok = perform_job(GrokBuildSessionWorker, %{args | "phase" => "finish"})
    end

    test "a worker that fails right after its start ends the turn with its error instead of pausing", %{
      args: args,
      sandbox: sandbox
    } do
      args = %{args | "phase" => "finish", "started_at_ms" => System.system_time(:millisecond) - 20_000}
      sandbox_id = sandbox.id
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)

      stub(Commands, :read, fn _, _, opts ->
        if opts[:stderr_offset],
          do: {:ok, %{stderr: "starting\nSCM token minting is disabled for this team\n"}},
          else: {:ok, %{status: "exited", exit_code: 1, stderr_size: 60}}
      end)

      expect(Sandboxes, :delete, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.pause/1)

      expect(Client, :fail, fn _, "a1", message ->
        assert message =~ "exited with status 1: SCM token minting is disabled"
        :ok
      end)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
    end

    test "a worker that fails right after waking the agent's sandbox pauses it, keeping its files", %{
      args: args,
      sandbox: sandbox
    } do
      args = %{
        args
        | "phase" => "finish",
          "created" => false,
          "started_at_ms" => System.system_time(:millisecond) - 20_000
      }

      sandbox_id = sandbox.id
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)

      stub(Commands, :read, fn _, _, opts ->
        if opts[:stderr_offset],
          do: {:ok, %{stderr: "network unreachable\n"}},
          else: {:ok, %{status: "exited", exit_code: 1, stderr_size: 20}}
      end)

      expect(Sandboxes, :pause, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      expect(Client, :fail, fn _, "a1", message -> assert message =~ "network unreachable" end)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
    end

    test "a worker that crashed mid-turn is started again on the same claim", %{args: args, ours: ours} do
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)
      reject(&Commands.read/3)
      expect(Client, :session_token, fn "key_test", "a1", ^ours -> {:ok, "fresh"} end)
      reject(&Sandboxes.pause/1)
      reject(&Sandboxes.delete/1)
      reject(&Client.fail/3)

      assert :ok = perform_job(GrokBuildSessionWorker, %{args | "phase" => "finish"})

      assert [%{args: %{"phase" => "start", "worker_id" => ^ours, "pool" => "tuist-linux"} = start}] =
               all_enqueued(worker: GrokBuildSessionWorker)

      refute inspect(start) =~ "fresh"
    end

    test "a worker that stopped cleanly right after its start mid-turn ends the turn instead of looping", %{
      args: args,
      sandbox: sandbox
    } do
      args = %{args | "phase" => "finish", "started_at_ms" => System.system_time(:millisecond) - 20_000}
      expect(Client, :agent_status, fn _, "a1" -> {:ok, "ACTIVE"} end)
      stub(Commands, :read, fn _, _, _ -> {:ok, %{status: "exited", exit_code: 0, stderr_size: 0}} end)
      expect(Sandboxes, :delete, fn _ -> {:ok, sandbox} end)
      reject(&Client.session_token/3)
      expect(Client, :fail, fn _, "a1", message -> assert message =~ "stopped" end)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
      assert all_enqueued(worker: GrokBuildSessionWorker) == []
    end

    test "a disconnected integration deletes the agent's sandbox", %{
      args: args,
      sandbox: sandbox,
      integration: integration
    } do
      integration |> Ecto.Changeset.change(enabled: false, api_key: nil) |> Repo.update!()
      sandbox_id = sandbox.id
      stub(Commands, :cancel, fn _, _ -> {:ok, %{}} end)
      expect(Sandboxes, :delete, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Client.agent_status/2)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
    end
  end

  describe "sweep" do
    test "deletes the paused sandboxes of archived agents and keeps the others", %{
      account: account,
      integration: integration
    } do
      archived =
        sandbox_fixture(
          account: account,
          state: :paused,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "archived"
        )

      sandbox_fixture(
        account: account,
        state: :paused,
        grok_build_integration_id: integration.id,
        grok_build_agent_id: "idle"
      )

      # A running agent's watch looks after it.
      sandbox_fixture(account: account, grok_build_integration_id: integration.id, grok_build_agent_id: "running")

      archived_id = archived.id

      stub(Client, :agent_status, fn
        _, "archived" -> {:ok, "ARCHIVED"}
        _, "idle" -> {:ok, "IDLE"}
      end)

      expect(Sandboxes, :delete, fn %{id: ^archived_id} -> {:ok, archived} end)
      expect(Client, :release, fn "key_test", "archived" -> :ok end)

      assert :ok =
               perform_job(
                 GrokBuildSessionWorker,
                 integration |> GrokBuildSessionWorker.new_sweep() |> Ecto.Changeset.get_change(:args)
               )
    end
  end

  describe "cleanup" do
    test "deletes the sandboxes a disconnected integration left and ends its agents' claims", %{
      account: account,
      integration: integration
    } do
      paused =
        sandbox_fixture(
          account: account,
          state: :paused,
          grok_build_integration_id: integration.id,
          grok_build_agent_id: "a"
        )

      _other = sandbox_fixture(account: account)
      args = integration |> GrokBuildSessionWorker.new_cleanup("key_test", ["a", "b"]) |> Ecto.Changeset.get_change(:args)
      integration |> Ecto.Changeset.change(enabled: false, api_key: nil) |> Repo.update!()
      paused_id = paused.id
      test = self()

      expect(Sandboxes, :delete, fn %{id: ^paused_id} -> {:ok, paused} end)

      expect(Client, :fail, 2, fn "key_test", agent_id, message ->
        assert message =~ "disconnected"
        send(test, {:failed, agent_id})
        :ok
      end)

      assert :ok = perform_job(GrokBuildSessionWorker, args)
      assert_received {:failed, "a"}
      assert_received {:failed, "b"}
    end
  end
end
