defmodule Tuist.RemoteExecution.Scheduler do
  @moduledoc """
  An account's execution scheduler: one process per account in the cluster,
  registered under a `:global` name and started by the first request.

  Operations, the queue and VM assignment live only in this process. Nothing
  is persisted per action: when the process is lost, so are its queued and
  running operations, and Bazel re-executes them after `WaitExecution` returns
  `NOT_FOUND` or the stream fails. Identical in-flight actions of a project
  share one operation, so those retries attach to the running execution.

  Concurrency is still bounded in PostgreSQL, per VM rather than per action
  (`Tuist.RemoteExecution.VMs`). The scheduler keeps up to four
  pristine VMs ready beyond current demand, renews its rows' leases in
  batches and destroys each VM after its single action.
  """
  use GenServer, restart: :temporary

  alias Tuist.Environment
  alias Tuist.RemoteExecution
  alias Tuist.RemoteExecution.Limits
  alias Tuist.RemoteExecution.Settings
  alias Tuist.RemoteExecution.Usage
  alias Tuist.RemoteExecution.VMs
  alias Tuist.Sandboxes.Nodes

  @supervisor Tuist.RemoteExecution.Schedulers
  @tasks Tuist.RemoteExecution.Tasks
  @tick_ms 5_000
  @renew_ms 20_000
  @refresh_ms 30_000
  @retain_completed_ms 60_000
  @queue_timeout_ms 900_000
  @idle_stop_ms 600_000
  @destroy_retry_ms 10_000
  @prepare_backoff_ms 5_000
  # How long queued operations wait on the account's limits before they ask
  # for them to grow (`Limits.request/2`).
  @limit_growth_after_ms 15_000
  # Demand sizing for the warm pool: observed preparation time is the lead
  # time, and a build's peak outlives the gap between builds.
  @warm_hold_ms 60_000
  @max_warm_vms 4
  # While the warm pool is held, one VM of each other size the account ran an
  # action in within this window is kept ready too: a build that needs a
  # larger VM tends to need it on every run, once, and would otherwise wait
  # for its preparation.
  @size_memory_ms 86_400_000
  @initial_prepare_ms 50
  # Reserves and placements of one account run at most this many at a time.
  # Each waits for the account's advisory lock, then a node's, holding a
  # pooled database connection: on 2026-12-02 a burst left the scheduler's
  # pod none of its 15 free, and prepares took nine times as long. Twelve
  # was no faster than six: placements still queued on node locks
  # (`Capacity.place_execution/3` spreads them across nodes instead).
  @max_preparing 6
  # A VM is assigned only while its last renewal leaves most of the lease.
  @fresh_lease_ms 40_000
  # A cached project credential must outlive the longest action it is given to.
  @token_min_remaining_seconds 780
  # The gateway stops using a lease this long before its node expires it.
  @lease_margin_ms 5_000
  # How long starting a scheduler waits for peers to report their uptime.
  @host_lookup_ms 1_000
  # When an action has waited this long for node room, the fleet will not
  # clear its backlog well within `@queue_timeout_ms`, so the scheduler tells
  # every scheduler, at most every `@fleet_report_ms`, to refuse new builds
  # for `@fleet_full_hold_ms`. A build that already sent actions keeps going:
  # refusing those would only waste what it already ran.
  @fleet_full_after_ms 300_000
  @fleet_report_ms 20_000
  @fleet_full_hold_ms 60_000
  # How long after its last action a build still counts as running.
  @invocation_memory_ms 600_000

  def name(account_id), do: {:global, {__MODULE__, account_id}}

  def whereis(account_id) do
    case :global.whereis_name({__MODULE__, account_id}) do
      :undefined -> nil
      pid -> pid
    end
  end

  def child_spec(opts) do
    %{id: {__MODULE__, Keyword.fetch!(opts, :account_id)}, start: {__MODULE__, :start_link, [opts]}, restart: :temporary}
  end

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: name(Keyword.fetch!(opts, :account_id)))
  end

  def submit(account_id, attrs, wait_ms) do
    with {:ok, pid} <- ensure_started(account_id) do
      call(pid, {:submit, attrs, wait_ms}, wait_ms)
    end
  end

  def lease(account_id, attrs, wait_ms) do
    with {:ok, pid} <- ensure_started(account_id) do
      call(pid, {:lease, attrs, wait_ms}, wait_ms)
    end
  end

  def await(account_id, project_id, id, after_state, wait_ms) do
    case whereis(account_id) do
      nil -> {:error, :not_found}
      pid -> call(pid, {:await, project_id, id, after_state, wait_ms}, wait_ms)
    end
  end

  @doc """
  The project's operations queued or running in this scheduler right now.
  Leases are not actions: the gateway leases VMs ahead of demand and claims
  them on the node directly, so the scheduler never sees what runs on them.
  The scheduler is never started for this: without one the account has
  nothing queued or running here.
  """
  def activity(account_id, project_id) do
    case whereis(account_id) do
      nil -> {:ok, []}
      pid -> call(pid, {:activity, project_id}, 0)
    end
  end

  def reload(account_id) do
    case whereis(account_id) do
      nil -> :ok
      pid -> send(pid, :refresh)
    end

    :ok
  end

  defp ensure_started(account_id) do
    case whereis(account_id) do
      nil ->
        with {:error, :unavailable} <- start_on(host(), account_id), do: start_on(node(), account_id)

      pid ->
        {:ok, pid}
    end
  end

  # The scheduler's operations live only in its process, so stopping its
  # node loses them. A rolling server update replaces the oldest pods first:
  # started on whichever node took the request, a scheduler a rollout lost
  # came back on another old pod and was lost again (twice in one rollout on
  # 2026-12-07). The youngest web node is the last one a rollout replaces.
  defp host do
    nodes = Node.list()

    nodes
    |> :erpc.multicall(__MODULE__, :uptime_ms, [], @host_lookup_ms)
    |> Enum.zip(nodes)
    |> Enum.flat_map(fn
      {{:ok, uptime}, node} when is_integer(uptime) -> [{uptime, node}]
      _older_release_or_not_web -> []
    end)
    |> Enum.concat([{uptime_ms() || 0, node()}])
    |> Enum.min_by(&elem(&1, 0))
    |> elem(1)
  end

  @doc false
  # How long this node has run, for `host/0` on its peers; nil off web nodes,
  # which take no remote execution requests.
  def uptime_ms, do: if(Environment.web?(), do: elem(:erlang.statistics(:wall_clock), 0))

  defp start_on(node, account_id) do
    case DynamicSupervisor.start_child({@supervisor, node}, {__MODULE__, account_id: account_id}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      _ -> {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  # A scheduler that stops mid-call loses its operations by design. The caller
  # reports the operation as unknown, which Bazel answers by executing again.
  defp call(pid, message, wait_ms) do
    GenServer.call(pid, message, wait_ms + 5_000)
  catch
    :exit, _ -> {:error, :unavailable}
  end

  @impl GenServer
  def init(opts) do
    account_id = Keyword.fetch!(opts, :account_id)

    case RemoteExecution.available_settings(account_id) do
      {:ok, settings} ->
        Process.flag(:trap_exit, true)
        :ok = Phoenix.PubSub.subscribe(Tuist.PubSub, VMs.room_topic())
        Process.send_after(self(), :tick, @tick_ms)
        Process.send_after(self(), :renew, @renew_ms)
        Process.send_after(self(), :refresh, @refresh_ms)
        since = DateTime.add(DateTime.utc_now(), -@size_memory_ms, :millisecond)

        {:ok,
         start_task(
           %{
             account_id: account_id,
             settings: settings,
             # Template tag => the rootfs identity workers accept as its pin.
             rootfs_images: rootfs_images(%{}, settings),
             ops: %{},
             queue: :queue.new(),
             lease_waiters: :queue.new(),
             inflight: %{},
             vms: %{},
             tasks: %{},
             tokens: %{},
             blocked_on: nil,
             # `{cpu_milli, memory_mb}` the account's rows with a lapsed lease
             # still charge (`VMs.lapsed_charge/1`): no VM here, but
             # `VMs.reserve/3` counts them until the reaper deletes them.
             lapsed: {0, 0},
             # Whether the last placement found no node with room. Until one
             # succeeds, the placements on the way wait on node room too.
             short_of_room: false,
             prepare_after: now_ms(),
             active_at: now_ms(),
             arrivals: :queue.new(),
             prepare_ms: @initial_prepare_ms,
             warm_peak: 0,
             warm_peak_at: now_ms(),
             # Size => when the account last asked for it, monotonic.
             sizes_seen: %{},
             # Bazel invocation => when it last submitted an action, monotonic.
             invocations: %{},
             # Wall-clock milliseconds until which new builds are refused,
             # from the last report that the fleet is full.
             fleet_full_until: 0,
             fleet_reported_at: nil
           },
           :sizes_seen,
           fn -> Usage.memory_sizes_gb(account_id, since) end
         ), {:continue, :reconcile}}

      _ ->
        :ignore
    end
  end

  @impl GenServer
  def handle_continue(:reconcile, state), do: {:noreply, reconcile(state)}

  @impl GenServer
  def handle_call({:submit, _attrs, _wait_ms}, _from, %{settings: nil} = state) do
    {:reply, {:error, :unavailable}, state}
  end

  def handle_call({:lease, _attrs, _wait_ms}, _from, %{settings: nil} = state) do
    {:reply, {:error, :unavailable}, state}
  end

  def handle_call({:submit, attrs, wait_ms}, from, state) do
    state = %{state | active_at: now_ms()}
    key = {attrs.project_id, attrs.hash, attrs.size}

    case not attrs.skip_cache and Map.get(state.inflight, key) do
      id when is_binary(id) ->
        submitted("deduplicated")
        wait_for(state, id, from, :done, wait_ms)

      _ ->
        cond do
          not Settings.fits?(state.settings, attrs.memory_gb) ->
            submitted("too_large")
            op = new_operation(attrs, state.settings, 0)
            message = "the action asks for a larger VM than the account's remote execution limits hold"
            state = state |> put_op(op) |> complete(op.id, {:error, 9, message})
            wait_for(state, op.id, from, :done, wait_ms)

          new_build_refused?(state, attrs.invocation_id) ->
            submitted("fleet_full")
            {:reply, {:error, :fleet_full}, state}

          :queue.len(state.queue) >= queue_limit(state.settings) ->
            submitted("queue_full")
            {:reply, {:error, :queue_full}, state}

          true ->
            submitted("accepted")
            op = new_operation(attrs, state.settings, :queue.len(state.queue))
            inflight = if attrs.skip_cache, do: state.inflight, else: Map.put(state.inflight, key, op.id)

            state =
              dispatch(%{
                state
                | ops: Map.put(state.ops, op.id, op),
                  queue: :queue.in(op.id, state.queue),
                  inflight: inflight,
                  arrivals: :queue.in(state.active_at, state.arrivals),
                  sizes_seen: Map.put(state.sizes_seen, op.memory_gb, state.active_at),
                  invocations: remember_invocation(state.invocations, attrs.invocation_id, state.active_at)
              })

            wait_for(state, op.id, from, :done, wait_ms)
        end
    end
  end

  def handle_call({:activity, project_id}, _from, state) do
    now = now_ms()
    wall_now = System.system_time(:millisecond)

    actions =
      for {_id, %{project_id: ^project_id, state: op_state} = op} <- state.ops, op_state in [:queued, :executing] do
        mono = if op_state == :queued, do: op.queued_mono, else: op.dispatched_mono

        %{
          id: op.id,
          state: if(op_state == :queued, do: "queued", else: "running"),
          action_digest: "#{op.hash}/#{op.size}",
          invocation_id: op.invocation_id,
          mnemonic: op.mnemonic,
          target: op.target,
          memory_gb: op.memory_gb,
          since: DateTime.from_unix!(wall_now - (now - mono), :millisecond)
        }
      end

    {:reply, {:ok, actions}, state}
  end

  def handle_call({:lease, attrs, wait_ms}, from, state) do
    timer = make_ref()
    Process.send_after(self(), {:lease_timeout, timer}, wait_ms)
    waiter = %{from: from, attrs: attrs, timer: timer}
    {:noreply, dispatch(%{state | active_at: now_ms(), lease_waiters: :queue.in(waiter, state.lease_waiters)})}
  end

  def handle_call({:await, project_id, id, after_state, wait_ms}, from, state) do
    state = %{state | active_at: now_ms()}

    case Map.get(state.ops, id) do
      %{project_id: ^project_id} when is_binary(after_state) ->
        wait_for(state, id, from, {:change, after_state}, wait_ms)

      %{project_id: ^project_id} ->
        wait_for(state, id, from, :done, 0)

      _ ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl GenServer
  def handle_info({ref, result}, state) when is_reference(ref) do
    case Map.pop(state.tasks, ref) do
      {nil, _tasks} ->
        {:noreply, state}

      {task, tasks} ->
        Process.demonitor(ref, [:flush])
        {:noreply, mark_waits(handle_task(task, result, %{state | tasks: tasks}))}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.tasks, ref) do
      {nil, _tasks} -> {:noreply, state}
      {task, tasks} -> {:noreply, mark_waits(handle_task(task, :crashed, %{state | tasks: tasks}))}
    end
  end

  def handle_info({:waiter_timeout, id, timer}, state) do
    case Map.get(state.ops, id) do
      nil ->
        {:noreply, state}

      op ->
        {expired, waiting} = Enum.split_with(op.waiters, fn {_from, _mode, waiter} -> waiter == timer end)
        Enum.each(expired, fn {from, _mode, _timer} -> GenServer.reply(from, {:ok, view(op)}) end)
        {:noreply, put_op(state, %{op | waiters: waiting})}
    end
  end

  def handle_info({:lease_timeout, timer}, state) do
    {expired, waiting} = state.lease_waiters |> :queue.to_list() |> Enum.split_with(&(&1.timer == timer))

    Enum.each(expired, fn waiter ->
      GenServer.reply(waiter.from, {:ok, nil})
      leased("timeout")
    end)

    {:noreply, %{state | lease_waiters: :queue.from_list(waiting)}}
  end

  # Any account's VM deletion frees node room; one waiting for it retries now.
  def handle_info({:remote_execution_room, _node}, %{blocked_on: :node} = state),
    do: {:noreply, reconcile(%{state | blocked_on: nil})}

  def handle_info({:remote_execution_room, _node}, state), do: {:noreply, state}

  def handle_info({:remote_execution_fleet_full, until}, state),
    do: {:noreply, %{state | fleet_full_until: max(state.fleet_full_until, until)}}

  # A placement found no room until a carve-out grows: the operations that
  # wait for its VM wait for node room from now on.
  def handle_info({:growing, placeholder}, state) do
    case Map.get(state.vms, placeholder) do
      %{state: :reserving} = vm -> {:noreply, state |> put_vm(Map.put(vm, :growing, true)) |> mark_waits()}
      _ -> {:noreply, state}
    end
  end

  def handle_info({:destroy, vm_id}, state) do
    case Map.get(state.vms, vm_id) do
      %{state: :retiring} = vm -> {:noreply, start_destroy(state, vm, nil)}
      _ -> {:noreply, state}
    end
  end

  def handle_info(:renew, state) do
    Process.send_after(self(), :renew, @renew_ms)
    ids = for {id, %{sandbox: %{}}} <- state.vms, do: id
    sent_at = now_ms()
    account_id = state.account_id

    {:noreply, start_task(state, {:renew, ids, sent_at}, fn -> {VMs.renew(ids), VMs.lapsed_charge(account_id)} end)}
  end

  def handle_info(:refresh, state) do
    case RemoteExecution.available_settings(state.account_id) do
      {:ok, settings} ->
        Process.send_after(self(), :refresh, @refresh_ms)
        rootfs_images = rootfs_images(state.rootfs_images, settings)
        {:noreply, reconcile(%{state | settings: settings, rootfs_images: rootfs_images})}

      # A worker restart, in place or replaced, leaves no daemon connected
      # for a moment where it is the only one. Queued actions wait for it
      # (or the queue timeout) rather than fail with a code Bazel does not
      # retry.
      {:error, :no_execution_image} when state.settings != nil ->
        Process.send_after(self(), :refresh, @refresh_ms)
        {:noreply, state}

      _ ->
        Process.send_after(self(), :refresh, @refresh_ms)
        state = fail_queued(%{state | settings: nil}, 9, "execution disabled")
        {:noreply, reconcile(state)}
    end
  end

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick_ms)
    now = now_ms()

    expired = for {id, %{state: :queued, queued_mono: at}} <- state.ops, now - at > @queue_timeout_ms, do: id
    state = Enum.reduce(expired, state, &complete(&2, &1, {:error, 14, "execution queue timed out"}))

    ops =
      Map.reject(state.ops, fn {_id, op} ->
        op.state == :completed and op.waiters == [] and now - op.completed_mono > @retain_completed_ms
      end)

    invocations = Map.filter(state.invocations, fn {_id, at} -> now - at <= @invocation_memory_ms end)
    state = %{state | ops: ops, blocked_on: nil, invocations: invocations} |> reconcile() |> report_fleet_full(now)

    if idle?(state, now), do: {:stop, :normal, state}, else: {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Stopping hands the VMs to the minute reaper instead of waiting out their
  # leases. Running actions end with this process; Bazel retries them.
  @impl GenServer
  def terminate(_reason, state) do
    VMs.expire(for {id, %{sandbox: %{}}} <- state.vms, do: id)
  end

  # Prefetched inputs are kept only while a VM is likely to free up soon, which
  # bounds what a long queue holds in memory. Later actions fetch their own.
  defp new_operation(attrs, settings, queued) do
    attrs = if queued >= settings.max_concurrency, do: %{attrs | inputs: nil}, else: attrs

    Map.merge(attrs, %{
      id: Ecto.UUID.generate(),
      state: :queued,
      queued_at_unix_us: System.system_time(:microsecond),
      queued_mono: now_ms(),
      dispatched_mono: nil,
      completed_mono: nil,
      cas_endpoint: settings.cas_endpoint,
      waiters: [],
      vm: nil,
      response: nil,
      cacheable: false,
      code: 0,
      message: nil,
      waits: %{},
      wait_cause: :scheduling,
      wait_mark: now_ms()
    })
  end

  defp wait_for(state, id, from, mode, wait_ms) do
    op = Map.fetch!(state.ops, id)

    if wait_ms <= 0 or satisfied?(op, mode) do
      {:reply, {:ok, view(op)}, state}
    else
      timer = make_ref()
      Process.send_after(self(), {:waiter_timeout, id, timer}, wait_ms)
      {:noreply, put_op(state, %{op | waiters: [{from, mode, timer} | op.waiters]})}
    end
  end

  defp satisfied?(%{state: :completed}, _mode), do: true
  defp satisfied?(op, {:change, after_state}), do: Atom.to_string(op.state) != after_state
  defp satisfied?(_op, :done), do: false

  defp notify(state, id) do
    op = Map.fetch!(state.ops, id)
    {ready, waiting} = Enum.split_with(op.waiters, fn {_from, mode, _timer} -> satisfied?(op, mode) end)
    Enum.each(ready, fn {from, _mode, _timer} -> GenServer.reply(from, {:ok, view(op)}) end)
    put_op(state, %{op | waiters: waiting})
  end

  defp view(op) do
    base = %{
      id: op.id,
      state: Atom.to_string(op.state),
      done: op.state == :completed,
      queued_at_unix_us: op.queued_at_unix_us,
      queue_waits_ms: Map.new(op.waits, fn {cause, ms} -> {Atom.to_string(cause), ms} end),
      response: op.response,
      code: op.code,
      message: op.message
    }

    # The VM, once dispatched, for the gateway's action record.
    base = if op.vm, do: Map.put(base, :sandbox_id, op.vm), else: base

    if op.cacheable,
      do: Map.merge(base, %{cacheable: true, action_hash: op.hash, action_size: op.size, cas_endpoint: op.cas_endpoint}),
      else: base
  end

  # Each queued operation, oldest first, takes a ready VM of its size; the
  # others keep their place.
  defp dispatch(state) do
    {state, waiting} =
      state.queue
      |> :queue.to_list()
      |> Enum.reduce({state, []}, fn id, {state, waiting} ->
        case Map.get(state.ops, id) do
          %{state: :queued} = op ->
            case ready_vm(state, op.memory_gb) do
              nil -> {state, [id | waiting]}
              vm -> {start_run(state, op, vm), waiting}
            end

          # Completed while queued (timed out, disabled or refused).
          _ ->
            {state, waiting}
        end
      end)

    mark_waits(grant_leases(%{state | queue: :queue.from_list(Enum.reverse(waiting))}))
  end

  defp ready_vm(state, memory_gb) do
    now = now_ms()

    state.vms
    |> Map.values()
    |> Enum.filter(&(&1.state == :ready and &1.memory_gb == memory_gb and now - &1.renewed_at < @fresh_lease_ms))
    |> Enum.min_by(& &1.renewed_at, fn -> nil end)
  end

  defp start_run(state, op, vm) do
    request = %{
      endpoint: op.cas_endpoint,
      account: op.account_name,
      instance: op.project_name,
      hash: op.hash,
      size: op.size,
      image: vm.sandbox.template_tag,
      memory_gb: vm.memory_gb
    }

    request = if op.inputs, do: Map.put(request, :inputs, op.inputs), else: request
    request = with_rootfs_image(request, state, vm)
    guarantee = guarantee(state, op, vm)
    request = if guarantee, do: Map.put(request, :cpu_guarantee_milli, guarantee), else: request

    token = cached_token(state, op.project_id)

    now = now_ms()

    state
    |> put_op(%{charge_wait(op, now) | state: :executing, vm: vm.id, inputs: nil, dispatched_mono: now})
    |> put_vm(vm |> Map.put(:state, :busy) |> Map.put(:guarantee_milli, guarantee))
    |> start_task({:run, op.id, vm.id}, fn -> VMs.execute(vm.sandbox, request, op.project_id, token) end)
    |> notify(op.id)
  end

  # The CPU guarantee the action runs with on a bursting VM: what its last
  # runs used (`TaskSizes`), within what the account's vCPU limit leaves
  # beside its other VMs, which hold their own action's guarantee or the one
  # they were reserved with. The action never waits for it: it runs with what
  # is left, at least half a vCPU. Nil keeps the VM's weight.
  defp guarantee(state, op, vm) do
    case Map.get(op, :cpu_guarantee_milli) do
      wanted when is_integer(wanted) and wanted > 0 ->
        others =
          state.vms
          |> Map.values()
          |> Enum.reject(&(&1.id == vm.id))
          |> Enum.map(&(Map.get(&1, :guarantee_milli) || Settings.shape(&1.memory_gb).vcpus * 1000))
          |> Enum.sum()

        wanted |> min(state.settings.vcpus * 1000 - others) |> max(500)

      _ ->
        nil
    end
  end

  # Queued operations take ready VMs first; leases get the rest of the
  # account's default size, the only one leased. The gateway runs an action
  # without `tuist-memory-gb` on it, or one that asks for its size.
  defp grant_leases(state) do
    with {:value, waiter} <- :queue.peek(state.lease_waiters),
         %{} = vm <- ready_vm(state, Settings.default_memory_gb(state.settings)) do
      grant_leases(grant(%{state | lease_waiters: :queue.drop(state.lease_waiters)}, waiter, vm))
    else
      _ -> reconcile(state)
    end
  end

  defp grant(state, waiter, vm) do
    case direct_endpoint(vm.sandbox.node_name) do
      nil ->
        GenServer.reply(waiter.from, {:error, :unsupported})
        leased("unsupported")
        state

      endpoint ->
        nonce = :crypto.strong_rand_bytes(32)
        digest = Base.encode16(:crypto.hash(:sha256, nonce), case: :lower)
        project_id = waiter.attrs.project_id
        token = cached_token(state, project_id)

        scope = %{
          endpoint: state.settings.cas_endpoint,
          account: waiter.attrs.account_name,
          instance: waiter.attrs.project_name
        }

        GenServer.reply(
          waiter.from,
          {:ok,
           with_rootfs_image(
             %{
               sandbox_id: vm.sandbox.id,
               endpoint: endpoint,
               nonce: Base.encode64(nonce),
               image: vm.sandbox.template_tag,
               cas_endpoint: state.settings.cas_endpoint,
               memory_gb: vm.memory_gb,
               expires_in_ms: VMs.claim_timeout_ms() - @lease_margin_ms
             },
             state,
             vm
           )}
        )

        %{state | arrivals: :queue.in(now_ms(), state.arrivals)}
        |> put_vm(%{vm | state: :leased})
        |> start_task({:lease, vm.id, project_id}, fn -> VMs.lease(vm.sandbox, digest, project_id, token, scope) end)
    end
  end

  # The executor also accepts actions pinned to the rootfs identity of its
  # VM's template. A VM still preparing when the settings move to a new tag
  # runs its action on the old one, so the identity is the VM's, not the
  # settings'.
  defp with_rootfs_image(request, state, vm) do
    case Map.fetch(state.rootfs_images, vm.sandbox.template_tag) do
      {:ok, rootfs} -> Map.put(request, :rootfs_image, rootfs)
      :error -> request
    end
  end

  # A tag's identity never changes, so one the workers stop reporting still holds.
  defp rootfs_images(known, %{image_tag: tag, rootfs_image: rootfs}) when is_binary(rootfs),
    do: Map.put(known, tag, rootfs)

  defp rootfs_images(known, _settings), do: known

  defp direct_endpoint(node) do
    case Nodes.lookup(node) do
      {:ok, _pid, %{direct_exec_endpoint: "http" <> _ = endpoint}} -> endpoint
      _ -> nil
    end
  end

  defp cached_token(state, project_id) do
    case Map.get(state.tokens, project_id) do
      {token, expires_at} -> if expires_at - System.system_time(:second) >= @token_min_remaining_seconds, do: token
      nil -> nil
    end
  end

  defp handle_task({:run, op_id, vm_id}, result, state) do
    {result, state} =
      case result do
        {result, {token, expires_at}} ->
          {result, put_in(state.tokens[Map.fetch!(state.ops, op_id).project_id], {token, expires_at})}

        {result, nil} ->
          {result, state}

        :crashed ->
          {{:error, 14, "execution worker failed"}, state}
      end

    state
    |> complete(op_id, result)
    |> retire(vm_id, nil)
    |> dispatch()
  end

  defp handle_task({:lease, vm_id, project_id}, result, state) do
    {result, state} =
      case result do
        {result, {token, expires_at}} -> {result, put_in(state.tokens[project_id], {token, expires_at})}
        {result, nil} -> {result, state}
        :crashed -> {:crashed, state}
      end

    leased(
      case result do
        :claimed -> "claimed"
        :unclaimed -> "unclaimed"
        _ -> "failed"
      end
    )

    case {result, Map.get(state.vms, vm_id)} do
      {:unclaimed, %{state: :leased} = vm} -> dispatch(put_vm(state, %{vm | state: :ready}))
      _ -> state |> retire(vm_id, nil) |> dispatch()
    end
  end

  defp handle_task({:prepare, placeholder}, result, state) do
    %{renewed_at: started_at, memory_gb: memory_gb} = Map.fetch!(state.vms, placeholder)
    state = %{state | vms: Map.delete(state.vms, placeholder)}
    prepared(result, now_ms() - started_at)

    case result do
      {:ok, sandbox} ->
        prepare_ms = round(0.8 * state.prepare_ms + 0.2 * (now_ms() - started_at))

        dispatch(
          put_vm(%{state | prepare_ms: prepare_ms, short_of_room: false}, %{
            id: sandbox.id,
            sandbox: sandbox,
            state: :ready,
            renewed_at: now_ms(),
            memory_gb: memory_gb
          })
        )

      # No node had room. Nothing was created, so this waits for one of the
      # account's placed VMs to free a node, or for the next tick.
      {:error, sandbox, nil} ->
        %{state | blocked_on: :node, short_of_room: true}
        |> put_vm(%{id: sandbox.id, sandbox: sandbox, state: :retiring, renewed_at: now_ms(), memory_gb: memory_gb})
        |> retire(sandbox.id, nil)

      # Unavailable nodes must not turn into a create/delete loop.
      {:error, sandbox, not_before} ->
        %{state | prepare_after: now_ms() + @prepare_backoff_ms}
        |> put_vm(%{id: sandbox.id, sandbox: sandbox, state: :retiring, renewed_at: now_ms(), memory_gb: memory_gb})
        |> retire(sandbox.id, not_before)

      # At the cap: other VMs of the account are still being deleted, or rows
      # this scheduler does not hold charge it. Learning their charge keeps
      # `fits?/2` from starting reserves the database refuses on every deletion.
      {:busy, lapsed} ->
        %{state | blocked_on: :cap, lapsed: lapsed}

      _ ->
        state
    end
  end

  # Any deletion frees an account slot; only a placed VM's frees node room.
  defp handle_task({:destroy, vm_id}, :ok, state) do
    placed = match?(%{sandbox: %{node_name: node}} when is_binary(node), Map.get(state.vms, vm_id))
    blocked_on = if state.blocked_on == :node and not placed, do: :node
    reconcile(%{state | vms: Map.delete(state.vms, vm_id), blocked_on: blocked_on})
  end

  defp handle_task({:destroy, vm_id}, _error, state) do
    Process.send_after(self(), {:destroy, vm_id}, @destroy_retry_ms)
    state
  end

  defp handle_task({:renew, ids, sent_at}, {renewed, lapsed}, state) when is_list(renewed) do
    renewed = MapSet.new(renewed)

    vms =
      Enum.reduce(ids, state.vms, fn id, vms ->
        case Map.get(vms, id) do
          nil -> vms
          vm -> if MapSet.member?(renewed, id), do: Map.put(vms, id, %{vm | renewed_at: sent_at}), else: lost(vms, vm)
        end
      end)

    reconcile(%{state | vms: vms, lapsed: lapsed})
  end

  defp handle_task({:renew, _ids, _sent_at}, _error, state), do: state

  # Sizes from before this process started count as seen now.
  defp handle_task(:sizes_seen, sizes, state) when is_list(sizes) do
    now = now_ms()
    seen = Enum.reduce(sizes, state.sizes_seen, &Map.put_new(&2, &1, now))
    reconcile(%{state | sizes_seen: seen})
  end

  defp handle_task(:sizes_seen, _error, state), do: state

  # The reaper deleted this row: its VM is gone or being deleted. A busy or
  # leased VM's action fails on its own; idle and retiring ones need nothing more.
  defp lost(vms, %{state: state}) when state in [:busy, :leased], do: vms
  defp lost(vms, vm), do: Map.delete(vms, vm.id)

  defp complete(state, id, result) do
    op = Map.fetch!(state.ops, id)

    op =
      case result do
        {:ok, response, cacheable} -> %{op | response: response, cacheable: cacheable}
        {:error, code, message} -> %{op | code: code, message: message}
      end

    now = now_ms()

    :telemetry.execute(
      [:tuist, :remote_execution, :operation],
      %{duration: now - op.queued_mono, queue_time: (op.dispatched_mono || now) - op.queued_mono},
      %{outcome: outcome(op.code)}
    )

    key = {op.project_id, op.hash, op.size}
    inflight = if Map.get(state.inflight, key) == id, do: Map.delete(state.inflight, key), else: state.inflight

    %{state | inflight: inflight}
    |> put_op(%{op | state: :completed, vm: nil, completed_mono: now})
    |> notify(id)
  end

  defp fail_queued(state, code, message) do
    queued = for {id, %{state: :queued}} <- state.ops, do: id
    Enum.reduce(queued, state, &complete(&2, &1, {:error, code, message}))
  end

  defp retire(state, vm_id, not_before) do
    case Map.get(state.vms, vm_id) do
      nil -> state
      vm -> start_destroy(put_vm(state, %{vm | state: :retiring}), vm, not_before)
    end
  end

  defp start_destroy(state, vm, not_before) do
    start_task(state, {:destroy, vm.id}, fn -> VMs.destroy(vm.sandbox, not_before) end)
  end

  # Keeps the VMs that queued work and the warm target need, within the cap.
  # Retiring VMs still hold capacity until their deletion is acknowledged.
  defp reconcile(%{settings: nil} = state) do
    state.vms
    |> Map.values()
    |> Enum.filter(&(&1.state == :ready))
    |> Enum.reduce(state, &retire(&2, &1.id, nil))
  end

  defp reconcile(state) do
    settings = state.settings
    default = Settings.default_memory_gb(settings)
    {warm, state} = warm_target(state, now_ms())
    # Sizes of the queued work, oldest first; lease waiters take default VMs.
    queued = queued_sizes(state) ++ List.duplicate(default, :queue.len(state.lease_waiters))
    demand = Enum.frequencies(queued)
    ready = state.vms |> Map.values() |> Enum.filter(&(&1.state == :ready))
    {stale, ready} = Enum.split_with(ready, &(not matches?(&1.sandbox, settings)))
    # The warm pool is default VMs, plus one of each other recent size while
    # it is held; another size is prepared for queued work.
    sizes = if warm > 0, do: other_sizes(state, default), else: []

    excess =
      spare(ready, demand, fn size ->
        cond do
          size == default -> warm
          size in sizes -> 1
          true -> 0
        end
      end)

    state = Enum.reduce(stale ++ excess, state, &retire(&2, &1.id, nil))

    # Each queued action without a VM of its size on the way, then the warm pool.
    {needed, coming} =
      Enum.flat_map_reduce(queued, coming_sizes(state), fn size, coming ->
        if Map.get(coming, size, 0) > 0, do: {[], Map.update!(coming, size, &(&1 - 1))}, else: {[size], coming}
      end)

    # Default VMs first: a larger size that does not fit holds back the ones after it.
    warming =
      List.duplicate(default, max(warm - Map.get(coming, default, 0), 0)) ++
        Enum.filter(sizes, &(Map.get(coming, &1, 0) == 0))

    state =
      if is_nil(state.blocked_on) and now_ms() >= state.prepare_after,
        do: prepare(state, Enum.map(needed, &{&1, :queued}) ++ Enum.map(warming, &{&1, :warm}), demand),
        else: state

    mark_waits(state)
  end

  # Charges each queued operation's wait since its last mark to what it was
  # waiting on, then records what it waits on now: a VM of its size being
  # prepared (`vm_preparing`), the account's limits (`account_limit`), node
  # room (`node_capacity`), the backoff after unavailable nodes
  # (`prepare_backoff`) or the scheduler's limit on prepares in flight
  # (`prepare_limit`). Time before the first mark is `scheduling`. Oldest operations claim the VMs on the way first.
  # While placements find no node with room, or one waits for a carve-out
  # to grow, a VM on the way is waiting for room, not for its preparation,
  # so it is charged to `node_capacity`.
  # Diagnostics only; nothing schedules by it.
  defp mark_waits(state) do
    now = now_ms()

    blocked = blocked_cause(state, now)

    {ops, _coming} =
      state.queue
      |> :queue.to_list()
      |> Enum.reduce({state.ops, coming_causes(state)}, fn id, {ops, coming} ->
        case Map.get(ops, id) do
          %{state: :queued, memory_gb: size} = op ->
            {cause, coming} =
              case Map.get(coming, size, []) do
                [cause | rest] -> {cause, Map.put(coming, size, rest)}
                [] -> {blocked, coming}
              end

            {Map.put(ops, id, %{charge_wait(op, now) | wait_cause: cause}), coming}

          _ ->
            {ops, coming}
        end
      end)

    request_growth(state.account_id, ops)
    %{state | ops: ops}
  end

  # Operations the account's limits have held back for 15 seconds ask for
  # them to grow (`Limits.request/2`), with what they need. Below that, a VM
  # freeing within a boot would admit them anyway.
  defp request_growth(account_id, ops) do
    held =
      for {_id, %{state: :queued, wait_cause: :account_limit, memory_gb: size} = op} <- ops,
          Map.get(op.waits, :account_limit, 0) >= @limit_growth_after_ms,
          do: Settings.shape(size)

    if held != [] do
      Limits.request(account_id, %{
        vcpus: Enum.sum_by(held, & &1.vcpus),
        memory_gb: div(Enum.sum_by(held, & &1.memory_mb), 1024)
      })
    end
  end

  # What a queued operation without a VM on the way waits on.
  defp blocked_cause(state, now) do
    cond do
      state.blocked_on == :node -> :node_capacity
      state.blocked_on == :cap -> :account_limit
      now < state.prepare_after -> :prepare_backoff
      preparing(state) >= prepare_slots(state) -> limit_cause(state)
      true -> :account_limit
    end
  end

  defp limit_cause(%{short_of_room: true}), do: :node_capacity
  defp limit_cause(_state), do: :prepare_limit

  defp charge_wait(op, now),
    do: %{op | waits: Map.update(op.waits, op.wait_cause, now - op.wait_mark, &(&1 + now - op.wait_mark)), wait_mark: now}

  # Prepares VMs of the wanted sizes in order while the account's limits hold
  # them. A size that does not fit waits for capacity instead of letting later,
  # smaller ones take it. For queued work, ready VMs no queued action needs,
  # warm ones included, make room. Past `@max_preparing` in flight the rest
  # wait for one to finish.
  defp prepare(state, [], _demand), do: state

  defp prepare(state, [{size, reason} | wanted], demand) do
    cond do
      preparing(state) >= prepare_slots(state) ->
        state

      fits?(state, size) ->
        state |> start_prepare(size) |> prepare(wanted, demand)

      reason == :queued ->
        state.vms
        |> Map.values()
        |> Enum.filter(&(&1.state == :ready))
        |> spare(demand, fn _size -> 0 end)
        |> Enum.reduce(state, &retire(&2, &1.id, nil))

      true ->
        state
    end
  end

  # Ready VMs beyond what the queued actions of their size need and `keep`.
  defp spare(ready, demand, keep) do
    ready
    |> Enum.group_by(& &1.memory_gb)
    |> Enum.flat_map(fn {size, vms} ->
      Enum.drop(Enum.sort_by(vms, & &1.renewed_at, :desc), Map.get(demand, size, 0) + keep.(size))
    end)
  end

  defp queued_sizes(state) do
    for id <- :queue.to_list(state.queue), %{state: :queued, memory_gb: size} <- [Map.get(state.ops, id)], do: size
  end

  # Size => what each VM of that size on the way waits on, those only being
  # prepared first so the oldest operations claim them.
  defp coming_causes(state) do
    state.vms
    |> Map.values()
    |> Enum.filter(&(&1.state in [:reserving, :ready]))
    |> Enum.map(fn vm ->
      {vm.memory_gb, if(state.short_of_room or Map.get(vm, :growing, false), do: :node_capacity, else: :vm_preparing)}
    end)
    |> Enum.sort_by(fn {_size, cause} -> cause == :node_capacity end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # After a placement found no node with room, every VM deletion and tick
  # retried up to `@max_preparing` placements, and most found none again:
  # on 2026-12-03 a cold Kura benchmark logged 2,250 such prepares against
  # 2,352 placed, and actions waited 4,721 s for the slots they held. Until
  # one placement succeeds, one is tried at a time.
  defp prepare_slots(%{short_of_room: true}), do: 1
  defp prepare_slots(_state), do: @max_preparing

  defp preparing(state), do: Enum.count(Map.values(state.vms), &(&1.state == :reserving))

  defp coming_sizes(state) do
    state.vms
    |> Map.values()
    |> Enum.filter(&(&1.state in [:reserving, :ready]))
    |> Enum.frequencies_by(& &1.memory_gb)
  end

  # What `VMs.reserve/3` charges: every VM the scheduler holds, at its shape,
  # until its deletion is acknowledged, plus the rows with a lapsed lease. A
  # busy bursting VM's action guarantee (`guarantee/3`) does not change what
  # its row charges, so it does not count here: below the shape, reserves
  # the database refuses would be started on every deletion (2026-12-02:
  # 39,629 refusals in a 4-build burst).
  defp fits?(state, size) do
    {cpu_milli, memory_mb} =
      Enum.reduce(Map.values(state.vms), state.lapsed, fn vm, {cpu_milli, memory_mb} ->
        shape = Settings.shape(vm.memory_gb)
        {cpu_milli + shape.vcpus * 1000, memory_mb + shape.memory_mb}
      end)

    shape = Settings.shape(size)

    cpu_milli + shape.vcpus * 1000 <= state.settings.vcpus * 1000 and
      memory_mb + shape.memory_mb <= state.settings.memory_gb * 1024
  end

  # Ready VMs for each action to find one: the actions that arrived within one
  # preparation time, which is how many VMs are consumed while a replacement is
  # prepared (Little's law), plus one. A build's peak is held across the gap
  # before the next build, then falls back to the current demand.
  # At most `@max_warm_vms` stay warm per account: idle VMs hold memory on
  # hosts that runner jobs share.
  defp warm_target(state, now) do
    arrivals = drop_old_arrivals(state.arrivals, now - state.prepare_ms)
    count = :queue.len(arrivals)
    demand = if count > 0, do: count + 1, else: 0

    {peak, peak_at} =
      if demand >= state.warm_peak or now - state.warm_peak_at > @warm_hold_ms,
        do: {demand, now},
        else: {state.warm_peak, state.warm_peak_at}

    {min(peak, min(@max_warm_vms, state.settings.max_concurrency)),
     %{state | arrivals: arrivals, warm_peak: peak, warm_peak_at: peak_at}}
  end

  defp other_sizes(state, default) do
    since = now_ms() - @size_memory_ms

    for {size, at} <- Enum.sort(state.sizes_seen),
        size != default and at >= since and size in Settings.memory_sizes_gb() and Settings.fits?(state.settings, size),
        do: size
  end

  defp drop_old_arrivals(arrivals, since) do
    case :queue.peek(arrivals) do
      {:value, at} when at < since -> drop_old_arrivals(:queue.drop(arrivals), since)
      _ -> arrivals
    end
  end

  defp matches?(sandbox, settings), do: sandbox.template_tag == settings.image_tag

  defp start_prepare(state, memory_gb) do
    placeholder = make_ref()
    settings = state.settings
    account_id = state.account_id
    scheduler = self()

    state
    |> put_vm(%{id: placeholder, sandbox: nil, state: :reserving, renewed_at: now_ms(), memory_gb: memory_gb})
    |> start_task({:prepare, placeholder}, fn ->
      case VMs.reserve(account_id, settings, memory_gb) do
        {:ok, sandbox} -> VMs.prepare(sandbox, settings, fn -> send(scheduler, {:growing, placeholder}) end)
        {:error, :busy} -> {:busy, VMs.lapsed_charge(account_id)}
      end
    end)
  end

  defp start_task(state, key, fun) do
    task = Task.Supervisor.async_nolink(@tasks, fun)
    %{state | tasks: Map.put(state.tasks, task.ref, key)}
  end

  defp idle?(state, now) do
    state.ops == %{} and state.vms == %{} and state.tasks == %{} and now - state.active_at > @idle_stop_ms
  end

  # Actions without an invocation cannot be told apart from a running build's,
  # so they are never refused.
  defp new_build_refused?(_state, nil), do: false

  defp new_build_refused?(state, invocation_id),
    do: System.system_time(:millisecond) < state.fleet_full_until and not Map.has_key?(state.invocations, invocation_id)

  defp remember_invocation(invocations, nil, _now), do: invocations
  defp remember_invocation(invocations, invocation_id, now), do: Map.put(invocations, invocation_id, now)

  # Waits on node room only: the account's own limits and its preparations
  # say nothing about the fleet.
  defp report_fleet_full(state, now) do
    full =
      Enum.any?(state.ops, fn {_id, op} ->
        op.state == :queued and Map.get(op.waits, :node_capacity, 0) >= @fleet_full_after_ms
      end)

    if full and (is_nil(state.fleet_reported_at) or now - state.fleet_reported_at >= @fleet_report_ms) do
      until = System.system_time(:millisecond) + @fleet_full_hold_ms
      Phoenix.PubSub.broadcast(Tuist.PubSub, VMs.room_topic(), {:remote_execution_fleet_full, until})
      %{state | fleet_reported_at: now}
    else
      state
    end
  end

  # Telemetry carries no account or project: the outcome sets are fixed.
  defp submitted(outcome),
    do: :telemetry.execute([:tuist, :remote_execution, :submission], %{count: 1}, %{outcome: outcome})

  defp leased(outcome), do: :telemetry.execute([:tuist, :remote_execution, :lease], %{count: 1}, %{outcome: outcome})

  defp prepared(result, duration) do
    outcome =
      case result do
        {:ok, _sandbox} -> "ok"
        {:error, _sandbox, nil} -> "no_node"
        {:error, _sandbox, _not_before} -> "unavailable"
        {:busy, _lapsed} -> "at_capacity"
        _ -> "failed"
      end

    :telemetry.execute([:tuist, :remote_execution, :prepare], %{duration: duration}, %{outcome: outcome})
  end

  defp outcome(0), do: "ok"
  defp outcome(9), do: "failed_precondition"
  defp outcome(13), do: "internal"
  defp outcome(14), do: "unavailable"
  defp outcome(_code), do: "other"

  # `tuist bazel setup` gives every client `--jobs` of twice max_concurrency, so
  # the queue holds about eight cold clients at once, such as a CI pipeline's
  # parallel Bazel jobs. Queued operations past max_concurrency hold no inputs.
  defp queue_limit(settings), do: min(settings.max_concurrency * 16, 2048)
  defp put_op(state, op), do: %{state | ops: Map.put(state.ops, op.id, op)}
  defp put_vm(state, vm), do: %{state | vms: Map.put(state.vms, vm.id, vm)}
  defp now_ms, do: System.monotonic_time(:millisecond)
end
