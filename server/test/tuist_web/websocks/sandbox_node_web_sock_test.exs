defmodule TuistWeb.SandboxNodeWebSockTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Nodes
  alias TuistWeb.SandboxNodeWebSock

  # The test process plays the socket process: it runs the callbacks, so
  # it is the process tracked in presence and subscribed to the node's
  # topic, and a `Nodes.call/4` from any other process lands its command
  # message here.
  setup do
    stub(Sandboxes, :reconcile_node_report, fn _node, _report -> :ok end)
    node_name = "node-#{System.unique_integer([:positive])}"
    {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
    %{node_name: node_name, state: state}
  end

  defp text(frame), do: {JSON.encode!(frame), [opcode: :text]}

  defp hello(node_name, overrides \\ %{}) do
    Map.merge(
      %{
        "type" => "hello",
        "node" => node_name,
        "daemon_version" => "1.0.0",
        "firecracker_version" => "1.10.0",
        "capacity" => %{"memory_bytes" => 64_000_000_000, "cpus" => 32},
        "disk" => %{
          "total_bytes" => 2_000_000_000_000,
          "available_bytes" => 1_500_000_000_000,
          "sandboxes_bytes" => 3_000_000_000,
          "templates_bytes" => 6_000_000_000,
          "budget_bytes" => 200_000_000_000
        },
        "templates" => [%{"name" => "default", "tag" => "sha-1", "ready" => true}],
        "sandboxes" => []
      },
      overrides
    )
  end

  # Presence converges asynchronously, so lookups right after a track or
  # an untrack are polled briefly instead of asserted once.
  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(10) && eventually(fun, attempts - 1)
    end
  end

  test "hello tracks the node with its templates and reconciles its sandboxes", %{
    node_name: node_name,
    state: state
  } do
    test_pid = self()
    report = hello(node_name, %{"sandboxes" => [%{"id" => Ecto.UUID.generate(), "state" => "running"}]})

    expect(Sandboxes, :reconcile_node_report, fn ^node_name, ^report ->
      send(test_pid, :reconciled)
      :ok
    end)

    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(report), state)
    assert state.tracked?
    assert_received :reconciled
    assert eventually(fn -> Nodes.connected?(node_name) end)

    assert [
             %{
               name: ^node_name,
               templates: [%{name: "default", tag: "sha-1", ready: true}],
               capacity: %{cpus: 32},
               disk: %{
                 available_bytes: 1_500_000_000_000,
                 sandboxes_bytes: 3_000_000_000,
                 budget_bytes: 200_000_000_000
               },
               pid: pid,
               node: erlang_node,
               connected_at: %DateTime{}
             }
           ] = Enum.filter(Nodes.connected_nodes(), &(&1.name == node_name))

    assert pid == self()
    assert erlang_node == node()

    ready = fn template ->
      Enum.filter(Capacity.ready_nodes(template), &(&1.name == node_name))
    end

    assert [%{name: ^node_name}] = ready.("default")
    assert [] = ready.("missing")

    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
    assert eventually(fn -> not Nodes.connected?(node_name) end)
  end

  test "a call from a process that did not track the socket reaches it and stream frames reach the caller", %{
    node_name: node_name,
    state: state
  } do
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
    test_pid = self()

    task =
      Task.async(fn ->
        on_stream = fn chunk -> send(test_pid, {:chunk, chunk}) end
        Nodes.call(node_name, "exec", %{sandbox_id: "s1", cmd: ["ls"]}, on_stream: on_stream)
      end)

    assert_receive {:sandbox_command, ref, "exec", %{sandbox_id: "s1"}, from}
    assert from == task.pid

    assert {:push, {:text, frame}, state} =
             SandboxNodeWebSock.handle_info(
               {:sandbox_command, ref, "exec", %{sandbox_id: "s1", cmd: ["ls"]}, from},
               state
             )

    assert %{"type" => "command", "id" => "c1", "op" => "exec", "args" => %{"sandbox_id" => "s1", "cmd" => ["ls"]}} =
             JSON.decode!(frame)

    stream = %{"type" => "stream", "id" => "c1", "stream" => "stdout", "data_b64" => Base.encode64("hello\n")}
    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(stream), state)

    result = %{"type" => "result", "id" => "c1", "ok" => true, "data" => %{"exit_code" => 0}}
    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(result), state)

    assert {:ok, %{"exit_code" => 0}} = Task.await(task)
    assert_received {:chunk, {:stdout, "hello\n"}}
    assert state.pending == %{}

    failed = Task.async(fn -> Nodes.call(node_name, "pause", %{sandbox_id: "s1"}, []) end)
    assert_receive {:sandbox_command, ref, "pause", args, from}
    assert {:push, _frame, state} = SandboxNodeWebSock.handle_info({:sandbox_command, ref, "pause", args, from}, state)

    error = %{"type" => "result", "id" => "c2", "ok" => false, "error" => "worker running"}
    assert {:ok, _state} = SandboxNodeWebSock.handle_in(text(error), state)
    assert {:error, "worker running"} = Task.await(failed)
  end

  test "terminate fails the pending commands and releases the node", %{node_name: node_name, state: state} do
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)

    task = Task.async(fn -> Nodes.call(node_name, "create", %{sandbox_id: "s1"}, []) end)
    assert_receive {:sandbox_command, ref, "create", args, from}
    assert {:push, _frame, state} = SandboxNodeWebSock.handle_info({:sandbox_command, ref, "create", args, from}, state)

    assert :ok = SandboxNodeWebSock.terminate(:remote, state)
    assert {:error, :node_disconnected} = Task.await(task)
    assert eventually(fn -> not Nodes.connected?(node_name) end)
    assert {:error, :not_connected} = Nodes.call(node_name, "create", %{}, [])
  end

  test "a socket that dies mid-call fails the call with node_disconnected", %{node_name: node_name} do
    test_pid = self()

    {:ok, socket} =
      Task.start(fn ->
        {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
        {:ok, _state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
        send(test_pid, :tracked)

        receive do
          {:sandbox_command, _ref, "exec", _args, _from} -> :ok
        end
      end)

    assert_receive :tracked
    assert eventually(fn -> match?({:ok, ^socket, _info}, Nodes.lookup(node_name)) end)

    assert {:error, :node_disconnected} = Nodes.call(node_name, "exec", %{sandbox_id: "s1", cmd: ["ls"]}, [])
  end

  test "a call waits for a node that becomes visible shortly after, and gives up after the wait", %{
    node_name: node_name
  } do
    assert {:error, :not_connected} = Nodes.await_lookup(node_name, 300)

    test_pid = self()

    {:ok, socket} =
      Task.start(fn ->
        Process.sleep(400)
        {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
        {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
        send(test_pid, :tracked)

        receive do
          {:sandbox_command, _ref, "status", _args, _from} = message ->
            {:push, _frame, state} = SandboxNodeWebSock.handle_info(message, state)
            result = %{"type" => "result", "id" => "c1", "ok" => true, "data" => %{"state" => "running"}}
            {:ok, _state} = SandboxNodeWebSock.handle_in(text(result), state)
        end

        receive do
          :stop -> :ok
        end
      end)

    assert {:ok, %{"state" => "running"}} =
             Nodes.call(node_name, "status", %{sandbox_id: "s1"}, presence_wait_ms: 5_000)

    assert_received :tracked
    send(socket, :stop)
  end

  test "a reconnect supersedes the previous socket", %{node_name: node_name, state: state} do
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)

    replacement =
      Task.async(fn ->
        {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
        {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
        {:ok, pid, _info} = Nodes.lookup(node_name)
        {pid, state}
      end)

    assert_receive :sandbox_node_superseded

    assert {:stop, :normal, {1000, "superseded"}, state} =
             SandboxNodeWebSock.handle_info(:sandbox_node_superseded, state)

    assert :ok = SandboxNodeWebSock.terminate(:normal, state)

    assert {pid, _state} = Task.await(replacement)
    assert pid == replacement.pid
  end

  defp macos_socket(node_name, control_uid) do
    identity = %{platform: "darwin", generation: "node-uid", control_uid: control_uid}
    {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name, identity: identity})
    darwin = %{"platform" => "darwin", "generation" => "node-uid", "control_uid" => control_uid}
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name, darwin)), state)
    state
  end

  # Runs a node connection in another process until it is told to stop.
  defp replacement_socket(node_name, control_uid) do
    test_pid = self()

    {:ok, pid} =
      Task.start(fn ->
        macos_socket(node_name, control_uid)
        send(test_pid, :replaced)

        receive do
          :stop -> :ok
        end
      end)

    assert_receive :replaced
    pid
  end

  defp running_command(node_name, state) do
    running = Task.async(fn -> Nodes.call(node_name, "exec", %{sandbox_id: "s1", cmd: ["sleep", "3"]}, []) end)
    assert_receive {:sandbox_command, ref, "exec", args, from}
    assert {:push, _frame, state} = SandboxNodeWebSock.handle_info({:sandbox_command, ref, "exec", args, from}, state)
    {running, state}
  end

  # A macOS host hands its connection over to a new control Pod's: the new
  # one connects while the old one still runs a command.
  test "a control Pod handover answers the old connection's commands before it closes", %{node_name: node_name} do
    {running, state} = running_command(node_name, macos_socket(node_name, "old-control"))
    replacement = replacement_socket(node_name, "new-control")

    assert_receive {:sandbox_node_superseded, "new-control"} = superseded
    assert {:ok, state} = SandboxNodeWebSock.handle_info(superseded, state)
    assert eventually(fn -> match?({:ok, ^replacement, _info}, Nodes.lookup(node_name)) end)

    result = %{"type" => "result", "id" => "c1", "ok" => true, "data" => %{"exit_code" => 0}}
    assert {:stop, :normal, {1000, "superseded"}, state} = SandboxNodeWebSock.handle_in(text(result), state)

    assert {:ok, %{"exit_code" => 0}} = Task.await(running)
    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
    assert {:ok, ^replacement, _info} = Nodes.lookup(node_name)
    send(replacement, :stop)
  end

  # The same control Pod connects again after its connection dropped, so the
  # old one will never answer.
  test "a reconnect of the same connection fails its pending commands at once", %{node_name: node_name} do
    {running, state} = running_command(node_name, macos_socket(node_name, "control"))
    replacement = replacement_socket(node_name, "control")

    assert_receive {:sandbox_node_superseded, "control"} = superseded
    assert {:stop, :normal, {1000, "superseded"}, state} = SandboxNodeWebSock.handle_info(superseded, state)
    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
    assert {:error, :node_disconnected} = Task.await(running)
    send(replacement, :stop)
  end

  # A Linux node on a draining server moves to another connection while an
  # archive still runs: the old socket exits once the new connection's
  # socket takes the command, and the result reaches the original caller
  # whether it arrives after the handover or just before it.
  for result_first? <- [false, true] do
    test "a draining server hands a node's running commands to its new connection (result first: #{result_first?})",
         %{node_name: node_name} do
      test_pid = self()

      old =
        Task.async(fn ->
          {:ok, state} = SandboxNodeWebSock.init(%{node_name: node_name})
          {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name, %{"handover" => true})), state)
          send(test_pid, :tracked)

          assert_receive {:sandbox_command, _ref, "archive", _args, _from} = command, 1_000
          {:push, {:text, command}, state} = SandboxNodeWebSock.handle_info(command, state)
          send(test_pid, {:command_id, JSON.decode!(command)["id"]})

          stub(Tuist.Draining, :draining?, fn -> true end)
          {:push, {:text, reconnect}, state} = SandboxNodeWebSock.handle_info(:drain_check, state)
          send(test_pid, {:reconnect, JSON.decode!(reconnect)})

          assert_receive :sandbox_node_superseded, 1_000
          {:ok, state} = SandboxNodeWebSock.handle_info(:sandbox_node_superseded, state)
          assert_receive {:sandbox_node_adopted, _answered, _waiting, _pid} = adopted, 1_000
          {:stop, :normal, {1000, "handed over"}, state} = SandboxNodeWebSock.handle_info(adopted, state)
          :ok = SandboxNodeWebSock.terminate(:normal, state)
          state.pending
        end)

      assert_receive :tracked, 1_000
      assert eventually(fn -> match?({:ok, pid, _info} when pid == old.pid, Nodes.lookup(node_name)) end)
      running = Task.async(fn -> Nodes.call(node_name, "archive", %{sandbox_id: "s1"}, []) end)
      assert_receive {:command_id, id}, 1_000
      assert_receive {:reconnect, %{"type" => "reconnect"}}, 1_000
      result = %{"type" => "result", "id" => id, "ok" => true, "data" => %{"bytes" => 42}}

      replacement =
        Task.async(fn ->
          {:ok, new} = SandboxNodeWebSock.init(%{node_name: node_name})
          {:ok, new} = SandboxNodeWebSock.handle_in(text(hello(node_name, %{"handover" => true})), new)
          new = if unquote(result_first?), do: elem(SandboxNodeWebSock.handle_in(text(result), new), 1), else: new

          assert_receive {:sandbox_node_adopt, _old, _offered} = adopt, 1_000
          {:ok, new} = SandboxNodeWebSock.handle_info(adopt, new)
          assert_receive :old_socket_exited, 1_000
          {:ok, new} = if unquote(result_first?), do: {:ok, new}, else: SandboxNodeWebSock.handle_in(text(result), new)
          new
        end)

      # The old socket hands over everything and exits before the new one
      # answers.
      assert Task.await(old) == %{}
      send(replacement.pid, :old_socket_exited)

      assert %{pending: pending, unclaimed: unclaimed} = Task.await(replacement)
      assert pending == %{} and unclaimed == %{}
      assert {:ok, %{"bytes" => 42}} = Task.await(running)
    end
  end

  test "a draining server lets a node that cannot reconnect fail its commands as before", %{
    node_name: node_name,
    state: state
  } do
    stub(Tuist.Draining, :draining?, fn -> true end)
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
    refute state.handover?

    {running, state} = running_command(node_name, state)
    assert {:stop, :normal, _close, state} = SandboxNodeWebSock.handle_info(:sandbox_node_superseded, state)
    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
    assert {:error, :node_disconnected} = Task.await(running)
  end

  # A remote execution worker reports its templates only when it connects, and
  # announces every shape it builds afterwards.
  test "a template_ready event keeps what the node reported about its templates", %{node_name: node_name, state: state} do
    tag = "sha-#{node_name}"

    templates = [
      %{"name" => "bazel", "tag" => "sha-older", "ready" => true, "rootfs_source" => "sha-111111111111"},
      %{"name" => "bazel", "tag" => tag, "ready" => true, "rootfs_source" => "sha-222222222222"}
    ]

    frame = hello(node_name, %{"execution_slots" => 6, "templates" => templates})
    {:ok, state} = SandboxNodeWebSock.handle_in(text(frame), state)

    for ready <- [tag, "sha-older"], reduce: state do
      state ->
        event = %{"type" => "event", "event" => "template_ready", "name" => "bazel", "tag" => ready}
        {:ok, state} = SandboxNodeWebSock.handle_in(text(event), state)
        assert Capacity.execution_rootfs_source(tag) == "sha-222222222222"
        state
    end
  end

  test "events and reports are handed to the context", %{node_name: node_name, state: state} do
    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name)), state)
    test_pid = self()

    event = %{"type" => "event", "event" => "worker_exited", "sandbox_id" => "s1", "exit_code" => 0}

    expect(Sandboxes, :handle_node_event, fn ^node_name, ^event ->
      send(test_pid, :event_handled)
      :ok
    end)

    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(event), state)
    assert_received :event_handled

    template_ready = %{"type" => "event", "event" => "template_ready", "name" => "xcode", "tag" => "sha-9"}
    expect(Sandboxes, :handle_node_event, fn ^node_name, ^template_ready -> :ok end)
    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(template_ready), state)
    assert [%{name: ^node_name}] = Enum.filter(Capacity.ready_nodes("xcode"), &(&1.name == node_name))

    report = %{
      "type" => "report",
      "sandboxes" => [%{"id" => "s1", "state" => "running"}],
      "memory" => %{"used_bytes" => 5},
      "templates" => [%{"name" => "xcode", "tag" => "sha-9", "ready" => true, "warm" => ["8x8192"]}]
    }

    expect(Sandboxes, :reconcile_node_report, fn ^node_name, ^report ->
      send(test_pid, :report_handled)
      :ok
    end)

    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(report), state)
    assert_received :report_handled

    assert [
             %{
               sandboxes: [%{id: "s1", state: "running"}],
               memory: %{used_bytes: 5},
               templates: [%{name: "xcode", warm: ["8x8192"]}]
             }
           ] =
             Enum.filter(Nodes.connected_nodes(), &(&1.name == node_name))

    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
  end

  test "a hello's elastic carve-out and a report's new memory limit reach the node's presence", %{
    node_name: node_name,
    state: state
  } do
    elastic = %{
      "pod_name" => "sandboxd-abc",
      "memory_floor_bytes" => 8_589_934_592,
      "memory_ceiling_bytes" => 34_359_738_368,
      "cpu_floor_milli" => 250,
      "cpu_ceiling_milli" => 8000
    }

    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name, %{"elastic" => elastic})), state)
    assert eventually(fn -> Nodes.connected?(node_name) end)

    assert [
             %{
               elastic: %{
                 pod_name: "sandboxd-abc",
                 memory_floor_bytes: 8_589_934_592,
                 memory_ceiling_bytes: 34_359_738_368,
                 cpu_floor_milli: 250,
                 cpu_ceiling_milli: 8000
               }
             } = node
           ] = Enum.filter(Nodes.connected_nodes(), &(&1.name == node_name))

    assert Capacity.elastic?(node)

    report = %{"type" => "report", "capacity" => %{"memory_bytes" => 12_884_901_888, "cpus" => 32}, "sandboxes" => []}
    assert {:ok, state} = SandboxNodeWebSock.handle_in(text(report), state)

    assert [%{capacity: %{memory_bytes: 12_884_901_888}, elastic: %{pod_name: "sandboxd-abc"}}] =
             Enum.filter(Nodes.connected_nodes(), &(&1.name == node_name))

    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
  end

  test "a Linux identity cannot advertise macOS and a replaced macOS identity cannot report" do
    {:ok, linux} = SandboxNodeWebSock.init(%{node_name: "linux"})

    assert {:stop, :identity_mismatch, _, _} =
             SandboxNodeWebSock.handle_in(text(%{"type" => "hello", "platform" => "darwin"}), linux)

    {:ok, native} =
      SandboxNodeWebSock.init(%{
        node_name: "mac",
        identity: %{platform: "darwin", generation: "node-1", control_uid: "pod-1"}
      })

    assert {:stop, :identity_mismatch, _, _} =
             SandboxNodeWebSock.handle_in(
               text(%{"type" => "report", "platform" => "darwin", "generation" => "node-2", "control_uid" => "pod-1"}),
               native
             )
  end

  test "a hello's direct exec endpoint reaches the node's presence", %{node_name: node_name, state: state} do
    hello =
      hello(node_name, %{"direct_exec_endpoint" => "http://10.0.0.1:7071", "port_relay_endpoint" => "10.0.0.1:7072"})

    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello), state)

    assert eventually(fn ->
             match?(
               {:ok, _pid, %{direct_exec_endpoint: "http://10.0.0.1:7071", port_relay_endpoint: "10.0.0.1:7072"}},
               Nodes.lookup(node_name)
             )
           end)

    {:ok, state} = SandboxNodeWebSock.handle_in(text(hello(node_name, %{"direct_exec_endpoint" => "file:///etc"})), state)
    assert eventually(fn -> match?({:ok, _pid, %{direct_exec_endpoint: nil}}, Nodes.lookup(node_name)) end)

    assert :ok = SandboxNodeWebSock.terminate(:normal, state)
  end
end
