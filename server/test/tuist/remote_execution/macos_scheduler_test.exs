defmodule Tuist.RemoteExecution.MacosSchedulerTest do
  # Schedulers are globally registered processes whose tasks reach the
  # database and node stubs from outside the test process.
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.BillingFixtures
  import TuistTestSupport.Fixtures.ProjectsFixtures

  alias Tuist.Cache
  alias Tuist.FeatureFlags
  alias Tuist.Kura
  alias Tuist.RemoteExecution
  alias Tuist.RemoteExecution.MacosScheduler
  alias Tuist.RemoteExecution.UsageEvent
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Xcode

  setup :set_mimic_global

  @hash String.duplicate("a", 64)
  @executor [
    "/usr/bin/sudo",
    "-n",
    "--preserve-env=SBX_EXECUTION_REQUEST,SBX_EXECUTION_TOKEN",
    "/usr/local/libexec/tuist-sandbox/sbx-executor"
  ]

  setup do
    project = project_fixture()
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    stub(FeatureFlags, :macos_remote_execution_enabled?, fn _ -> true end)
    stub(Cache, :issue_cache_token, fn _project, _opts -> {:ok, "scoped-credential", %{}} end)
    stub(Kura, :runner_cache_endpoint_url, fn _account, :linux -> "http://cache.internal" end)
    stub(Kura, :public_cache_endpoint_url, fn _account, "http://cache.internal" -> "https://cache.example" end)
    stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["27.2", "27.3"] end)
    stub(Tuist.Environment, :macos_sandbox_bundles, fn -> [] end)
    stub(Xcode, :template_for, fn _account, template, nil -> {:ok, template} end)

    stub(MacosCapacity, :place, fn sandbox ->
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [node_name: "mac-1", node_uid: "mac-1-uid"])
      {:ok, "mac-1"}
    end)

    # Room for two macOS VMs of 8 vCPUs and 16 GB, past the free plan's one.
    subscription_fixture(account_id: project.account_id, plan: :pro)

    {:ok, _account} =
      RemoteExecution.update_limits(Repo.reload!(project.account), %{
        remote_execution_vcpus_limit: 16,
        remote_execution_memory_gb_limit: 32
      })

    on_exit(fn ->
      if pid = MacosScheduler.whereis(project.account_id) do
        try do
          GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end
      end
    end)

    %{project: project}
  end

  # Records every node command and answers each action with `result`,
  # holding it until the test releases it when `hold` is set.
  defp stub_node(result \\ %{"response" => Base.encode64(<<10, 0>>), "cacheable" => true}, opts \\ []) do
    test = self()

    stub(Nodes, :call, fn "mac-1", command, args, call_opts ->
      send(test, {:node, command, args})

      case command do
        "exec" ->
          if opts[:hold] do
            send(test, {:holding, self()})
            receive do: (:release -> :ok)
          end

          call_opts[:on_stream].({:stdout, JSON.encode!(result) <> "\n"})
          {:ok, %{"exit_code" => 0, "duration_ms" => 1_500}}

        _ ->
          {:ok, %{}}
      end
    end)
  end

  defp submit(project, params, opts \\ [wait: 5_000]),
    do: RemoteExecution.submit(project, Map.merge(%{"hash" => @hash, "size" => 10, "platform" => "darwin"}, params), opts)

  defp vm_rows(project),
    do: Repo.all(from(s in Sandbox, where: s.account_id == ^project.account_id and s.purpose == :remote_execution))

  defp capture_vm_log(fun) do
    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)

    # Use the configured allowlist so a missing field fails the test.
    capture_log([metadata: Application.fetch_env!(:logger, :console)[:metadata]], fun)
  end

  defp log_line(log, event) do
    [line] = Enum.filter(String.split(log, "\n"), &String.contains?(&1, event))
    line
  end

  test "runs actions one after another in one macOS VM, as root through sudo, without billing them", %{
    project: project
  } do
    stub_node()

    assert {:ok, %{done: true, code: 0, cacheable: true} = first} = submit(project, %{})
    assert first.response == Base.encode64(<<10, 0>>)
    assert {:ok, %{done: true, code: 0} = second} = submit(project, %{"size" => 11})

    # A Mac runs only commands that name its incarnation.
    assert_received {:node, "create",
                     %{template: "macos", vcpus: 8, memory_mb: 16_384, xcode_version: "27.2", node_uid: "mac-1-uid"}}

    assert_received {:node, "hold_residency", %{work_id: "remote-execution", node_uid: "mac-1-uid"}}
    assert_received {:node, "exec", %{cmd: @executor, env: env, node_uid: "mac-1-uid"}}
    assert env["SBX_EXECUTION_TOKEN"] == "scoped-credential"
    # A Mac is outside the cluster: it reads the client's cache through its public alias.
    assert %{"instance" => instance, "memory_gb" => 4, "endpoint" => "grpcs://cache.example:443"} =
             JSON.decode!(env["SBX_EXECUTION_REQUEST"])

    assert instance == project.name
    assert_received {:node, "exec", %{cmd: @executor}}
    refute_received {:node, "create", _args}
    refute_received {:node, "delete", _args}

    assert first.sandbox_id == second.sandbox_id
    assert [%{platform: :darwin, state: :running}] = vm_rows(project)
    assert Tuist.ClickHouseRepo.all(from(e in UsageEvent, where: e.account_id == ^project.account_id)) == []
  end

  test "logs a per-action record tying the action's UID, digest and VM together", %{project: project} do
    # Each action in a shared macOS VM runs as its own UID; the executor
    # reports it so the control plane can attribute an artifact a later action
    # finds in the VM to the action that left it.
    stub_node(%{"response" => Base.encode64(<<10, 0>>), "cacheable" => true, "uid" => 700_123})

    log =
      capture_vm_log(fn ->
        assert {:ok, %{done: true, code: 0}} = submit(project, %{"size" => 10, "invocation_id" => "bazel\nrun"})
      end)

    [%{id: sandbox_id}] = vm_rows(project)
    assert log_line(log, "macOS VM ready") =~ "project_id=#{project.id}"
    assert log =~ "remote execution: macOS action usage"
    assert log =~ "sandbox_id=#{sandbox_id}"
    assert log =~ "action_uid=700123"
    assert log =~ "action_digest=#{@hash}/10"
    assert log =~ ~S(invocation_id="bazel\nrun")
    assert_received {:node, "exec", %{env: env}}
    refute Map.has_key?(JSON.decode!(env["SBX_EXECUTION_REQUEST"]), "invocation_id")
  end

  test "a VM runs three one-slot actions at once, and a fourth gets a VM of its own", %{project: project} do
    stub_node(%{"response" => Base.encode64(<<10, 0>>), "cacheable" => true}, hold: true)

    for size <- 1..4, do: assert({:ok, %{done: false}} = submit(project, %{"size" => size}, wait: 0))

    held = for _ <- 1..4, do: holding()
    creates = for {:node, "create", %{sandbox_id: id}} <- flush(), do: id
    assert length(Enum.uniq(creates)) == 2
    Enum.each(held, &send(&1, :release))
  end

  test "an 8 GB action takes two slots, and a larger one is refused", %{project: project} do
    stub_node(%{"response" => Base.encode64(<<10, 0>>), "cacheable" => true}, hold: true)

    assert {:ok, %{done: false}} = submit(project, %{"size" => 1, "memory_gb" => 8}, wait: 0)
    assert {:ok, %{done: false}} = submit(project, %{"size" => 2, "memory_gb" => 8}, wait: 0)
    held = for _ <- 1..2, do: holding()
    assert length(Enum.uniq(for {:node, "create", %{sandbox_id: id}} <- flush(), do: id)) == 2

    assert {:ok, %{done: true, code: 9, message: message}} = submit(project, %{"size" => 3, "memory_gb" => 16})
    assert message =~ "at most 8 GB"
    Enum.each(held, &send(&1, :release))
  end

  test "a VM whose executor asks to drain is deleted, and the next action boots another", %{project: project} do
    stub_node(%{
      "response" => Base.encode64(<<10, 0>>),
      "cacheable" => true,
      "drain" => true,
      "drain_reason" => "a process outlived the action"
    })

    # The delete names the host's current incarnation, which a re-registered Mac changes.
    stub(Nodes, :lookup, fn "mac-1" -> {:ok, self(), %{generation: "mac-1-uid-2"}} end)

    log =
      capture_vm_log(fn ->
        assert {:ok, %{done: true, code: 0, sandbox_id: drained}} = submit(project, %{})
        assert_receive {:node, "delete", %{sandbox_id: ^drained, node_uid: "mac-1-uid-2"}}, 2_000
      end)

    assert_received {:node, "create", %{sandbox_id: drained}}
    failed = log_line(log, "remote execution: macOS executor failed")
    assert failed =~ "sandbox_id=#{drained}"
    assert failed =~ "project_id=#{project.id}"
    assert failed =~ "a process outlived the action"
    assert log_line(log, "macOS VM usage") =~ "reason=drained"

    assert {:ok, %{done: true, code: 0, sandbox_id: next}} = submit(project, %{"size" => 11})
    assert next != drained
  end

  test "each Xcode gets its own VMs, and an Xcode the fleet does not serve is refused", %{project: project} do
    stub_node()

    assert {:ok, %{done: true, code: 0}} = submit(project, %{"xcode_version" => "27.3"})
    assert_received {:node, "create", %{template: "macos-xcode-27-3", xcode_version: "27.3"}}
    assert_received {:node, "exec", %{env: env}}
    assert %{"xcode_version" => "27.3"} = JSON.decode!(env["SBX_EXECUTION_REQUEST"])

    assert {:ok, %{done: true, code: 0}} = submit(project, %{"size" => 11})
    assert_received {:node, "create", %{template: "macos"}}

    assert {:ok, %{done: true, code: 9, message: message}} = submit(project, %{"size" => 12, "xcode_version" => "26.4"})
    assert message =~ "Xcode 26.4 is not available"
  end

  test "a project at the account's limits gets the room of the VM idle longest", %{project: project} do
    stub_node()
    stub(Tuist.Environment, :remote_execution_macos_idle_seconds, fn -> 1 end)
    other = project_fixture(account: project.account)

    assert {:ok, %{done: true, sandbox_id: first}} = submit(project, %{})
    assert {:ok, %{done: true, sandbox_id: second}} = submit(project, %{"xcode_version" => "27.3"})
    Process.sleep(1_100)

    log =
      capture_vm_log(fn ->
        # Well before the 15 s after which a preparation would be tried again.
        assert {:ok, %{done: true, code: 0, sandbox_id: third}} = submit(other, %{}, wait: 3_000)
        refute third in [first, second]
        assert_received {:node, "delete", %{sandbox_id: ^first}}
        refute_received {:node, "delete", %{sandbox_id: ^second}}
      end)

    usage = log_line(log, "macOS VM usage")
    assert usage =~ "sandbox_id=#{first}"
    assert "project_id=#{project.id}" in String.split(usage)
    assert usage =~ "reason=yielded"
    assert usage =~ "waiting_project_id=#{other.id}"
    assert usage =~ "template=#{Xcode.template(nil)}"
  end

  test "macOS actions need the account's flag", %{project: project} do
    stub(FeatureFlags, :macos_remote_execution_enabled?, fn _ -> false end)
    reject(&Nodes.call/4)

    assert {:error, :macos_unavailable} = submit(project, %{})
  end

  test "operations are found through the account's macOS scheduler", %{project: project} do
    stub_node(%{"response" => Base.encode64(<<10, 0>>), "cacheable" => true}, hold: true)

    assert {:ok, %{id: id, done: false}} = submit(project, %{}, wait: 0)
    assert_receive {:holding, task}, 2_000
    assert {:ok, %{id: ^id, state: "executing"}} = RemoteExecution.await(project, id, "queued", wait: 1_000)
    send(task, :release)
    assert {:ok, %{id: ^id, done: true}} = RemoteExecution.await(project, id, "executing", wait: 2_000)
  end

  defp holding do
    assert_receive {:holding, task}, 2_000
    task
  end

  defp flush(acc \\ []) do
    receive do
      message -> flush([message | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end
end
