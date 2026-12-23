defmodule Tuist.Sandboxes.Workers.DevinWorkersTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegration
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Workers.DevinPollWorker
  alias Tuist.Sandboxes.Workers.DevinSessionWorker

  setup do
    account = account_fixture()

    integration =
      Repo.insert!(%DevinIntegration{
        account_id: account.id,
        api_token: "cog_test",
        linux_outpost_id: "op_linux",
        macos_outpost_id: "op_mac",
        xcode_version: "26.1",
        max_sessions: 2
      })

    %{account: account, integration: integration, acceptor: "tuist-" <> integration.id}
  end

  defp entry(session_id, extra \\ %{}) do
    Map.merge(
      %{
        "metadata" => %{"session_id" => session_id},
        "spec" => %{"kind" => "new", "remote_binary_sha" => "abc123"},
        "status" => %{"session_status" => "pending"}
      },
      extra
    )
  end

  defp claimed(session_id),
    do: entry(session_id, %{"status" => %{"connect_token" => "ct-#{session_id}", "gateway_url" => "wss://gw"}})

  defp start_args(integration, session_id, platform, network_policy \\ nil) do
    claimed = put_in(claimed(session_id), ["spec", "network_policy"], network_policy)

    integration
    |> DevinSessionWorker.new_start(claimed, platform)
    |> Ecto.Changeset.get_change(:args)
  end

  # Devin's queues by outpost and phase.
  defp stub_queues(queues) do
    stub(Client, :devins, fn "cog_test", %{outpost: outpost, phase: phase} ->
      {:ok, Map.get(queues, {outpost, phase}, [])}
    end)
  end

  describe "polling" do
    test "counts sessions Tuist holds claimed, even before their sandbox exists, against max_sessions", %{
      integration: integration,
      acceptor: acceptor
    } do
      # "held" is claimed and its start is still queued: it has no sandbox yet.
      stub_queues(%{
        {"op_linux", "claimed"} => [entry("held")],
        {"op_mac", "pending"} => [entry("s1"), entry("s2")]
      })

      expect(Client, :claim, fn "cog_test", "s1", ^acceptor -> {:ok, claimed("s1")} end)

      assert {:ok, 1} = DevinPollWorker.poll(integration)

      assert [job] = all_enqueued(worker: DevinSessionWorker)
      assert %{"phase" => "start", "session_id" => "s1", "platform" => "darwin"} = job.args
      assert job.queue == "devin"
      # The connect token never sits in the job in the clear.
      refute inspect(job.args) =~ "ct-s1"
    end

    test "hands a session back when an earlier start of it is still queued", %{
      integration: integration,
      acceptor: acceptor
    } do
      {:ok, _} = integration |> DevinSessionWorker.new_start(claimed("s1"), :linux) |> Oban.insert()
      stub_queues(%{{"op_linux", "pending"} => [entry("s1")]})
      expect(Client, :claim, fn _, "s1", ^acceptor -> {:ok, claimed("s1")} end)
      expect(Client, :release, fn "cog_test", "s1", ^acceptor -> :ok end)

      assert {:ok, 0} = DevinPollWorker.poll(integration)
      assert [_only_the_earlier_one] = all_enqueued(worker: DevinSessionWorker)
    end

    test "leaves a session whose start just ran in the queue", %{integration: integration} do
      integration
      |> DevinSessionWorker.new_start(claimed("s1"), :linux)
      |> Ecto.Changeset.put_change(:state, "completed")
      |> Ecto.Changeset.put_change(:attempted_at, DateTime.utc_now())
      |> Repo.insert!()

      stub_queues(%{{"op_linux", "pending"} => [entry("s1")]})
      reject(&Client.claim/3)

      assert {:ok, 0} = DevinPollWorker.poll(integration)
    end

    test "a token Devin lets read but not claim reports an error", %{integration: integration} do
      stub_queues(%{{"op_linux", "pending"} => [entry("s1")]})
      stub(Client, :claim, fn _, "s1", _ -> {:error, :unauthorized} end)

      assert {:error, :unauthorized} = DevinPollWorker.poll(integration)

      expect(Client, :org_id, fn _token -> {:ok, "org-backfilled"} end)
      assert :ok = perform_job(DevinPollWorker, %{integration_id: integration.id})
      integration = Repo.reload(integration)
      assert integration.last_error =~ "Outposts write"
      # An integration connected before Tuist kept its organization gets it on its next poll.
      assert integration.devin_org_id == "org-backfilled"
    end

    test "a session another worker claimed first starts nothing", %{integration: integration} do
      stub_queues(%{{"op_linux", "pending"} => [entry("s1")]})
      expect(Client, :claim, fn _, "s1", _ -> {:error, :conflict} end)

      assert {:ok, 0} = DevinPollWorker.poll(integration)
      assert all_enqueued(worker: DevinSessionWorker) == []
    end
  end

  describe "start" do
    test "creates a Mac for the session and runs devin-remote with the decrypted connect token", %{
      account: account,
      integration: integration
    } do
      integration_id = integration.id

      expect(Sandboxes, :create_sandbox, fn _account, attrs, opts ->
        assert %{
                 platform: :darwin,
                 xcode_version: "26.1",
                 devin_integration_id: ^integration_id,
                 devin_session_id: "s1",
                 lifetime_seconds: 3600
               } = attrs

        # A refused create must not leave an error row for the next start to trip on.
        assert opts[:discard_refused]

        {:ok,
         sandbox_fixture(
           account: account,
           platform: :darwin,
           devin_integration_id: integration_id,
           devin_session_id: "s1"
         )}
      end)

      expect(Commands, :start, fn _sandbox, %{command: script, env: env} ->
        assert script == DevinSessionWorker.remote_script()
        assert env["DEVIN_OUTPOST_CONNECT_TOKEN"] == "ct-s1"
        assert env["DEVIN_OUTPOST_GATEWAY_URL"] == "wss://gw"
        assert env["DEVIN_OUTPOST_SESSION_ID"] == "s1"
        assert env["DEVIN_REMOTE_SHA"] == "abc123"
        assert env["TUIST_URL"]
        {:ok, %{id: Ecto.UUID.generate()}}
      end)

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :darwin))
      assert [%{args: %{"phase" => "watch", "session_id" => "s1"}}] = all_enqueued(worker: DevinSessionWorker)
    end

    test "resumes the sandbox a suspended session left instead of creating one", %{
      account: account,
      integration: integration
    } do
      sandbox =
        sandbox_fixture(account: account, state: :paused, devin_integration_id: integration.id, devin_session_id: "s1")

      sandbox_id = sandbox.id
      reject(&Sandboxes.create_sandbox/3)
      expect(Sandboxes, :ensure_running, fn %{id: ^sandbox_id} = s -> {:ok, %{s | state: :running}} end)
      stub(Sandboxes, :extend, fn s, _ -> {:ok, s} end)
      expect(Commands, :start, fn %{id: ^sandbox_id}, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux))
    end

    test "gives a new sandbox the session's network policy in place of the account's default", %{
      account: account,
      integration: integration
    } do
      {:ok, _} = EgressPolicies.create(account.id, %{name: "strict", egress: %{}, default: true})
      test = self()

      expect(Sandboxes, :create_sandbox, fn _account, attrs, _opts ->
        send(test, {:attrs, attrs})
        {:ok, sandbox_fixture(account: account)}
      end)

      expect(Commands, :start, fn _, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)

      # What Tuist can't match stays blocked, and the session is told.
      expect(Client, :operator_message, fn _, "s1", message ->
        assert message =~ "api-*.corp.com"
        refute message =~ "registry.npmjs.org"
        refute message =~ "2001:db8"
      end)

      policy = %{
        "enabled" => true,
        "allow" => [
          %{"hostname" => "registry.npmjs.org"},
          %{"hostname" => "*.corp.com"},
          %{"hostname" => "api-*.corp.com"},
          %{"ipv4" => "10.0.0.0/8"},
          %{"ipv6" => "2001:db8::/32"}
        ]
      }

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux, policy))
      assert_received {:attrs, attrs}
      assert attrs.egress == %{"cidrs" => ["10.0.0.0/8"], "domains" => ["registry.npmjs.org", "*.corp.com"]}
      refute Map.has_key?(attrs, :egress_policy_id)
      assert attrs.agent_hosts == ["*.devin.ai", "gw"]
    end

    test "a session without a network policy gets the account's default", %{
      account: account,
      integration: integration
    } do
      {:ok, default} = EgressPolicies.create(account.id, %{name: "strict", egress: %{}, default: true})
      test = self()

      expect(Sandboxes, :create_sandbox, fn _account, attrs, _opts ->
        send(test, {:attrs, attrs})
        {:ok, sandbox_fixture(account: account)}
      end)

      expect(Commands, :start, fn _, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)

      policy = %{"enabled" => false, "allow" => []}
      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux, policy))
      assert_received {:attrs, %{egress_policy_id: id}}
      assert id == default.id
    end

    test "applies the policy of a resumed session before its sandbox wakes, and doesn't wake it otherwise", %{
      account: account,
      integration: integration
    } do
      sandbox =
        sandbox_fixture(account: account, state: :paused, devin_integration_id: integration.id, devin_session_id: "s1")

      args = start_args(integration, "s1", :linux, %{"enabled" => true, "allow" => []})

      # The fixture's node is not connected, so the policy can't reach it.
      stub(Nodes, :lookup, fn _ -> {:error, :not_connected} end)
      reject(&Sandboxes.ensure_running/1)
      expect(Client, :operator_message, fn _, "s1", message -> assert message =~ "network policy" end)
      expect(Client, :release, fn _, "s1", _ -> :ok end)
      sandbox |> Ecto.Changeset.change(node_name: "node-a") |> Repo.update!()
      assert :ok = perform_job(DevinSessionWorker, args)
      assert Repo.reload!(sandbox).egress == nil
    end

    test "a resumed session wakes under its new policy", %{account: account, integration: integration} do
      sandbox =
        sandbox_fixture(
          account: account,
          state: :paused,
          node_name: "node-a",
          devin_integration_id: integration.id,
          devin_session_id: "s1"
        )

      stub(Nodes, :lookup, fn "node-a" -> {:ok, self(), %{egress: true, egress_changes: true}} end)

      expect(Nodes, :call, fn "node-a", "set_egress", %{egress: egress}, _opts ->
        assert "pypi.org" in egress.domains
        assert "*.devin.ai" in egress.domains
        {:ok, %{}}
      end)

      expect(Sandboxes, :ensure_running, fn s ->
        assert s.egress["domains"] == ["pypi.org"]
        {:ok, %{s | state: :running}}
      end)

      stub(Sandboxes, :extend, fn s, _ -> {:ok, s} end)
      expect(Commands, :start, fn _, _ -> {:ok, %{id: Ecto.UUID.generate()}} end)
      policy = %{"enabled" => true, "allow" => [%{"hostname" => "pypi.org"}]}

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux, policy))
      assert Repo.reload!(sandbox).egress["domains"] == ["pypi.org"]
    end

    test "a sandbox that cannot start tells the session why, then releases the claim", %{
      integration: integration,
      acceptor: acceptor
    } do
      expect(Sandboxes, :create_sandbox, fn _, _, _ -> {:error, :no_capacity} end)
      reject(&Commands.start/2)
      expect(Client, :operator_message, fn "cog_test", "s1", message -> assert message =~ "no machine is free" end)
      expect(Client, :release, fn "cog_test", "s1", ^acceptor -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux))
      assert all_enqueued(worker: DevinSessionWorker) == []
    end

    test "deletes the sandbox it created when devin-remote can't start", %{
      account: account,
      integration: integration
    } do
      # Returned by the mocked create; not yet the session's row, so the start creates.
      created = sandbox_fixture(account: account)
      created_id = created.id
      expect(Sandboxes, :create_sandbox, fn _, _, _ -> {:ok, created} end)
      expect(Commands, :start, fn _, _ -> {:error, :timeout} end)
      expect(Sandboxes, :delete, fn %{id: ^created_id} -> {:ok, created} end)
      stub(Client, :operator_message, fn _, _, _ -> {:ok, %{}} end)
      expect(Client, :release, fn _, "s1", _ -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux))
    end

    test "gives up on a failed sandbox it can't delete instead of trying again forever", %{
      account: account,
      integration: integration
    } do
      failed =
        sandbox_fixture(account: account, state: :error, devin_integration_id: integration.id, devin_session_id: "s1")

      expect(Sandboxes, :delete, 1, fn _ -> {:error, :archive_unavailable} end)
      reject(&Sandboxes.create_sandbox/3)
      stub(Client, :operator_message, fn _, _, _ -> {:ok, %{}} end)
      expect(Client, :release, fn _, "s1", _ -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, start_args(integration, "s1", :linux))
      assert Repo.reload(failed)
    end
  end

  describe "watch and finish" do
    setup %{account: account, integration: integration} do
      sandbox = sandbox_fixture(account: account, devin_integration_id: integration.id, devin_session_id: "s1")

      args = %{
        "phase" => "watch",
        "integration_id" => integration.id,
        "session_id" => "s1",
        "sandbox_id" => sandbox.id,
        "command_id" => Ecto.UUID.generate()
      }

      %{sandbox: sandbox, args: args}
    end

    defp finishing(args, deadline_offset_ms),
      do: Map.merge(args, %{"phase" => "finish", "deadline_ms" => System.system_time(:millisecond) + deadline_offset_ms})

    test "keeps checking while the worker runs and the claim is ours", %{args: args, acceptor: acceptor} do
      expect(Client, :devin, fn _, "s1" ->
        {:ok, entry("s1", %{"status" => %{"acceptor_id" => acceptor, "session_status" => "running"}})}
      end)

      expect(Commands, :read, fn _, _, _ -> {:ok, %{status: "running"}} end)

      assert {:snooze, 30} = perform_job(DevinSessionWorker, args)
    end

    test "a failed check after an hour of snoozes retries within seconds" do
      # 120 snoozes spent no attempt; one real attempt failed.
      backoff = DevinSessionWorker.backoff(%Oban.Job{attempt: 1, max_attempts: 3, meta: %{"snoozed" => 120}})
      assert backoff <= 30
    end

    test "stops a worker whose claim another acceptor took", %{args: args} do
      expect(Client, :devin, fn _, "s1" -> {:ok, entry("s1", %{"status" => %{"acceptor_id" => "someone-else"}})} end)
      expect(Commands, :cancel, fn _, _ -> {:ok, %{}} end)

      assert :ok = perform_job(DevinSessionWorker, args)
      assert [%{args: %{"phase" => "finish"}}] = all_enqueued(worker: DevinSessionWorker)
    end

    test "pauses a suspended session's sandbox so its resume finds its files", %{
      args: args,
      sandbox: sandbox,
      acceptor: acceptor
    } do
      sandbox_id = sandbox.id
      expect(Client, :devin, fn _, "s1" -> {:ok, entry("s1", %{"status" => %{"session_status" => "suspended"}})} end)
      expect(Sandboxes, :pause, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      expect(Client, :release, fn _, "s1", ^acceptor -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, finishing(args, 30_000))
    end

    test "deletes an ended session's sandbox", %{args: args, sandbox: sandbox} do
      sandbox_id = sandbox.id
      expect(Client, :devin, fn _, "s1" -> {:ok, nil} end)
      expect(Client, :session_status, fn _, "s1" -> {:ok, "terminated"} end)
      expect(Sandboxes, :delete, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.pause/1)
      expect(Client, :release, fn _, "s1", _ -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, finishing(args, 30_000))
    end

    test "pauses a sleeping session's sandbox that Devin dropped from the queue", %{
      args: args,
      sandbox: sandbox
    } do
      sandbox_id = sandbox.id
      expect(Client, :devin, fn _, "s1" -> {:ok, nil} end)
      expect(Client, :session_status, fn _, "s1" -> {:ok, "suspended"} end)
      expect(Sandboxes, :pause, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      expect(Client, :release, fn _, "s1", _ -> :ok end)

      assert :ok = perform_job(DevinSessionWorker, finishing(args, 30_000))
    end

    test "waits for Devin to report how a session ended", %{args: args} do
      expect(Client, :devin, fn _, "s1" -> {:ok, entry("s1", %{"status" => %{"session_status" => "running"}})} end)
      reject(&Sandboxes.delete/1)

      assert {:snooze, 5} = perform_job(DevinSessionWorker, finishing(args, 30_000))
    end

    test "keeps the files when Devin can't be reached to say how the session ended", %{
      args: args,
      sandbox: sandbox
    } do
      sandbox_id = sandbox.id
      expect(Client, :devin, fn _, "s1" -> {:error, {:http, 503}} end)
      expect(Sandboxes, :pause, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Sandboxes.delete/1)
      stub(Client, :release, fn _, _, _ -> {:error, {:http, 503}} end)

      assert :ok = perform_job(DevinSessionWorker, finishing(args, -1))
    end

    test "a disconnected integration deletes the session's sandbox", %{
      args: args,
      sandbox: sandbox,
      integration: integration
    } do
      integration |> Ecto.Changeset.change(enabled: false, api_token: nil) |> Repo.update!()
      sandbox_id = sandbox.id
      stub(Commands, :cancel, fn _, _ -> {:ok, %{}} end)
      expect(Sandboxes, :delete, fn %{id: ^sandbox_id} -> {:ok, sandbox} end)
      reject(&Client.devin/2)

      assert :ok = perform_job(DevinSessionWorker, args)
    end
  end

  describe "cleanup" do
    test "deletes every sandbox a disconnected integration left, paused ones included", %{
      account: account,
      integration: integration
    } do
      paused =
        sandbox_fixture(account: account, state: :paused, devin_integration_id: integration.id, devin_session_id: "a")

      running = sandbox_fixture(account: account, devin_integration_id: integration.id, devin_session_id: "b")
      _other = sandbox_fixture(account: account)
      integration = integration |> Ecto.Changeset.change(enabled: false, api_token: nil) |> Repo.update!()
      expected = MapSet.new([paused.id, running.id])
      test = self()

      expect(Sandboxes, :delete, 2, fn sandbox ->
        send(test, {:deleted, sandbox.id})
        {:ok, sandbox}
      end)

      assert :ok =
               perform_job(
                 DevinSessionWorker,
                 integration |> DevinSessionWorker.new_cleanup() |> Map.get(:changes) |> Map.get(:args)
               )

      assert_received {:deleted, a}
      assert_received {:deleted, b}
      assert MapSet.new([a, b]) == expected
    end
  end
end
