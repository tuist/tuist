defmodule Tuist.Sandboxes.CapacityTest do
  # Synchronous because admissions here are bounded by wall time (the
  # 300 ms growth wait in config/test.exs and the elapsed-time assertions).
  # Mimic copies a module inside its one server the first time a test stubs
  # it, and every stubbed call in the VM waits meanwhile: an async
  # `SimulatorLiveTest` first stubbing `Tuist.Sandboxes` and
  # `Tuist.Environment` stalled these resumes by 0.8 to 1.5 s.
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Draining
  alias Tuist.Kubernetes.Client, as: KubernetesClient
  alias Tuist.Repo
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxNode
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @mib 1024 * 1024
  @gib 1024 * @mib

  # Presence is cluster-wide and tests run concurrently, so every test
  # gets its own template name and node names; only nodes advertising the
  # test's template take part in its placements.
  setup do
    template = "t#{TuistTestSupport.Utilities.unique_integer()}"
    {:ok, template: template}
  end

  # Tracks the test process as the node's socket. Presence converges
  # asynchronously, so the lookup is polled.
  defp connect(node_name, template, overrides \\ %{}) do
    info =
      Map.merge(
        %{
          capacity: %{memory_bytes: 20 * @gib, cpus: 16},
          memory: %{},
          disk: %{},
          templates: [%{name: template, tag: "sha-1", ready: true}],
          sandboxes: [],
          daemon_version: "test",
          firecracker_version: "test"
        },
        overrides
      )

    :ok = Nodes.track(node_name, info)
    assert eventually(fn -> Nodes.connected?(node_name) end)
    node_name
  end

  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(10) && eventually(fun, attempts - 1)
    end
  end

  defp node_name, do: "node-#{TuistTestSupport.Utilities.unique_integer()}"

  defp new_sandbox(template, opts \\ []) do
    sandbox_fixture(Keyword.merge([template: template, state: :creating, node_name: nil, memory_mb: 4096], opts))
  end

  describe "charge and budget arithmetic" do
    test "charges guest memory plus the VMM overhead and keeps a daemon reserve" do
      assert Capacity.charge_bytes(%{memory_mb: 4096}) == 4096 * @mib + 64 * @mib
      assert Capacity.pause_bytes(%{memory_mb: 4096}) == 4096 * @mib
      # A bursting sandbox is charged its request until a report shows its
      # VM holding more, then what it holds; its memory image is the whole guest.
      bursting = %{memory_mb: 4096, memory_limit_mb: 16_384}
      assert Capacity.charge_bytes(bursting) == 4096 * @mib + 64 * @mib
      assert Capacity.charge_bytes(Map.put(bursting, :metered_memory_bytes, 1024 * @mib)) == 4096 * @mib + 64 * @mib
      assert Capacity.charge_bytes(Map.put(bursting, :metered_memory_bytes, 9000 * @mib)) == 9000 * @mib
      assert Capacity.pause_bytes(bursting) == 16_384 * @mib
      assert Capacity.request_bytes(bursting) == 4096 * @mib + 64 * @mib
      # Without a limit the guest cannot burst: its request bounds it.
      assert Capacity.charge_bytes(%{memory_mb: 4096, metered_memory_bytes: 9000 * @mib}) == 4096 * @mib + 64 * @mib
      assert Capacity.memory_budget_bytes(%{capacity: %{memory_bytes: 20 * @gib}}) == 20 * @gib - 512 * @mib
      assert Capacity.memory_budget_bytes(%{capacity: %{}}) == :unbounded
    end

    test "reserved_bytes/1 counts creating, resuming and running sandboxes on the node only", %{template: template} do
      node = node_name()
      sandbox_fixture(template: template, state: :creating, node_name: node, memory_mb: 1024)
      sandbox_fixture(template: template, state: :resuming, node_name: node, memory_mb: 2048)
      sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096)
      sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 8192)
      sandbox_fixture(template: template, state: :error, node_name: node, memory_mb: 8192)
      sandbox_fixture(template: template, state: :running, node_name: node_name(), memory_mb: 8192)

      assert Capacity.reserved_bytes(node) == (1024 + 2048 + 4096) * @mib + 3 * 64 * @mib
    end

    test "reserved_bytes/1 charges bursting sandboxes what they hold past their request", %{template: template} do
      node = node_name()

      for {limit, used} <- [{16_384, 9000 * @mib}, {16_384, 1024 * @mib}, {16_384, nil}, {nil, 9000 * @mib}] do
        sandbox_fixture(
          template: template,
          node_name: node,
          memory_mb: 4096,
          memory_limit_mb: limit,
          metered_memory_bytes: used
        )
      end

      # The first holds 9000 MiB; the rest are charged their 4 GiB request.
      assert Capacity.reserved_bytes(node) == 9000 * @mib + 3 * (4096 + 64) * @mib
    end

    test "a warm archive restore is charged its stored memory until its node reports it loaded", %{template: template} do
      node = node_name()
      memory = %{"tail_offset" => 1, "tail_sha256" => "x", "compat" => "c", "memory_bytes" => 15_000 * @mib}

      restore = fn state, memory, used ->
        sandbox_fixture(
          template: template,
          state: state,
          node_name: node,
          memory_mb: 8192,
          memory_limit_mb: 16_384,
          metered_memory_bytes: used,
          archive_memory: memory
        )
      end

      # Placed and booting, then running while the memory loads: the stored
      # 15,000 MiB, not the 8 GiB request nor the 1 GiB it held at its pause.
      creating = restore.(:creating, memory, 1024 * @mib)
      loading = restore.(:running, Map.put(memory, "loading_since", "2026-12-01T09:22:00Z"), 1024 * @mib)
      # Loaded: back to max(request, use).
      loaded = restore.(:running, Map.put(memory, "loaded", true), 1024 * @mib)
      # A restore of a memory smaller than the request keeps the request.
      small = restore.(:creating, Map.put(memory, "memory_bytes", 1024 * @mib), nil)

      assert Capacity.charge_bytes(creating) == (15_000 + 64) * @mib
      assert Capacity.charge_bytes(loading) == (15_000 + 64) * @mib
      assert Capacity.charge_bytes(loaded) == (8192 + 64) * @mib
      assert Capacity.charge_bytes(small) == (8192 + 64) * @mib

      assert Capacity.reserved_bytes(node) ==
               Enum.sum(Enum.map([creating, loading, loaded, small], &Capacity.charge_bytes/1))
    end
  end

  describe "place/1" do
    test "a stale placement cannot reserve a node during or after deletion", %{template: template} do
      connect(node_name(), template)
      sandbox = new_sandbox(template)

      deleting =
        sandbox
        |> Ecto.Changeset.change(state: :deleted, delete_requested_at: DateTime.utc_now(:second))
        |> Repo.update!()

      assert {:error, :deleted} = Capacity.place(sandbox)
      assert is_nil(Repo.reload!(sandbox).node_name)

      Repo.delete!(deleting)
      assert {:error, :deleted} = Capacity.place(sandbox)
    end

    test "packs sandboxes onto the node already running the most of them while it has room", %{template: template} do
      # Each node budgets 20 GiB less the 512 MiB daemon reserve.
      busy = connect(node_name(), template)
      free = connect(node_name(), template)
      sandbox_fixture(template: template, state: :running, node_name: busy, memory_mb: 8192)
      sandbox = new_sandbox(template)

      assert {:ok, ^busy} = Capacity.place(sandbox)
      assert %Sandbox{node_name: ^busy, state: :creating} = Repo.reload!(sandbox)

      # 8 + 4 + 4 GiB plus overheads still fits; another 4 GiB does not.
      assert {:ok, ^busy} = Capacity.place(new_sandbox(template))
      assert {:ok, ^free} = Capacity.place(new_sandbox(template))
    end

    test "places a sandbox with an egress policy only on a node that enforces it", %{template: template} do
      open = connect(node_name(), template)
      policy = %{"cidrs" => [], "domains" => []}

      assert {:error, :no_node} = Capacity.place(new_sandbox(template, egress: policy))
      assert {:ok, ^open} = Capacity.place(new_sandbox(template))
      assert {:error, :no_node} = Capacity.place_on_node(new_sandbox(template, egress: policy), [open])

      enforcing = connect(node_name(), template, %{egress: true})
      assert {:ok, ^enforcing} = Capacity.place(new_sandbox(template, egress: policy))

      # Only a node that observes takes an observe policy: one that predates
      # modes would enforce it.
      observing = Map.put(policy, "mode", "observe")
      assert {:error, :no_node} = Capacity.place_on_node(new_sandbox(template, egress: observing), [enforcing])
      changing = connect(node_name(), template, %{egress: true, egress_changes: true})
      assert {:ok, ^changing} = Capacity.place(new_sandbox(template, egress: observing))
    end

    test "place/3 takes a preferred node with room over a freer one, and passes over a full one", %{template: template} do
      free = connect(node_name(), template)
      holder = connect(node_name(), template)
      sandbox_fixture(template: template, state: :running, node_name: holder, residency_work_id: "work", memory_mb: 8192)

      assert {:ok, ^holder} = Capacity.place(new_sandbox(template), fn _node -> true end, prefer: [holder])

      # (8192 + 4096 + 4096 + 3 x 64) MiB leaves less than a fourth sandbox's
      # charge on the holder's 19.5 GiB budget, and its residents are busy.
      sandbox_fixture(template: template, state: :running, node_name: holder, residency_work_id: "work", memory_mb: 4096)
      reject(&Nodes.call/4)
      sandbox = new_sandbox(template)

      assert {:ok, ^free} = Capacity.place(sandbox, fn _node -> true end, prefer: [holder])
      assert %Sandbox{node_name: ^free} = Repo.reload!(sandbox)
    end

    test "place/3 takes an avoided node only when no other can take the sandbox", %{template: template} do
      origin = connect(node_name(), template)
      other = connect(node_name(), template)
      # The origin is the freer node, which place/1 would pick.
      sandbox_fixture(template: template, state: :running, node_name: other, residency_work_id: "work", memory_mb: 4096)

      assert {:ok, ^other} = Capacity.place(new_sandbox(template), fn _node -> true end, avoid: [origin])

      # (4096 + 4096 + 4096 + 3 x 64) MiB leaves no room for a fourth on
      # the other node's 19.5 GiB budget, and its residents are busy.
      sandbox_fixture(template: template, state: :running, node_name: other, residency_work_id: "work", memory_mb: 8192)
      reject(&Nodes.call/4)

      assert {:ok, ^origin} = Capacity.place(new_sandbox(template), fn _node -> true end, avoid: [origin])
    end

    test "packs onto a node the runners controller asks to avoid only once no other node has room", %{template: template} do
      avoided = connect(node_name(), template)
      other = connect(node_name(), template)
      # The avoided node runs the most sandboxes, which packing would pick.
      sandbox_fixture(template: template, state: :running, node_name: avoided, residency_work_id: "work", memory_mb: 4096)

      Repo.insert!(%SandboxNode{
        name: avoided,
        pod_name: "sandboxd-#{avoided}",
        memory_limit_bytes: 20 * @gib,
        allocation_observed_at: DateTime.utc_now(),
        allocation_reclaim: false,
        allocation_memory_bytes: 20 * @gib,
        allocation_free_bytes: 20 * @gib,
        allocation_avoid: true
      })

      assert {:ok, ^other} = Capacity.place(new_sandbox(template))

      # (4096 + 8192 + 4096 + 3 x 64) MiB leaves no room for another 4 GiB on the
      # other node's 19.5 GiB budget, and its residents are busy.
      sandbox_fixture(template: template, state: :running, node_name: other, residency_work_id: "work", memory_mb: 8192)
      sandbox_fixture(template: template, state: :running, node_name: other, residency_work_id: "work", memory_mb: 4096)
      reject(&Nodes.call/4)

      assert {:ok, ^avoided} = Capacity.place(new_sandbox(template))
    end

    test "answers no_node when no connected node has the template ready", %{template: template} do
      connect(node_name(), template, %{templates: [%{name: template, tag: "sha-1", ready: false}]})
      connect(node_name(), "other-#{template}")

      assert {:error, :no_node} = Capacity.place(new_sandbox(template))
    end

    test "places on a node that installs the template on demand, reserving its rootfs", %{template: template} do
      install = %{name: template, tag: "sha-2", image: "ghcr.io/tuist/t:sha-2-ci", rootfs_bytes: 16 * @gib}

      node =
        connect(node_name(), "other-#{template}", %{
          templates: [%{name: "other-#{template}", tag: "sha-2", ready: true, rootfs_bytes: 20 * @gib}],
          installable_templates: [install]
        })

      {:ok, _pid, info} = Nodes.lookup(node)
      assert Capacity.installable_template(info, template) == install
      assert Capacity.disk_ceiling_bytes(%{workspace_gb: 0, template: template}, info) < 17 * @gib
      assert Capacity.holding_nodes(template) == []
      reject(&Nodes.call/4)
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))

      # Once the node reports the installed tag it holds the template.
      installed = %{name: template, tag: "sha-2", ready: true, rootfs_bytes: 16 * @gib}
      holder = connect(node_name(), template, %{templates: [installed], installable_templates: [install]})
      {:ok, _pid, info} = Nodes.lookup(holder)
      assert Capacity.installable_template(info, template) == nil
      assert Capacity.holding_nodes(template) == [holder]
    end

    test "refuses a node the charge would overflow when nothing is reclaimable", %{template: template} do
      node = connect(node_name(), template)
      # 4 x (4096 + 64) MiB = 16.25 GiB on a 19.5 GiB budget: a fifth does not fit.
      for _ <- 1..4,
          do:
            sandbox_fixture(
              template: template,
              state: :running,
              node_name: node,
              residency_work_id: "work",
              memory_mb: 4096
            )

      reject(&Nodes.call/4)
      sandbox = new_sandbox(template)

      assert {:error, :no_capacity} = Capacity.place(sandbox)
      assert %Sandbox{node_name: nil} = Repo.reload!(sandbox)
    end

    test "pauses the longest idle sandboxes without a residency until the newcomer fits", %{template: template} do
      node = connect(node_name(), template)

      resident =
        sandbox_fixture(template: template, state: :running, node_name: node, residency_work_id: "work", memory_mb: 4096)

      recent =
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 4096,
          last_active_at: DateTime.utc_now()
        )

      old =
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 4096,
          last_active_at: DateTime.add(DateTime.utc_now(), -3600, :second)
        )

      sandbox_fixture(template: template, state: :running, node_name: node, residency_work_id: "work2", memory_mb: 4096)
      old_id = old.id

      expect(Nodes, :call, fn ^node, "pause", %{sandbox_id: ^old_id}, _opts -> {:ok, %{}} end)
      sandbox = new_sandbox(template)

      assert {:ok, ^node} = Capacity.place(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(old)
      assert %Sandbox{state: :running} = Repo.reload!(recent)
      assert %Sandbox{state: :running} = Repo.reload!(resident)
    end

    test "does not budget a node that reports no capacity", %{template: template} do
      node = connect(node_name(), template, %{capacity: %{}})
      for _ <- 1..8, do: sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 16_384)

      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
    end

    test "skips nodes whose filesystem cannot take another memory image or whose budget cannot take the ceiling",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      full_fs =
        connect(node_name(), template, %{templates: templates, disk: %{available_bytes: 4 * @gib, budget_bytes: 0}})

      # One paused sandbox of 8 + 10 + 4 GiB leaves no room for a second
      # under a 30 GiB budget, however little either has written.
      over_budget =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 30 * @gib, sandboxes_bytes: 0}
        })

      sandbox_fixture(template: template, state: :paused, node_name: over_budget, memory_mb: 4096, workspace_gb: 10)

      roomy =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 100 * @gib}
        })

      sandbox_fixture(template: template, state: :running, node_name: roomy, memory_mb: 4096)

      assert {:ok, ^roomy} = Capacity.place(new_sandbox(template))
      refute full_fs == roomy
      refute over_budget == roomy
    end

    test "reserves the ceilings of placed sandboxes and of errored ones the node still reports, not of deleted ones",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      node =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 50 * @gib}
        })

      for state <- [:creating, :paused] do
        sandbox_fixture(template: template, state: state, node_name: node, memory_mb: 4096, workspace_gb: 10)
      end

      errored_on_disk =
        sandbox_fixture(template: template, state: :error, node_name: node, memory_mb: 4096, workspace_gb: 10)

      sandbox_fixture(template: template, state: :error, node_name: node, memory_mb: 4096, workspace_gb: 10)

      {:ok, _pid, info} = Nodes.lookup(node)

      # The report still lists a sandbox deleted a moment ago, and the
      # errored sandbox whose jail is on disk; only the latter counts.
      info =
        info
        |> Map.put(:name, node)
        |> Map.put(:sandboxes, [
          %{id: Ecto.UUID.generate(), template: template, memory_mb: 4096, workspace_gb: 10},
          %{id: errored_on_disk.id, template: template, memory_mb: 4096, workspace_gb: 10}
        ])

      ceiling = 8 * @gib + 10 * @gib + 4 * @gib + 64 * @mib
      assert Capacity.reserved_disk_bytes(info) == 3 * ceiling

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
    end

    test "reserves an errored jail the node measured at its measured bytes, with no growth", %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      node =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 50 * @gib}
        })

      sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096, workspace_gb: 10)

      errored =
        sandbox_fixture(template: template, state: :error, node_name: node, memory_mb: 4096, workspace_gb: 10)

      {:ok, _pid, info} = Nodes.lookup(node)

      info =
        info
        |> Map.put(:name, node)
        |> Map.put(:sandboxes, [
          %{id: errored.id, state: "error", disk_bytes: 3 * @gib, template: template, memory_mb: 4096, workspace_gb: 10}
        ])

      ceiling = 8 * @gib + 10 * @gib + 4 * @gib + 64 * @mib
      assert Capacity.reserved_disk_bytes(info) == ceiling + 3 * @gib
    end

    test "reserves a bursting sandbox's memory image at its request or its VM's use, never at the guest's size",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      node =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 80 * @gib}
        })

      bursting = [template: template, state: :running, node_name: node, memory_mb: 4096, memory_limit_mb: 16_384]
      sandbox_fixture(bursting)
      sandbox_fixture(Keyword.put(bursting, :metered_memory_bytes, 1 * @gib))
      sandbox_fixture(Keyword.put(bursting, :metered_memory_bytes, 6 * @gib))
      sandbox_fixture(Keyword.put(bursting, :metered_memory_bytes, 20 * @gib))

      {:ok, _pid, info} = Nodes.lookup(node)
      disks = 8 * @gib + 10 * @gib + 64 * @mib

      # Unmeasured and under its request: the 4 GiB request. Bursting: the
      # 6 GiB its VM held. Past the guest: the 16 GiB guest.
      assert Capacity.reserved_disk_bytes(Map.put(info, :name, node)) ==
               4 * disks + 4 * @gib + 4 * @gib + 6 * @gib + 16 * @gib
    end

    test "reserves a paused sandbox's measured use plus one resume's growth, and its ceiling while unmeasured or running",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      node = node_name()
      sized = [template: template, node_name: node, memory_mb: 4096, workspace_gb: 10]
      small = sandbox_fixture([state: :paused] ++ sized)
      large = sandbox_fixture([state: :paused] ++ sized)
      unmeasured = sandbox_fixture([state: :paused] ++ sized)
      running = sandbox_fixture([state: :running] ++ sized)

      connect(node, template, %{
        templates: templates,
        disk: %{available_bytes: 500 * @gib, budget_bytes: 200 * @gib},
        sandboxes: [
          %{id: small.id, state: "paused", disk_bytes: 2 * @gib},
          %{id: large.id, state: "paused", disk_bytes: 5 * @gib},
          %{id: unmeasured.id, state: "paused"},
          %{id: running.id, state: "running", disk_bytes: @gib}
        ]
      })

      {:ok, _pid, info} = Nodes.lookup(node)
      ceiling = 8 * @gib + 10 * @gib + 4 * @gib + 64 * @mib

      # 2 + 5 GiB used, the small one's growth back to its ceiling, and the
      # ceilings of the unmeasured and the running sandbox.
      assert Capacity.reserved_disk_bytes(Map.put(info, :name, node)) ==
               2 * @gib + 5 * @gib + (ceiling - 2 * @gib) + 2 * ceiling
    end

    test "reserves a measured running Orb's use plus its growth allowance, never above its ceiling",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      node = node_name()
      sized = [template: template, node_name: node, state: :running, memory_mb: 4096, workspace_gb: 10]
      orb = sandbox_fixture([amp_orb_id: "amp-#{UUIDv7.generate()}"] ++ sized)
      grown_orb = sandbox_fixture([amp_orb_id: "amp-#{UUIDv7.generate()}"] ++ sized)
      unmeasured_orb = sandbox_fixture([amp_orb_id: "amp-#{UUIDv7.generate()}"] ++ sized)
      plain = sandbox_fixture(sized)

      connect(node, template, %{
        templates: templates,
        disk: %{available_bytes: 500 * @gib, budget_bytes: 200 * @gib},
        sandboxes: [
          %{id: orb.id, state: "running", disk_bytes: 3 * @gib},
          %{id: grown_orb.id, state: "running", disk_bytes: 20 * @gib},
          %{id: unmeasured_orb.id, state: "running"},
          %{id: plain.id, state: "running", disk_bytes: 3 * @gib}
        ]
      })

      {:ok, _pid, info} = Nodes.lookup(node)
      ceiling = 8 * @gib + 10 * @gib + 4 * @gib + 64 * @mib

      # 3 GiB used plus 12 GiB of growth; the other Orbs and the plain
      # sandbox at their ceilings.
      assert Capacity.reserved_disk_bytes(Map.put(info, :name, node)) == 15 * @gib + 3 * ceiling
    end

    test "resumes a measured paused sandbox only while the budget takes its ceiling back", %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      node = node_name()
      sized = [template: template, state: :paused, node_name: node, memory_mb: 4096, workspace_gb: 10]
      first = sandbox_fixture(sized)
      second = sandbox_fixture(sized)

      # Two ceilings of 22 GiB do not fit 30 GiB, but their use and one
      # resume's growth do.
      connect(node, template, %{
        templates: templates,
        disk: %{available_bytes: 500 * @gib, budget_bytes: 30 * @gib},
        sandboxes: [
          %{id: first.id, state: "paused", disk_bytes: 2 * @gib},
          %{id: second.id, state: "paused", disk_bytes: 2 * @gib}
        ]
      })

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(first)
      assert {:error, :no_capacity} = Capacity.admit(second)
      assert %Sandbox{state: :paused} = Repo.reload!(second)
    end

    test "counts a cached jail as free, and drops it once a placement takes its room", %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      node = node_name()

      sized = [
        template: template,
        state: :paused,
        node_name: node,
        memory_mb: 4096,
        workspace_gb: 10,
        paused_at: DateTime.utc_now()
      ]

      cached =
        sandbox_fixture(
          sized ++
            [
              residency_epoch: 3,
              archive_cached_epoch: 3,
              archived_at: DateTime.utc_now(),
              archive_key: "sandbox-archives/x/y.sbxa",
              archive_bytes: 5 * @gib,
              archive_sha256: "abc"
            ]
        )

      # Its archive is stale: a resume or pause moved past the epoch.
      stale =
        sandbox_fixture(
          sized ++
            [residency_epoch: 4, archive_cached_epoch: 3, archived_at: DateTime.utc_now(), archive_key: "k"]
        )

      connect(node, template, %{
        templates: templates,
        disk: %{available_bytes: 500 * @gib, budget_bytes: 50 * @gib},
        sandboxes: [
          %{id: cached.id, state: "paused", disk_bytes: 20 * @gib},
          %{id: stale.id, state: "paused", disk_bytes: 2 * @gib}
        ]
      })

      {:ok, _pid, info} = Nodes.lookup(node)
      info = Map.put(info, :name, node)
      ceiling = 8 * @gib + 10 * @gib + 4 * @gib + 64 * @mib

      # The stale one reserves its use and its growth back to its ceiling; the cached one nothing.
      assert Capacity.reserved_disk_bytes(info) == ceiling
      assert Capacity.cached_disk_bytes(info) == 20 * @gib

      expect(Nodes, :call, fn ^node, "delete", %{sandbox_id: id}, _opts ->
        assert id == cached.id
        {:ok, %{}}
      end)

      # 22 GiB reserved and 22 GiB new do not leave the cached 20 GiB room in 50 GiB.
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert %Sandbox{state: :archived, node_name: nil, archive_key: "sandbox-archives/x/y.sbxa"} = Repo.reload!(cached)
      assert %Sandbox{state: :paused, node_name: ^node} = Repo.reload!(stale)

      # A resume writes past the archive, which is then stale.
      assert {:ok, %Sandbox{state: :resuming, archive_cached_epoch: nil}} = Capacity.admit(Repo.reload!(stale))
    end

    test "answers no_capacity when every ready node is out of disk", %{template: template} do
      connect(node_name(), template, %{disk: %{available_bytes: 1 * @gib, sandboxes_bytes: 0, budget_bytes: 0}})

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
    end

    test "keeps the disk guard's 20% of the filesystem free", %{template: template} do
      # 190 GiB free fits a memory image, but not beside the 200 GiB the
      # disk guard needs free on a 1000 GiB filesystem.
      connect(node_name(), template, %{
        disk: %{total_bytes: 1000 * @gib, available_bytes: 190 * @gib, sandboxes_bytes: 0, budget_bytes: 0}
      })

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))

      roomy =
        connect(node_name(), template, %{
          disk: %{total_bytes: 1000 * @gib, available_bytes: 250 * @gib, sandboxes_bytes: 0, budget_bytes: 0}
        })

      assert {:ok, ^roomy} = Capacity.place(new_sandbox(template))
    end

    test "needs free space above the kubelet's line for the new sandbox's whole ceiling", %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      # 20 GiB above the 200 GiB line takes a memory image and fits the
      # budget, but not the 10 + 8 + 4 GiB a sandbox can grow to.
      node =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{total_bytes: 1000 * @gib, available_bytes: 221 * @gib, sandboxes_bytes: 0, budget_bytes: 500 * @gib}
        })

      # The same free space under a budget a ceiling no longer fits: the
      # budget refusal must not hide the filesystem one.
      both =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{total_bytes: 1000 * @gib, available_bytes: 221 * @gib, sandboxes_bytes: 0, budget_bytes: 10 * @gib}
        })

      sandbox = new_sandbox(template, workspace_gb: 10)

      assert {:error, :no_capacity} = Capacity.place(sandbox)

      assert Capacity.refusal_reasons(sandbox, [node, both]) == %{
               node => [:filesystem],
               both => [:disk_budget, :filesystem]
             }
    end

    test "keeps 25% of the host's /data free when the daemon reports it apart from its volume", %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      sandbox = new_sandbox(template, workspace_gb: 10)
      # The encrypted volume has 236 GiB above its own line.
      volume = %{total_bytes: 320 * @gib, available_bytes: 300 * @gib, sandboxes_bytes: 0, budget_bytes: 500 * @gib}

      # /data at 74% used: 260 GiB free is above the disk guard's 20% but only
      # 10 GiB above 25%, short of the 10 + 8 + 4 GiB ceiling.
      full =
        connect(node_name(), template, %{
          templates: templates,
          disk: Map.merge(volume, %{host_total_bytes: 1000 * @gib, host_available_bytes: 260 * @gib})
        })

      assert {:error, :no_capacity} = Capacity.place(sandbox)
      assert Capacity.refusal_reasons(sandbox, [full]) == %{full => [:filesystem]}

      roomy =
        connect(node_name(), template, %{
          templates: templates,
          disk: Map.merge(volume, %{host_total_bytes: 1000 * @gib, host_available_bytes: 280 * @gib})
        })

      assert {:ok, ^roomy} = Capacity.place(new_sandbox(template, workspace_gb: 10))
    end

    test "counts the ceilings placed since the node's last report against its free space, not the reported ones",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]
      name = node_name()
      reported = sandbox_fixture(template: template, state: :running, node_name: name, memory_mb: 4096, workspace_gb: 10)

      # 50 GiB above the line: two 22 GiB ceilings fit, a third does not.
      # The reported sandbox's writes are already out of available_bytes.
      connect(name, template, %{
        templates: templates,
        sandboxes: [%{id: reported.id, state: "running"}],
        disk: %{total_bytes: 1000 * @gib, available_bytes: 251 * @gib, sandboxes_bytes: 0, budget_bytes: 500 * @gib}
      })

      assert {:ok, ^name} = Capacity.place(new_sandbox(template, workspace_gb: 10))
      assert {:ok, ^name} = Capacity.place(new_sandbox(template, workspace_gb: 10))
      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template, workspace_gb: 10))
    end
  end

  describe "admit/1" do
    test "rechecks quota when another node takes the last slot after preflight", %{template: template} do
      account = AccountsFixtures.account_fixture()
      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
      node = connect(node_name(), template)
      paused = sandbox_fixture(account: account, template: template, node_name: node, state: :paused)

      expect(Nodes, :await_lookup, fn ^node ->
        sandbox_fixture(account: account, state: :creating, node_name: node_name())
        Nodes.lookup(node)
      end)

      assert {:error, :sandbox_concurrency_limit} = Capacity.admit(paused)
      assert Repo.reload!(paused).state == :paused
      assert Capacity.reserved_bytes(node) == 0
    end

    test "account admission is enforced on a connected node with room", %{template: template} do
      account = AccountsFixtures.account_fixture()
      {:ok, _} = Concurrency.update_limits(account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})
      node = connect(node_name(), template)
      running = sandbox_fixture(account: account, template: template, node_name: node)
      paused = sandbox_fixture(account: account, template: template, node_name: node, state: :paused)
      assert {:error, :sandbox_concurrency_limit} = Capacity.admit(paused)
      assert Repo.reload!(paused).state == :paused
      Repo.update!(Sandbox.update_changeset(running, %{state: :paused}))
      assert {:ok, %{state: :resuming}} = Capacity.admit(paused)
      assert Capacity.reserved_bytes(node) == Capacity.charge_bytes(paused)
    end

    test "marks the sandbox resuming when it fits its node", %{template: template} do
      node = connect(node_name(), template)
      sandbox = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(sandbox)
      assert Capacity.reserved_bytes(node) == Capacity.charge_bytes(sandbox)
    end

    test "pauses an idle sandbox on the node to make room", %{template: template} do
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 4}})
      idle = sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096)
      sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096, residency_work_id: "work")
      sandbox = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      idle_id = idle.id

      expect(Nodes, :call, fn ^node, "pause", %{sandbox_id: ^idle_id}, _opts -> {:ok, %{}} end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(idle)
    end

    test "refuses when the node is full of resident sandboxes", %{template: template} do
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 4}})

      for work <- ["w1", "w2"],
          do:
            sandbox_fixture(
              template: template,
              state: :running,
              node_name: node,
              memory_mb: 4096,
              residency_work_id: work
            )

      sandbox = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      reject(&Nodes.call/4)

      assert {:error, :no_capacity} = Capacity.admit(sandbox)
      assert %Sandbox{state: :paused} = Repo.reload!(sandbox)
    end

    test "resumes a paused sandbox on a node whose disk budget is fully reserved, since its disk already is",
         %{template: template} do
      templates = [%{name: template, tag: "sha-1", ready: true, rootfs_bytes: 8 * @gib}]

      node =
        connect(node_name(), template, %{
          templates: templates,
          disk: %{available_bytes: 500 * @gib, budget_bytes: 20 * @gib}
        })

      sandbox = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096, workspace_gb: 10)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(sandbox)
    end

    test "refuses a resume whose node is not connected and leaves it paused", %{template: template} do
      sandbox = sandbox_fixture(template: template, state: :paused, node_name: node_name(), memory_mb: 4096)

      assert {:error, :not_connected} = Capacity.admit(sandbox)
      assert Repo.reload!(sandbox).state == :paused
      assert Capacity.reserved_bytes(sandbox.node_name) == 0
    end
  end

  describe "admissible?/2" do
    test "is true for a session whose sandbox already holds memory", %{template: template} do
      agent_environment = agent_environment_fixture(template: template)
      sandbox_fixture(agent_environment_id: agent_environment.id, anthropic_session_id: "sesn_running", state: :running)

      assert Capacity.admissible?(agent_environment, "sesn_running")
    end

    test "is false for a new session when the only ready node is full of resident sandboxes", %{template: template} do
      agent_environment = agent_environment_fixture(template: template, memory_mb: 4096)
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 4}})

      for work <- ["w1", "w2"],
          do:
            sandbox_fixture(
              template: template,
              state: :running,
              node_name: node,
              memory_mb: 4096,
              residency_work_id: work
            )

      refute Capacity.admissible?(agent_environment, "sesn_new")
    end

    test "is true when idle sandboxes could be paused for room", %{template: template} do
      agent_environment = agent_environment_fixture(template: template, memory_mb: 4096)
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 4}})
      sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096)
      sandbox_fixture(template: template, state: :running, node_name: node, memory_mb: 4096, residency_work_id: "work")

      assert Capacity.admissible?(agent_environment, "sesn_new")
    end

    test "is true for a paused sandbox whose node has room and false when it has none", %{template: template} do
      agent_environment = agent_environment_fixture(template: template, memory_mb: 4096)
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 4}})

      sandbox_fixture(
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "sesn_paused",
        state: :paused,
        node_name: node
      )

      assert Capacity.admissible?(agent_environment, "sesn_paused")

      for work <- ["w1", "w2"],
          do:
            sandbox_fixture(
              template: template,
              state: :running,
              node_name: node,
              memory_mb: 4096,
              residency_work_id: work
            )

      refute Capacity.admissible?(agent_environment, "sesn_paused")
    end

    test "is true when no node is ready at all, so dispatch reports the missing node", %{template: template} do
      agent_environment = agent_environment_fixture(template: template)

      assert Capacity.admissible?(agent_environment, "sesn_new")
    end
  end

  describe "elastic carve-outs" do
    setup do
      # The Pod status reads as a resize still in flight unless a test says
      # the kubelet applied or deferred it.
      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => %{}}} end)
      :ok
    end

    # Floor 8 GiB, ceiling 16 GiB; the daemon reports the floor until the
    # stubbed resize applies a new limit, as the kubelet would.
    defp connect_elastic(template, overrides \\ %{}) do
      name = node_name()

      elastic =
        Map.merge(
          %{pod_name: "sandboxd-#{name}", memory_floor_bytes: 8 * @gib, memory_ceiling_bytes: 16 * @gib},
          Map.get(overrides, :elastic, %{})
        )

      connect(
        name,
        template,
        Map.merge(%{capacity: %{memory_bytes: 8 * @gib, cpus: 16}}, Map.put(overrides, :elastic, elastic))
      )

      limit = get_in(overrides, [:capacity, :memory_bytes]) || 8 * @gib
      insert_row(name, elastic.pod_name, limit, nil)
      name
    end

    defp resident(template, node, memory_mb \\ 4096) do
      sandbox_fixture(
        template: template,
        state: :running,
        node_name: node,
        residency_work_id: "w#{TuistTestSupport.Utilities.unique_integer()}",
        memory_mb: memory_mb
      )
    end

    # The kubelet applying the resize: the daemon reports the new limit.
    defp apply_resizes(node) do
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> ^node, bytes ->
        :ok = Nodes.update(node, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        {:ok, %{}}
      end)
    end

    defp node_info(node) do
      {:ok, _pid, info} = Nodes.lookup(node)
      Map.put(info, :name, node)
    end

    test "grows the carve-out in whole GiB when nothing fits and places into it", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      apply_resizes(node)
      sandbox = new_sandbox(template)

      # Two 4160 MiB guests plus the 512 MiB reserve need 8.63 GiB.
      assert {:ok, ^node} = Capacity.place(sandbox)
      assert %Sandbox{node_name: ^node} = Repo.reload!(sandbox)
      assert %SandboxNode{memory_limit_bytes: limit, pod_name: "sandboxd-" <> ^node} = Repo.get(SandboxNode, node)
      assert limit == 9 * @gib
      assert Capacity.memory_limit_bytes(node_info(node)) == 9 * @gib
    end

    test "grows again when a concurrent placement reserves the growth that landed", %{template: template} do
      node = connect_elastic(template, %{elastic: %{memory_ceiling_bytes: 32 * @gib}})
      resident(template, node)
      test_pid = self()

      # The first growth (9 GiB) lands just as a sibling placement, which had
      # asked for the same limit, reserves it.
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> ^node, bytes ->
        if bytes == 9 * @gib do
          sandbox_fixture(template: template, state: :creating, node_name: node, memory_mb: 4096)
        end

        send(test_pid, {:resized, bytes})
        :ok = Nodes.update(node, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        {:ok, %{}}
      end)

      sandbox = new_sandbox(template)

      assert {:ok, ^node} = Capacity.place(sandbox)
      assert %Sandbox{node_name: ^node} = Repo.reload!(sandbox)
      assert_received {:resized, 9_663_676_416}
      # Three 4160 MiB guests plus the 512 MiB reserve need 12.7 GiB.
      assert_received {:resized, 13_958_643_712}
    end

    test "grows a preferred node's carve-out over a freer node's", %{template: template} do
      free = connect_elastic(template)
      holder = connect_elastic(template)
      set_grant(holder, allocation_free_bytes: 20 * @gib)
      resident(template, free)
      resident(template, holder)

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> node, bytes ->
        :ok = Nodes.update(node, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        {:ok, %{}}
      end)

      assert {:ok, ^holder} = Capacity.place(new_sandbox(template), fn _node -> true end, prefer: [holder])
      assert Repo.get(SandboxNode, holder).memory_limit_bytes == 9 * @gib
      assert Repo.get(SandboxNode, free).memory_limit_bytes == 8 * @gib
    end

    test "grows a preferred node's carve-out before taking another node's room", %{template: template} do
      free = connect_elastic(template)
      holder = connect_elastic(template)
      resident(template, holder)
      apply_resizes(holder)

      # The free node holds the newcomer as it is; the holder needs 9 GiB.
      assert {:ok, ^holder} = Capacity.place(new_sandbox(template), fn _node -> true end, prefer: [holder])
      assert Repo.get(SandboxNode, holder).memory_limit_bytes == 9 * @gib
      assert Repo.get(SandboxNode, free).memory_limit_bytes == 8 * @gib
    end

    test "an admission growth goes to a preferred node over a freer one", %{template: template} do
      free = connect_elastic(template)
      holder = connect_elastic(template)
      set_grant(holder, allocation_free_bytes: 20 * @gib)
      resident(template, free)
      resident(template, holder)
      agent_environment = agent_environment_fixture(template: template)
      test_pid = self()

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, pod, _bytes ->
        send(test_pid, {:resized, pod})
        {:ok, %{}}
      end)

      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => applied_status("9Gi")}} end)

      assert Capacity.admissible?(agent_environment, "sesn_new", prefer: [holder])
      assert_received {:resized, "sandboxd-" <> ^holder}
      refute_received {:resized, "sandboxd-" <> ^free}
    end

    test "grows a carve-out before it pauses an idle sandbox", %{template: template} do
      node = connect_elastic(template)

      idle =
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 4096,
          last_active_at: DateTime.add(DateTime.utc_now(), -3600, :second)
        )

      apply_resizes(node)
      reject(&Nodes.call/4)

      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert %Sandbox{state: :running} = Repo.reload!(idle)
      assert Repo.get(SandboxNode, node).memory_limit_bytes == 9 * @gib
    end

    test "pauses an idle sandbox when the grant offers no growth", %{template: template} do
      node = connect_elastic(template)
      set_grant(node, allocation_memory_bytes: 8 * @gib)

      idle =
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 4096,
          last_active_at: DateTime.add(DateTime.utc_now(), -21, :second)
        )

      idle_id = idle.id
      expect(Nodes, :call, fn ^node, "pause", %{sandbox_id: ^idle_id}, _opts -> {:ok, %{}} end)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      # The paused sandbox holds no resume room: its memory went to the newcomer.
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert %Sandbox{state: :paused, paused_for_room: true} = Repo.reload!(idle)
    end

    test "does not pause a sandbox its client used within its pause grace to make room", %{template: template} do
      node = connect_elastic(template)
      set_grant(node, allocation_memory_bytes: 8 * @gib)

      # A client calling every 15 s, between two calls.
      between_calls =
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 4096,
          last_active_at: DateTime.add(DateTime.utc_now(), -15, :second)
        )

      reject(&Nodes.call/4)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
      assert %Sandbox{state: :running} = Repo.reload!(between_calls)
    end

    test "refuses without resizing when the ceiling cannot hold the newcomer", %{template: template} do
      node = connect_elastic(template)
      for _ <- 1..3, do: resident(template, node)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      # 4 x 4160 MiB + 512 MiB is past the 16 GiB ceiling.
      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 8 * @gib
    end

    test "leaves a growth the kubelet defers asked for and refuses the placement meanwhile", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      # The short growth before pausing and the longer one after ask for the same limit.
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, bytes ->
        assert bytes == 9 * @gib
        {:ok, %{}}
      end)

      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => deferred_status()}} end)
      sandbox = new_sandbox(template)

      assert {:error, :no_capacity} = Capacity.place(sandbox)
      assert %Sandbox{node_name: nil} = Repo.reload!(sandbox)
      assert %SandboxNode{memory_limit_bytes: limit} = Repo.get(SandboxNode, node)
      assert limit == 9 * @gib
      # Budgeted against what the node reports until the growth lands.
      assert Capacity.memory_limit_bytes(node_info(node)) == 8 * @gib
    end

    test "hold_charged/2 grows a replaced Pod's carve-out to hold a restore placed before the restart",
         %{template: template} do
      node = connect_elastic(template)
      # The previous Pod was grown to 16 GiB for the restore; the new one
      # reports its 8 GiB floor.
      insert_row(node, "sandboxd-old", 16 * @gib, nil)
      sandbox_fixture(template: template, state: :creating, node_name: node, memory_mb: 12_288)
      test_pid = self()

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> ^node, bytes ->
        send(test_pid, {:resized, bytes})
        :ok = Nodes.update(node, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        {:ok, %{}}
      end)

      # The grant still names the previous Pod, so nothing is grown yet.
      assert {:error, :no_capacity} = Capacity.hold_charged(node_info(node), 1_000)
      refute_received {:resized, _bytes}

      insert_row(node, "sandboxd-" <> node, 8 * @gib, nil)

      # 12288 + 64 MiB plus the 512 MiB reserve need 12.6 GiB.
      assert :ok = Capacity.hold_charged(node_info(node), 1_000)
      assert_received {:resized, 13_958_643_712}
      assert :ok = Capacity.hold_charged(node_info(node), 1_000)
      refute_received {:resized, _bytes}
    end

    test "does not grow a node whose daemon reports no ceiling above its floor", %{template: template} do
      node = connect(node_name(), template, %{capacity: %{memory_bytes: 8 * @gib, cpus: 16}})
      resident(template, node)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
    end

    test "grow_for_bursts/1 grows the carve-out by a step once bursts leave it less than one", %{template: template} do
      node = connect_elastic(template)
      apply_resizes(node)

      bursting =
        sandbox_fixture(
          template: template,
          node_name: node,
          memory_mb: 4096,
          memory_limit_mb: 16_384,
          metered_memory_bytes: 6 * @gib
        )

      # 6 GiB + the 512 MiB reserve leave the 8 GiB carve-out more than a step.
      assert Capacity.grow_for_bursts(node) == :unchanged
      assert Repo.get(SandboxNode, node).memory_limit_bytes == 8 * @gib

      # At 7 GiB they do not: a step more, rounded up to whole GiB.
      bursting |> Ecto.Changeset.change(metered_memory_bytes: 7 * @gib) |> Repo.update!()
      assert {:ok, _node} = Capacity.grow_for_bursts(node)
      assert Repo.get(SandboxNode, node).memory_limit_bytes == 9 * @gib
    end

    test "grow_for_bursts/1 pauses idle sandboxes, the most over their request first, when the carve-out cannot grow",
         %{template: template} do
      node = connect_elastic(template)
      # CI holds the rest of the host: the grant refuses any growth.
      set_grant(node, allocation_memory_bytes: 8 * @gib, allocation_free_bytes: 0)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)
      burst = fn opts -> sandbox_fixture([template: template, node_name: node, memory_mb: 1024] ++ opts) end

      # An active turn bursting: never paused, however far above its request.
      active = burst.(residency_work_id: "work", memory_limit_mb: 8192, metered_memory_bytes: 2 * @gib)
      # Idle: at its request (longest idle), and two bursting by 1.5 and 2.5 GiB.
      at_request = burst.(last_active_at: DateTime.add(DateTime.utc_now(), -3600, :second))
      small = burst.(memory_limit_mb: 8192, metered_memory_bytes: div(5 * @gib, 2) + 64 * @mib)
      large = burst.(memory_limit_mb: 8192, metered_memory_bytes: div(7 * @gib, 2) + 64 * @mib)

      paused = :ets.new(:paused, [:public, :bag])

      stub(Nodes, :call, fn ^node, "pause", %{sandbox_id: id}, _opts ->
        :ets.insert(paused, {id})
        {:ok, %{}}
      end)

      # 2 + 1.06 + 2.56 + 3.56 GiB + the reserve and a step need about
      # 2.7 GiB past the 8 GiB carve-out: pausing the one furthest above its
      # request frees 3.56 GiB.
      assert {:relieved, _freed} = Capacity.grow_for_bursts(node)
      assert paused |> :ets.tab2list() |> Enum.map(&elem(&1, 0)) |> Enum.sort() == [large.id]
      assert %Sandbox{state: :running} = Repo.reload!(active)
      assert %Sandbox{state: :running} = Repo.reload!(at_request)
      assert %Sandbox{state: :running} = Repo.reload!(small)
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 8 * @gib

      # With only the active turn left above its request and nothing idle,
      # the burst waits in its guest.
      for idle <- [at_request, small],
          do: idle |> Ecto.Changeset.change(residency_work_id: "w-#{idle.id}") |> Repo.update!()

      active |> Ecto.Changeset.change(metered_memory_bytes: 9 * @gib) |> Repo.update!()
      assert {:error, :no_capacity} = Capacity.grow_for_bursts(node)
      assert %Sandbox{state: :running} = Repo.reload!(active)
    end

    test "grows the node a paused sandbox resumes on", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      apply_resizes(node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
      assert Capacity.memory_limit_bytes(node_info(node)) == 9 * @gib
    end

    test "a placement leaves the room held for a sandbox that paused 20 minutes ago to its resume", %{
      template: template
    } do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 9 * @gib, cpus: 16}})
      resident(template, node)
      apply_resizes(node)
      paused_at = DateTime.add(DateTime.utc_now(:second), -1200, :second)

      paused =
        sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096, paused_at: paused_at)

      # 9 GiB holds the running guest and one more (2 × 4160 MiB plus the
      # reserve), and that one is the paused sandbox's: a new sandbox grows
      # the carve-out to 13 GiB, and the resume then needs no growth.
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert Capacity.memory_limit_bytes(node_info(node)) == 13 * @gib

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
      assert Capacity.memory_limit_bytes(node_info(node)) == 13 * @gib
    end

    test "a placement takes the room held for a resume when no node can grow", %{template: template} do
      node =
        connect_elastic(template, %{
          capacity: %{memory_bytes: 9 * @gib, cpus: 16},
          elastic: %{memory_ceiling_bytes: 9 * @gib}
        })

      resident(template, node)
      apply_resizes(node)
      paused_at = DateTime.add(DateTime.utc_now(:second), -60, :second)
      sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096, paused_at: paused_at)

      # The carve-out is at its ceiling, so the new sandbox takes the paused
      # one's room instead of being refused.
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert Capacity.memory_limit_bytes(node_info(node)) == 9 * @gib
    end

    test "a resume goes ahead once the kubelet applied its growth, before the daemon reports it", %{
      template: template
    } do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => applied_status("9Gi")}} end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
      # The daemon still reports the floor; a new placement keeps budgeting against it.
      assert Capacity.memory_limit_bytes(node_info(node)) == 8 * @gib
    end

    test "a resume reads the Pod often enough to go ahead soon after the kubelet applied its growth", %{
      template: template
    } do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      # Applied from the third read: two waits between reads.
      stub(KubernetesClient, :get_pod, fn _namespace, _pod ->
        if Agent.get_and_update(reads, &{&1, &1 + 1}) >= 2,
          do: {:ok, %{"status" => applied_status("9Gi")}},
          else: {:ok, %{"status" => %{}}}
      end)

      started = System.monotonic_time(:millisecond)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
      # Two waits of the presence poll (250 ms) would take at least 500 ms.
      assert System.monotonic_time(:millisecond) - started < 400
    end

    test "a resume goes ahead on the Pod watch's first applied status, without polling", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      stub(KubernetesClient, :get_pod, fn _namespace, _pod ->
        Agent.update(reads, &(&1 + 1))
        {:ok, %{"metadata" => %{"resourceVersion" => "41"}, "status" => %{}}}
      end)

      expect(KubernetesClient, :watch_pod, fn "tuist-sandboxes", _pod, "41", _timeout_ms, settle ->
        assert settle.(%{"status" => %{}}) == :cont
        {:halt, state} = settle.(%{"status" => applied_status("9Gi")})
        {:ok, state}
      end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
      assert Agent.get(reads, & &1) == 1
    end

    test "a resume waits past a deferral the kubelet wrote before it saw the growth", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      # An earlier CPU raise's OutOfcpu deferral, observed at generation 4,
      # is still on the Pod the growth's PATCH moved to generation 5.
      stale = %{
        "conditions" => [
          %{"type" => "PodResizePending", "status" => "True", "reason" => "Deferred", "observedGeneration" => 4}
        ]
      }

      stub(KubernetesClient, :get_pod, fn _namespace, _pod ->
        {:ok, %{"metadata" => %{"resourceVersion" => "41", "generation" => 5}, "status" => stale}}
      end)

      expect(KubernetesClient, :watch_pod, fn "tuist-sandboxes", _pod, "41", _timeout_ms, settle ->
        assert settle.(%{"metadata" => %{"generation" => 5}, "status" => stale}) == :cont

        current = put_in(stale, ["conditions", Access.at(0), "observedGeneration"], 5)
        assert settle.(%{"metadata" => %{"generation" => 5}, "status" => current}) == {:halt, :deferred}

        {:halt, state} = settle.(%{"metadata" => %{"generation" => 5}, "status" => applied_status("9Gi")})
        {:ok, state}
      end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
    end

    test "a resume polls the Pod when the watch fails", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      {:ok, reads} = Agent.start_link(fn -> 0 end)

      # Applied from the second read, which only the poll makes.
      stub(KubernetesClient, :get_pod, fn _namespace, _pod ->
        status = if Agent.get_and_update(reads, &{&1, &1 + 1}) >= 1, do: applied_status("9Gi"), else: %{}
        {:ok, %{"metadata" => %{"resourceVersion" => "41"}, "status" => status}}
      end)

      stub(KubernetesClient, :watch_pod, fn _namespace, _pod, _version, _timeout_ms, _settle ->
        {:error, "Kubernetes API get returned 403"}
      end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
    end

    test "a resume is not admitted on a growth the kubelet applied short of what it needs", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => applied_status("8Gi")}} end)

      assert {:error, :no_capacity} = Capacity.admit(paused)
      assert %Sandbox{state: :paused} = Repo.reload!(paused)
    end

    test "a resume waits out a deferred growth while the grant offers the memory", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      {:ok, polls} = Agent.start_link(fn -> 0 end)

      # Deferred past the first growth's wait, then applied once an idle
      # runner on the node is gone.
      stub(KubernetesClient, :get_pod, fn "tuist-sandboxes", _pod ->
        if Agent.get_and_update(polls, &{&1, &1 + 1}) == 3,
          do: :ok = Nodes.update(node, %{capacity: %{memory_bytes: 9 * @gib, cpus: 16}})

        {:ok, %{"status" => deferred_status()}}
      end)

      assert {:ok, %Sandbox{state: :resuming}} = Capacity.admit(paused)
    end

    test "a resume stops waiting for a deferred growth once CI reclaims the node", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      # CI reserves the host right after the kubelet defers the growth.
      stub(KubernetesClient, :get_pod, fn _namespace, _pod ->
        set_grant(node, allocation_reclaim: true)
        {:ok, %{"status" => deferred_status()}}
      end)

      started = System.monotonic_time(:millisecond)

      assert {:error, :no_capacity} = Capacity.admit(paused)
      # The test config waits up to a second for a deferral the grant backs.
      assert System.monotonic_time(:millisecond) - started < 500
      assert %Sandbox{state: :paused} = Repo.reload!(paused)
    end

    test "a draining server stops waiting for a deferred growth and leaves the sandbox paused", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      paused = sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 4096)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => deferred_status()}} end)
      stub(Draining, :draining?, fn -> true end)

      started = System.monotonic_time(:millisecond)

      assert {:error, :server_draining} = Capacity.admit(paused)
      # The test config waits up to a second for a deferral the grant backs.
      assert System.monotonic_time(:millisecond) - started < 500
      assert %Sandbox{state: :paused} = Repo.reload!(paused)
    end

    test "admits a work item once a growth for it is reported, and not before", %{template: template} do
      node = connect_elastic(template)
      resident(template, node)
      agent_environment = agent_environment_fixture(template: template)
      expect(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      refute Capacity.admissible?(agent_environment, "sesn_new")

      apply_resizes(node)
      assert Capacity.admissible?(agent_environment, "sesn_new")
    end

    test "budgets against the size asked for while a shrink is pending, and ignores a row of an earlier Pod",
         %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 12 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 10 * @gib, nil)
      assert Capacity.memory_limit_bytes(node_info(node)) == 10 * @gib

      insert_row(node, "sandboxd-replaced", 9 * @gib, nil)
      assert Capacity.memory_limit_bytes(node_info(node)) == 12 * @gib
    end

    test "shrinks a grown carve-out to the floor once the node hosts no agent sandbox", %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 12 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 12 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      sandbox_fixture(template: template, state: :deleted, node_name: node)
      target = 8 * @gib - 256 * @mib

      expect(Nodes, :call, fn ^node, "reclaim", %{target_bytes: ^target}, _opts -> {:ok, %{}} end)

      expect(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", _pod, bytes ->
        assert bytes == 8 * @gib
        {:ok, %{}}
      end)

      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 8 * @gib
      assert %SandboxNode{memory_limit_bytes: ^limit} = Repo.get(SandboxNode, node)
    end

    test "keeps what running sandboxes need plus one default shape when it shrinks", %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 24 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 24 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      for _ <- 1..2, do: resident(template, node)
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      # Two 4160 MiB guests, an 8256 MiB resume and the reserve round up to 17 GiB.
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 17 * @gib
    end

    test "keeps one default shape for a resume only while an agent sandbox runs there, and not under CI pressure",
         %{template: template} do
      node =
        connect_elastic(template, %{
          capacity: %{memory_bytes: 12 * @gib, cpus: 16},
          elastic: %{memory_floor_bytes: @gib}
        })

      insert_row(node, "sandboxd-" <> node, 12 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      an_hour_ago = DateTime.add(DateTime.utc_now(:second), -3600, :second)
      running = resident(template, node, 2048)
      sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 2048, paused_at: an_hour_ago)
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      # The 2112 MiB running guest, an 8256 MiB resume and the reserve: 11 GiB.
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 11 * @gib

      # CI pressure takes the headroom: the running guest and the reserve.
      assert {:ok, limit} = Capacity.shrink(node_info(node), true)
      assert limit == 3 * @gib

      # Once nothing runs there, paused sandboxes past the hold keep no room.
      running |> Ecto.Changeset.change(state: :paused, paused_at: an_hour_ago) |> Repo.update!()
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == @gib
    end

    test "keeps room for agent sandboxes that paused a moment ago past the default shape, until CI needs it",
         %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 24 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 24 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      resident(template, node)
      ago = fn seconds -> DateTime.add(DateTime.utc_now(:second), -seconds, :second) end

      for _ <- 1..2,
          do: sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 8192, paused_at: ago.(60))

      sandbox_fixture(template: template, state: :paused, node_name: node, memory_mb: 8192, paused_at: ago.(3600))
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      # The running guest and the two paused a minute ago (4160 + 2 × 8256
      # MiB plus the reserve) round up to 21 GiB; the one paused an hour ago
      # is not kept.
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 21 * @gib

      # CI pressure takes the held room too, down to the floor.
      assert {:ok, limit} = Capacity.shrink(node_info(node), true)
      assert limit == 8 * @gib
    end

    test "never shrinks below what running bursting guests can reach, not even under CI pressure",
         %{template: template} do
      node =
        connect_elastic(template, %{
          capacity: %{memory_bytes: 40 * @gib, cpus: 16},
          elastic: %{memory_floor_bytes: @gib}
        })

      insert_row(node, "sandboxd-" <> node, 40 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))

      for _ <- 1..2 do
        sandbox_fixture(
          template: template,
          state: :running,
          node_name: node,
          memory_mb: 8192,
          memory_limit_mb: 16_384,
          metered_memory_bytes: 10 * @gib
        )
      end

      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      # Each guest can reach its 16 GiB boot memory and its VMM, however
      # little its last report showed: 2 × 16448 MiB plus the reserve.
      assert {:ok, limit} = Capacity.shrink(node_info(node), true)
      assert limit == 33 * @gib
    end

    test "stops a shrink above what the daemon could not reclaim", %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 24 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 24 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      resident(template, node)

      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts ->
        {:ok, %{"memory_bytes" => 24 * @gib, "used_bytes" => 15 * @gib}}
      end)

      expect(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, bytes ->
        assert bytes == 16 * @gib
        {:ok, %{}}
      end)

      # The target is 13 GiB, but 15 GiB stay charged: the shrink keeps them
      # and the reclaim margin, rounded up.
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 16 * @gib
      assert %SandboxNode{memory_limit_bytes: ^limit} = Repo.get(SandboxNode, node)
    end

    test "holds a carve-out grown a moment ago", %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 12 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 12 * @gib, DateTime.utc_now(:second))
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert :unchanged = Capacity.shrink(node_info(node))
    end

    test "retries a shrink the kubelet has not applied yet", %{template: template} do
      node = connect_elastic(template, %{capacity: %{memory_bytes: 12 * @gib, cpus: 16}})
      insert_row(node, "sandboxd-" <> node, 8 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)

      expect(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, bytes ->
        assert bytes == 8 * @gib
        {:ok, %{}}
      end)

      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 8 * @gib
    end

    test "leaves a carve-out at its floor alone", %{template: template} do
      node = connect_elastic(template)
      insert_row(node, "sandboxd-" <> node, 8 * @gib, DateTime.add(DateTime.utc_now(), -600, :second))
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert :unchanged = Capacity.shrink(node_info(node))
    end

    defp deferred_status do
      %{"conditions" => [%{"type" => "PodResizePending", "status" => "True", "reason" => "Deferred"}]}
    end

    defp applied_status(quantity) do
      %{"containerStatuses" => [%{"name" => "sandboxd", "resources" => %{"limits" => %{"memory" => quantity}}}]}
    end

    test "moves on to the next node when the first defers its growth, and gives that growth back", %{
      template: template
    } do
      # The roomier ceiling puts `full` first.
      full = connect_elastic(template, %{elastic: %{memory_floor_bytes: 8 * @gib, memory_ceiling_bytes: 20 * @gib}})
      free = connect_elastic(template)
      resident(template, full)
      resident(template, free)
      test_pid = self()

      stub(KubernetesClient, :get_pod, fn "tuist-sandboxes", pod ->
        if pod == "sandboxd-" <> full, do: {:ok, %{"status" => deferred_status()}}, else: {:ok, %{"status" => %{}}}
      end)

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", pod, bytes ->
        send(test_pid, {:resized, pod, bytes})
        if pod == "sandboxd-" <> free, do: :ok = Nodes.update(free, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        {:ok, %{}}
      end)

      assert {:ok, ^free} = Capacity.place(new_sandbox(template))
      full_pod = "sandboxd-" <> full
      assert_received {:resized, ^full_pod, grown} when grown == 9 * @gib
      assert_received {:resized, ^full_pod, released} when released == 8 * @gib
      assert %SandboxNode{memory_limit_bytes: limit} = Repo.get(SandboxNode, full)
      assert limit == 8 * @gib
    end

    test "moves on to the next node when the first one's growth fails", %{template: template} do
      # The roomier ceiling puts `failing` first.
      failing = connect_elastic(template, %{elastic: %{memory_floor_bytes: 8 * @gib, memory_ceiling_bytes: 20 * @gib}})
      free = connect_elastic(template)
      resident(template, failing)
      resident(template, free)
      stub(KubernetesClient, :get_pod, fn "tuist-sandboxes", _pod -> {:ok, %{"status" => %{}}} end)

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", pod, bytes ->
        if pod == "sandboxd-" <> failing do
          {:error, :conflict}
        else
          :ok = Nodes.update(free, %{capacity: %{memory_bytes: bytes, cpus: 16}})
          {:ok, %{}}
        end
      end)

      assert {:ok, ^free} = Capacity.place(new_sandbox(template))
    end

    test "a later placement waits on the deferred growth an earlier one left instead of asking every node again", %{
      template: template
    } do
      full = connect_elastic(template, %{elastic: %{memory_floor_bytes: 8 * @gib, memory_ceiling_bytes: 20 * @gib}})
      last = connect_elastic(template)
      resident(template, full)
      resident(template, last)
      test_pid = self()
      stub(KubernetesClient, :get_pod, fn "tuist-sandboxes", _pod -> {:ok, %{"status" => deferred_status()}} end)

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", pod, bytes ->
        send(test_pid, {:resized, pod, bytes})
        {:ok, %{}}
      end)

      # Both nodes defer: the first growth is given back, the last one kept.
      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
      full_pod = "sandboxd-" <> full
      last_pod = "sandboxd-" <> last
      assert_received {:resized, ^full_pod, _grown}
      assert_received {:resized, ^full_pod, _released}
      assert_received {:resized, ^last_pod, _kept}

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
      refute_received {:resized, ^full_pod, _bytes}
      assert Repo.get!(SandboxNode, last).memory_limit_bytes == 9 * @gib
    end

    test "admits a work item once the kubelet applies its growth, before the daemon reports it", %{
      template: template
    } do
      node = connect_elastic(template)
      resident(template, node)
      agent_environment = agent_environment_fixture(template: template)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)
      stub(KubernetesClient, :get_pod, fn _namespace, _pod -> {:ok, %{"status" => applied_status("9Gi")}} end)

      assert Capacity.admissible?(agent_environment, "sesn_new")
      # The placement still waits for the daemon to report the new limit.
      assert Capacity.memory_limit_bytes(node_info(node)) == 8 * @gib
    end

    test "a node at a 1 GiB floor holds no sandbox until a sandbox needs it", %{template: template} do
      node =
        connect_elastic(template, %{
          capacity: %{memory_bytes: @gib, cpus: 16},
          elastic: %{memory_floor_bytes: @gib, memory_ceiling_bytes: 16 * @gib}
        })

      apply_resizes(node)

      # One 4160 MiB guest plus the 512 MiB reserve rounds up to 5 GiB.
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
      assert Capacity.memory_limit_bytes(node_info(node)) == 5 * @gib
    end

    defp connect_execution(overrides) do
      image = "sha-" <> String.duplicate("e", 40)

      node =
        connect_elastic(
          "bazel-#{TuistTestSupport.Utilities.unique_integer()}",
          Map.merge(
            %{
              execution_slots: 8,
              execution_deadlines: true,
              capacity: %{memory_bytes: 9 * @gib, cpus: 16},
              templates: [%{name: "bazel", tag: image, ready: true}],
              elastic: %{memory_floor_bytes: 9 * @gib, memory_ceiling_bytes: 17 * @gib}
            },
            overrides
          )
        )

      {node, image}
    end

    defp execution_vm(node \\ nil) do
      sandbox_fixture(purpose: :remote_execution, template: "bazel", state: :creating, node_name: node, memory_mb: 4096)
    end

    defp set_grant(node, attrs) do
      SandboxNode |> Repo.get!(node) |> Ecto.Changeset.change(attrs) |> Repo.update!()
    end

    test "execution VMs use a shared host's floor while CI has revoked its grant" do
      {node, image} = connect_execution(%{})
      set_grant(node, allocation_reclaim: true, allocation_memory_bytes: 0)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      # A 9 GiB floor holds two 4160 MiB guests beside the 512 MiB reserve.
      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
      # Past the floor, a revoked grant refuses the growth.
      assert {:error, :no_capacity} = Capacity.place_execution(execution_vm(), image)
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 9 * @gib
    end

    test "execution VMs skip a host the disk guard holds, even within its floor, until the guard lifts" do
      {node, image} = connect_execution(%{})
      set_grant(node, allocation_reclaim: true, allocation_disk_guard: true)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      # The 9 GiB floor has room, which a revoked grant alone would use.
      assert {:error, :no_capacity} = Capacity.place_execution(execution_vm(), image)

      set_grant(node, allocation_reclaim: false, allocation_disk_guard: false)
      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
    end

    test "execution VMs need free space above the kubelet's line for what they write, not their sparse workspace" do
      # The worker's budget, memory and CPU take many VMs, but the filesystem
      # it shares with the host's agent daemon has 50 GiB above the 200 GiB
      # line (less 1 GiB headroom): four 4 GiB memory images with 6 GiB of
      # writes each, where reserving the 30 GiB workspace took one.
      {node, image} =
        connect_execution(%{
          capacity: %{memory_bytes: 24 * @gib, cpus: 16},
          elastic: %{memory_floor_bytes: 24 * @gib, memory_ceiling_bytes: 24 * @gib},
          disk: %{total_bytes: 1000 * @gib, available_bytes: 251 * @gib, sandboxes_bytes: 0, budget_bytes: 500 * @gib}
        })

      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)
      test = self()
      handler = "execution-refusal-#{node}"

      :telemetry.attach(
        handler,
        [:tuist, :remote_execution, :placement_refusal],
        fn
          _event, _measurements, %{node: ^node, reason: reason}, _config -> send(test, {:refused, reason})
          _event, _measurements, _metadata, _config -> :ok
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      vm = fn ->
        sandbox_fixture(
          purpose: :remote_execution,
          template: "bazel",
          state: :creating,
          node_name: nil,
          memory_mb: 4096,
          workspace_gb: 30
        )
      end

      for _ <- 1..4, do: assert({:ok, ^node} = Capacity.place_execution(vm.(), image))
      refute_received {:refused, _reason}
      assert {:error, :no_capacity} = Capacity.place_execution(vm.(), image)
      assert_received {:refused, "filesystem"}
    end

    test "execution VMs go to the host with the most free CPU before the most free memory" do
      # Exclusive-CPU runners hold most of the roomier host's cores.
      {busy, image} =
        connect_execution(%{
          capacity: %{memory_bytes: 13 * @gib, cpus: 16},
          elastic: %{memory_floor_bytes: 13 * @gib, memory_ceiling_bytes: 17 * @gib}
        })

      {quiet, ^image} = connect_execution(%{})
      set_grant(busy, allocation_cpu_free_milli: 3_000)
      set_grant(quiet, allocation_cpu_free_milli: 4_000)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert {:ok, ^quiet} = Capacity.place_execution(execution_vm(), image)

      # The grant does not count the guests: with one 2-vCPU VM, 2 cores
      # are left on the quiet host against 3 on the busy one.
      assert {:ok, ^busy} = Capacity.place_execution(execution_vm(), image)
    end

    test "an execution placement skips a host another placement holds instead of queueing on it" do
      {busy, image} =
        connect_execution(%{
          capacity: %{memory_bytes: 13 * @gib, cpus: 16},
          elastic: %{memory_floor_bytes: 13 * @gib, memory_ceiling_bytes: 17 * @gib}
        })

      {quiet, ^image} = connect_execution(%{})
      set_grant(busy, allocation_cpu_free_milli: 3_000)
      set_grant(quiet, allocation_cpu_free_milli: 4_000)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      # Another server's placement holds the best host's lock.
      {:ok, other} = Postgrex.start_link(Keyword.take(Repo.config(), [:hostname, :port, :username, :password, :database]))
      host = String.replace_suffix(quiet, Nodes.execution_daemon_suffix(), "")
      Postgrex.query!(other, "SELECT pg_advisory_lock(7302, hashtext($1))", [host])

      placing = Task.async(fn -> Capacity.place_execution(execution_vm(), image) end)
      assert {:ok, {:ok, ^busy}} = Task.yield(placing, 2_000)

      Postgrex.query!(other, "SELECT pg_advisory_unlock(7302, hashtext($1))", [host])
      assert {:ok, ^quiet} = Capacity.place_execution(execution_vm(), image)
    end

    test "execution VMs grow a shared host's carve-out past the grant, up to its ceiling" do
      {node, image} = connect_execution(%{})
      # The grant has no memory to offer beyond what the daemon holds: every runner is busy.
      set_grant(node, allocation_memory_bytes: 9 * @gib, allocation_free_bytes: 0)
      apply_resizes(node)
      for _ <- 1..2, do: execution_vm(node)

      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 13 * @gib
      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 17 * @gib
      # Five guests would pass the 17 GiB ceiling.
      assert {:error, :no_capacity} = Capacity.place_execution(execution_vm(), image)
    end

    test "an execution carve-out grows once for every VM waiting for a node" do
      {node, image} = connect_execution(%{})
      test = self()

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> ^node, bytes ->
        :ok = Nodes.update(node, %{capacity: %{memory_bytes: bytes, cpus: 16}})
        send(test, {:resized, bytes})
        {:ok, %{}}
      end)

      for _ <- 1..2, do: execution_vm(node)
      lease = DateTime.add(DateTime.utc_now(:second), 60, :second)

      # Reserved by the scheduler, waiting for a node; the third does not fit the 17 GiB ceiling.
      [first, second, _third] =
        for _ <- 1..3 do
          execution_vm() |> Ecto.Changeset.change(execution_lease_expires_at: lease) |> Repo.update!()
        end

      # The two placed and two waiting 4160 MiB guests beside the 512 MiB reserve need 16.75 GiB.
      assert {:ok, ^node} = Capacity.place_execution(first, image)
      assert_received {:resized, limit}
      assert limit == 17 * @gib
      assert {:ok, ^node} = Capacity.place_execution(second, image)
      refute_received {:resized, _bytes}
    end

    test "execution placements keep every deferred growth, asking each node only for the VMs others will not take" do
      {first, image} = connect_execution(%{elastic: %{memory_floor_bytes: 9 * @gib, memory_ceiling_bytes: 34 * @gib}})
      {second, ^image} = connect_execution(%{elastic: %{memory_floor_bytes: 9 * @gib, memory_ceiling_bytes: 34 * @gib}})
      test = self()
      # Both nodes are full of CI runners: the kubelet defers every growth.
      stub(KubernetesClient, :get_pod, fn "tuist-sandboxes", _pod -> {:ok, %{"status" => deferred_status()}} end)

      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn "tuist-sandboxes", "sandboxd-" <> node, bytes ->
        send(test, {:resized, node, bytes})
        {:ok, %{}}
      end)

      for node <- [first, second], _ <- 1..2, do: execution_vm(node)
      lease = DateTime.add(DateTime.utc_now(:second), 60, :second)

      [asking | _waiting] =
        for _ <- 1..5 do
          execution_vm() |> Ecto.Changeset.change(execution_lease_expires_at: lease) |> Repo.update!()
        end

      assert {:error, :no_capacity} = Capacity.place_execution(asking, image)

      # Whichever node is asked first grows for all five waiting 4160 MiB VMs
      # (two placed, five waiting and the 512 MiB reserve: 28.9 GiB, rounded
      # up to 29); the other grows for the asking VM alone (13 GiB), not for
      # the same five again (29 GiB).
      sizes = for node <- [first, second], into: %{}, do: {node, Repo.get!(SandboxNode, node).memory_limit_bytes}
      assert Enum.sort(Map.values(sizes)) == [13 * @gib, 29 * @gib]

      # Neither growth was given back.
      for {node, size} <- sizes do
        assert_received {:resized, ^node, ^size}
        refute_received {:resized, ^node, _released}
      end
    end

    defp grown_execution_daemon(last_vm_placed_at) do
      {node, _image} = connect_execution(%{capacity: %{memory_bytes: 17 * @gib, cpus: 16}})
      set_grant(node, memory_limit_bytes: 17 * @gib, grown_at: DateTime.add(DateTime.utc_now(:second), -600, :second))
      # The last action's VM is already gone, so nothing running holds memory.
      sandbox_fixture(
        purpose: :remote_execution,
        template: "bazel",
        state: :deleted,
        node_name: node,
        inserted_at: last_vm_placed_at
      )

      node
    end

    test "an execution carve-out holds between a CI job's builds" do
      # Two minutes after the last placement, as between a job's builds.
      node = grown_execution_daemon(DateTime.add(DateTime.utc_now(), -120, :second))
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert :unchanged = Capacity.shrink(node_info(node))
    end

    test "an execution carve-out shrinks once the daemon has placed nothing for five minutes" do
      node = grown_execution_daemon(DateTime.add(DateTime.utc_now(), -301, :second))
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 9 * @gib
    end

    test "CI pressure shrinks an execution carve-out between actions" do
      node = grown_execution_daemon(DateTime.utc_now())
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)
      stub(KubernetesClient, :resize_sandbox_daemon_memory, fn _namespace, _pod, _bytes -> {:ok, %{}} end)

      assert {:ok, limit} = Capacity.shrink(node_info(node), true)
      assert limit == 9 * @gib
    end

    test "a fresh grant's warm floor grows an execution carve-out ahead of any action and bounds its shrink" do
      {node, _image} = connect_execution(%{})
      slots = fn n -> n * 4160 * @mib + 512 * @mib end
      set_grant(node, allocation_warm_bytes: slots.(4))
      apply_resizes(node)
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)

      # No VM is placed, yet the carve-out grows to four slots (16.6 GiB, whole GiB up).
      assert :ok = Capacity.reconcile_allocation(node)
      assert Repo.get!(SandboxNode, node).memory_limit_bytes == 17 * @gib

      # A lower floor shrinks it to three slots, not to the chart's 9 GiB floor.
      set_grant(node, allocation_warm_bytes: slots.(3), grown_at: DateTime.add(DateTime.utc_now(:second), -600, :second))
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 13 * @gib

      # A stale grant (a stopped controller) leaves only the chart's floor.
      set_grant(node, allocation_observed_at: DateTime.add(DateTime.utc_now(), -60, :second))
      assert {:ok, limit} = Capacity.shrink(node_info(node))
      assert limit == 9 * @gib
    end

    test "agent sandboxes still need the grant's memory to grow", %{template: template} do
      node = connect_elastic(template)
      set_grant(node, allocation_memory_bytes: 8 * @gib, allocation_free_bytes: 0)
      resident(template, node)
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))
    end

    test "a growth the host's other carve-out was asked for since the grant comes off this one", %{template: template} do
      node = connect_elastic(template)
      worker = node <> Nodes.execution_daemon_suffix()
      # The grant offers 9 GiB, enough for a second guest, counting the
      # worker at its 9 GiB floor. The worker has since been asked for 13.
      set_grant(node,
        allocation_memory_bytes: 9 * @gib,
        allocation_free_bytes: 0,
        allocation_sibling_memory_bytes: 9 * @gib
      )

      insert_row(worker, "worker-#{node}", 13 * @gib, DateTime.utc_now(:second))
      resident(template, node)
      apply_resizes(node)

      assert {:error, :no_capacity} = Capacity.place(new_sandbox(template))

      # Once the worker is back at what the grant counted, the growth fits.
      set_grant(worker, memory_limit_bytes: 9 * @gib)
      assert {:ok, ^node} = Capacity.place(new_sandbox(template))
    end

    test "explains why each node cannot take a sandbox", %{template: template} do
      reclaiming = connect_elastic(template)
      set_grant(reclaiming, allocation_reclaim: true)
      # A second guest does not fit the 8 GiB floor, and the grant does not
      # offer the 8.6 GiB a growth needs.
      limited = connect_elastic(template)
      resident(template, limited)
      set_grant(limited, allocation_memory_bytes: 8 * @gib, allocation_free_bytes: 0)
      # The grant offers the growth; the carve-out only has not grown.
      unsized = connect_elastic(template)
      resident(template, unsized)
      roomy = connect_elastic(template)

      assert Capacity.refusal_reasons(new_sandbox(template), [reclaiming, limited, unsized, roomy, "gone"]) == %{
               reclaiming => [:ci_reclaim],
               limited => [:allocation_limit],
               unsized => [:growth_failed],
               roomy => [:room],
               "gone" => [:not_ready]
             }
    end

    test "a carve-out row created at 1 GiB before the daemon connected budgets and shrinks from the floor" do
      {node, image} = connect_execution(%{})
      set_grant(node, memory_limit_bytes: @gib)
      # Shrinking the Pod below its floor would be refused by nothing else.
      reject(&KubernetesClient.resize_sandbox_daemon_memory/3)
      stub(Nodes, :call, fn ^node, "reclaim", _args, _opts -> {:ok, %{}} end)

      assert Capacity.memory_limit_bytes(node_info(node)) == 9 * @gib
      assert :unchanged = Capacity.shrink(node_info(node))
      assert {:ok, ^node} = Capacity.place_execution(execution_vm(), image)
    end

    test "the execution image is the template most execution daemons have ready" do
      old = "sha-" <> String.duplicate("a", 40)
      new = "sha-" <> String.duplicate("b", 40)
      daemon = fn tags -> %{execution_slots: 4, execution_deadlines: true, templates: tags} end
      ready = &%{name: "bazel", tag: &1, ready: true}

      stub(Nodes, :connected_nodes, fn ->
        [
          daemon.([ready.(new)]),
          daemon.([ready.(new), %{name: "bazel", tag: old, ready: false}]),
          daemon.([ready.(old)]),
          # Agent daemons and other templates are not execution images.
          %{execution_slots: 0, templates: [ready.(old)]},
          %{execution_slots: 0, templates: [ready.(old)]},
          daemon.([%{name: "default", tag: old, ready: true}])
        ]
      end)

      assert Capacity.execution_image_tag() == new

      stub(Nodes, :connected_nodes, fn -> [%{execution_slots: 0, templates: [ready.(old)]}] end)
      assert Capacity.execution_image_tag() == nil
    end

    test "execution daemons vote for their configured tag over the older tags they keep" do
      # The older tag sorts greater, so a tie between everything ready would pick it.
      old = "sha-" <> String.duplicate("b", 40)
      new = "sha-" <> String.duplicate("a", 40)
      ready = &%{name: "bazel", tag: &1, ready: true}

      daemon = fn configured, templates ->
        %{
          execution_slots: 4,
          execution_deadlines: true,
          default_template: "bazel",
          default_template_tag: configured,
          templates: templates
        }
      end

      rolled = daemon.(new, [ready.(old), ready.(new)])
      stub(Nodes, :connected_nodes, fn -> [rolled, rolled] end)
      assert Capacity.execution_image_tag() == new

      # Until its tag is ready, and when it reports none, a daemon votes for every tag it has ready:
      # two votes each, a tie the older tag wins, where a daemon voting for nothing would hand it to the new one.
      building = daemon.(new, [ready.(old), %{name: "bazel", tag: new, ready: false}])
      unconfigured = %{execution_slots: 4, execution_deadlines: true, templates: [ready.(old)]}
      stub(Nodes, :connected_nodes, fn -> [rolled, rolled, building, unconfigured] end)
      assert Capacity.execution_image_tag() == old
    end

    test "the execution rootfs identity is the one an execution daemon reports for the tag" do
      tag = "sha-" <> String.duplicate("a", 40)
      other = "sha-" <> String.duplicate("b", 40)
      bazel = &%{name: "bazel", tag: &1, ready: true, rootfs_source: &2}

      stub(Nodes, :connected_nodes, fn ->
        [
          # An agent daemon's template and another tag's identity do not count.
          %{execution_slots: 0, templates: [bazel.(tag, "sha-111111111111")]},
          %{execution_slots: 4, templates: [bazel.(other, "sha-222222222222"), bazel.(tag, nil)]},
          %{execution_slots: 4, templates: [%{name: "default", tag: tag, rootfs_source: "sha-333333333333"}]},
          %{execution_slots: 4, templates: [bazel.(tag, "sha-444444444444")]}
        ]
      end)

      assert Capacity.execution_rootfs_source(tag) == "sha-444444444444"
      assert Capacity.execution_rootfs_source("sha-" <> String.duplicate("c", 40)) == nil
      assert Capacity.execution_rootfs_source(nil) == nil
    end

    defp insert_row(node, pod_name, limit, grown_at) do
      %SandboxNode{}
      |> SandboxNode.changeset(%{
        name: node,
        pod_name: pod_name,
        memory_limit_bytes: limit,
        grown_at: grown_at,
        allocation_observed_at: DateTime.utc_now(),
        allocation_memory_bytes: 40 * @gib,
        allocation_free_bytes: 40 * @gib,
        allocation_reclaim: false
      })
      |> Repo.insert!(on_conflict: :replace_all, conflict_target: :name)
    end
  end
end
