defmodule Tuist.RemoteExecution.MacosScheduler do
  @moduledoc """
  An account's macOS execution scheduler: one process per account in the
  cluster, beside its Linux `Tuist.RemoteExecution.Scheduler`, registered
  under a `:global` name and started by the first macOS action.

  A Mac runs at most two macOS VMs and takes tens of seconds to boot one, so
  a macOS execution VM is not single-use. It belongs to one project and one
  Xcode, runs up to three actions at a time by default
  (`Environment.remote_execution_macos_slots/0`; an 8 GB action takes two of its
  slots), and stays warm between builds: it retires when it has been idle
  for `Environment.remote_execution_macos_idle_seconds/0` (ten minutes by
  default), or for 15 seconds once CI has reserved its Mac, after an hour,
  after 1,000 actions, or as soon as its executor asks to be drained.
  Each action runs as its own user inside the VM
  (`infra/sandbox-image/remote-execution-macos.md`).

  Each VM is a `sandboxes` row with `purpose: :remote_execution`, so it
  charges the account's remote execution limits once, beside its Linux VMs
  (`VMs.reserve_macos/4`), and takes a slot of a Mac's grant
  (`Tuist.Sandboxes.MacosCapacity`), which CI negotiates. Its lease is
  renewed and reaped like a Linux VM's.

  Operations live only in this process, as the Linux scheduler's do: Bazel
  executes them again when the process is lost.
  """
  use GenServer, restart: :temporary

  alias Tuist.Environment
  alias Tuist.RemoteExecution
  alias Tuist.RemoteExecution.VMs
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Xcode

  require Logger

  @supervisor Tuist.RemoteExecution.Schedulers
  @tasks Tuist.RemoteExecution.Tasks
  @slot_memory_gb 4
  # An idle VM gives its Mac back this soon once CI has reserved the host.
  # How long a VM must be idle before CI or another of the account's projects
  # gets its room.
  @yield_ms 15_000
  @max_age_ms 3_600_000
  @max_actions 1_000
  # Enough to widen within a build: a VM boots in about 20 s, so two at a time
  # took 90 s to reach eleven (2026-12-23). Each takes a host CI left free.
  @max_preparing 6
  @tick_ms 5_000
  @renew_ms 20_000
  @queue_timeout_ms 900_000
  @retain_completed_ms 60_000
  @idle_stop_ms 600_000
  @prepare_backoff_ms 15_000
  @destroy_retry_ms 10_000
  @token_min_remaining_seconds 780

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
    with {:ok, pid} <- ensure_started(account_id), do: call(pid, {:submit, attrs, wait_ms}, wait_ms)
  end

  def await(account_id, project_id, id, after_state, wait_ms) do
    case whereis(account_id) do
      nil -> {:error, :not_found}
      pid -> call(pid, {:await, project_id, id, after_state, wait_ms}, wait_ms)
    end
  end

  def activity(account_id, project_id) do
    case whereis(account_id) do
      nil -> {:ok, []}
      pid -> call(pid, {:activity, project_id}, 0)
    end
  end

  defp ensure_started(account_id) do
    case whereis(account_id) do
      nil ->
        case DynamicSupervisor.start_child(@supervisor, {__MODULE__, account_id: account_id}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          _ -> {:error, :unavailable}
        end

      pid ->
        {:ok, pid}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  defp call(pid, message, wait_ms) do
    GenServer.call(pid, message, wait_ms + 5_000)
  catch
    :exit, _ -> {:error, :unavailable}
  end

  @impl GenServer
  def init(opts) do
    account_id = Keyword.fetch!(opts, :account_id)

    case RemoteExecution.available_settings(account_id, :darwin) do
      {:ok, settings} ->
        Process.flag(:trap_exit, true)
        Process.send_after(self(), :tick, @tick_ms)
        Process.send_after(self(), :renew, @renew_ms)

        {:ok,
         %{
           account_id: account_id,
           settings: settings,
           ops: %{},
           queue: [],
           inflight: %{},
           vms: %{},
           tasks: %{},
           tokens: %{},
           prepare_after: now_ms(),
           active_at: now_ms()
         }}

      _ ->
        :ignore
    end
  end

  @impl GenServer
  def handle_call({:submit, attrs, wait_ms}, from, state) do
    state = %{state | active_at: now_ms()}
    key = {attrs.project_id, attrs.hash, attrs.size}

    case not attrs.skip_cache and Map.get(state.inflight, key) do
      id when is_binary(id) ->
        wait_for(state, id, from, :done, wait_ms)

      _ ->
        op = new_operation(attrs, state.settings)

        state =
          case refusal(attrs, state.settings) do
            nil ->
              inflight = if attrs.skip_cache, do: state.inflight, else: Map.put(state.inflight, key, op.id)
              dispatch(%{state | ops: Map.put(state.ops, op.id, op), queue: state.queue ++ [op.id], inflight: inflight})

            message ->
              state |> put_op(op) |> complete(op.id, {:error, 9, message})
          end

        wait_for(state, op.id, from, :done, wait_ms)
    end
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
          memory_gb: op.slots * @slot_memory_gb,
          since: DateTime.from_unix!(wall_now - (now - mono), :millisecond)
        }
      end

    {:reply, {:ok, actions}, state}
  end

  @impl GenServer
  def handle_info({ref, result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])

    case Map.pop(state.tasks, ref) do
      {nil, _tasks} -> {:noreply, state}
      {key, tasks} -> {:noreply, handle_task(key, result, %{state | tasks: tasks})}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.tasks, ref) do
      {nil, _tasks} -> {:noreply, state}
      {key, tasks} -> {:noreply, handle_task(key, :crashed, %{state | tasks: tasks})}
    end
  end

  # A preparing VM's row exists from here on, so its lease is renewed while
  # the Mac boots it.
  def handle_info({:reserved, placeholder, sandbox}, state) do
    case Map.get(state.vms, placeholder) do
      nil -> {:noreply, state}
      vm -> {:noreply, put_vm(state, %{vm | sandbox: sandbox})}
    end
  end

  def handle_info({:waiter_timeout, id, timer}, state) do
    case Map.get(state.ops, id) do
      nil ->
        {:noreply, state}

      op ->
        {expired, waiting} = Enum.split_with(op.waiters, fn {_from, _mode, t} -> t == timer end)
        Enum.each(expired, fn {from, _mode, _timer} -> GenServer.reply(from, {:ok, view(op)}) end)
        {:noreply, put_op(state, %{op | waiters: waiting})}
    end
  end

  def handle_info({:destroy, vm_id}, state), do: {:noreply, destroy(state, vm_id)}

  def handle_info(:renew, state) do
    Process.send_after(self(), :renew, @renew_ms)
    ids = for {_id, %{sandbox: %{id: id}}} <- state.vms, do: id
    {:noreply, if(ids == [], do: state, else: start_task(state, {:renew, ids}, fn -> VMs.renew(ids) end))}
  end

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick_ms)
    now = now_ms()

    state =
      state
      |> expire_queued(now)
      |> forget_completed(now)
      |> retire_idle(now)
      |> dispatch()

    if state.ops == %{} and state.vms == %{} and state.tasks == %{} and now - state.active_at > @idle_stop_ms,
      do: {:stop, :normal, state},
      else: {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Stopping hands the VMs to the reaper; Bazel retries the running actions.
  @impl GenServer
  def terminate(_reason, state) do
    VMs.expire(for {_id, %{sandbox: %{id: id}}} <- state.vms, do: id)
  end

  defp new_operation(attrs, settings) do
    Map.merge(attrs, %{
      id: Ecto.UUID.generate(),
      state: :queued,
      slots: slots(attrs.memory_gb),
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
      message: nil
    })
  end

  defp slots(memory_gb) when memory_gb <= @slot_memory_gb, do: 1
  defp slots(memory_gb), do: div(memory_gb + @slot_memory_gb - 1, @slot_memory_gb)

  defp refusal(%{template: {:error, message}}, _settings), do: message

  defp refusal(%{memory_gb: memory_gb}, _settings) when memory_gb > 2 * @slot_memory_gb,
    do: "macOS actions run with at most #{2 * @slot_memory_gb} GB; lower tuist-memory-gb"

  defp refusal(_attrs, %{vcpus: vcpus, memory_gb: memory_gb}) when vcpus < 8 or memory_gb < 16,
    do: "the account's remote execution limits are below one macOS VM's 8 vCPUs and 16 GB"

  defp refusal(_attrs, _settings), do: nil

  # Queued operations take a free slot in a ready VM of their project and
  # Xcode, oldest first; then VMs are prepared for what still waits.
  defp dispatch(state) do
    {state, waiting} =
      Enum.reduce(state.queue, {state, []}, fn id, {state, waiting} ->
        case Map.get(state.ops, id) do
          %{state: :queued} = op ->
            case free_vm(state, op) do
              nil -> {state, [id | waiting]}
              vm -> {start_run(state, op, vm), waiting}
            end

          _ ->
            {state, waiting}
        end
      end)

    prepare(%{state | queue: Enum.reverse(waiting)})
  end

  defp free_vm(state, op) do
    state.vms
    |> Map.values()
    |> Enum.filter(&(&1.state == :ready and &1.key == vm_key(op) and &1.busy + op.slots <= vm_slots()))
    # The busiest VM first, so the others go idle and retire.
    |> Enum.max_by(& &1.busy, fn -> nil end)
  end

  defp vm_key(op), do: {op.project_id, op.template}

  defp vm_slots, do: Environment.remote_execution_macos_slots()

  # One VM is prepared per VM's worth of waiting slots of a key, less those its
  # preparing VMs will bring, a few at a time.
  defp prepare(state) do
    preparing = Enum.count(state.vms, fn {_id, vm} -> vm.state == :creating end)

    wanted =
      state.queue
      |> Enum.map(&Map.fetch!(state.ops, &1))
      |> Enum.group_by(&vm_key/1)
      |> Enum.flat_map(fn {key, ops} ->
        coming = Enum.count(state.vms, fn {_id, vm} -> vm.key == key and vm.state == :creating end)
        slots = vm_slots()
        missing = div(Enum.sum_by(ops, & &1.slots) + slots - 1, slots) - coming
        List.duplicate(hd(ops), max(missing, 0))
      end)
      |> Enum.take(max(@max_preparing - preparing, 0))

    if wanted == [] or now_ms() < state.prepare_after,
      do: state,
      else: Enum.reduce(wanted, state, &start_prepare(&2, &1))
  end

  defp start_prepare(state, op) do
    placeholder = "preparing-" <> Ecto.UUID.generate()
    parent = self()
    %{account_id: account_id, settings: settings} = state

    state
    |> put_vm(%{id: placeholder, key: vm_key(op), sandbox: nil, state: :creating, busy: 0, actions: 0, slot_ms: 0})
    |> start_task({:prepare, placeholder}, fn ->
      case VMs.reserve_macos(account_id, settings, op.template, op.vm_xcode) do
        {:ok, sandbox} ->
          send(parent, {:reserved, placeholder, sandbox})
          VMs.prepare_macos(sandbox)

        {:error, :busy} ->
          :busy
      end
    end)
  end

  defp start_run(state, op, vm) do
    request = %{
      endpoint: op.cas_endpoint,
      account: op.account_name,
      instance: op.project_name,
      hash: op.hash,
      size: op.size,
      image: vm.sandbox.template,
      memory_gb: op.slots * @slot_memory_gb,
      xcode_version: op.xcode_version,
      invocation_id: op.invocation_id
    }

    request = if op.inputs, do: Map.put(request, :inputs, op.inputs), else: request
    token = cached_token(state, op.project_id)
    now = now_ms()

    state
    |> put_op(%{op | state: :executing, vm: vm.id, inputs: nil, dispatched_mono: now})
    |> put_vm(%{vm | busy: vm.busy + op.slots, actions: vm.actions + 1})
    |> start_task({:run, op.id, vm.id}, fn -> VMs.execute(vm.sandbox, request, op.project_id, token) end)
    |> notify(op.id)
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

    op = Map.fetch!(state.ops, op_id)
    {vm, result} = finish_run(Map.fetch!(state.vms, vm_id), op, result)

    state
    |> complete(op_id, result)
    |> put_vm(vm)
    |> retire_drained(vm)
    |> dispatch()
  end

  defp handle_task({:prepare, placeholder}, result, state) do
    {%{key: {project_id, _template} = key}, vms} = Map.pop(state.vms, placeholder)
    state = %{state | vms: vms}

    case result do
      {:ok, sandbox} ->
        now = now_ms()

        Logger.info("remote execution: macOS VM ready",
          account_id: state.account_id,
          project_id: project_id,
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          template: sandbox.template
        )

        dispatch(
          put_vm(state, %{
            id: sandbox.id,
            key: key,
            sandbox: sandbox,
            state: :ready,
            busy: 0,
            actions: 0,
            slot_ms: 0,
            started_mono: now,
            idle_since: now
          })
        )

      # No Mac took it, or the host failed it: the row is deleted, and the
      # next preparation waits a little so a full fleet is not retried in a loop.
      {:error, sandbox} ->
        Logger.info("remote execution: no Mac prepared a macOS VM", account_id: state.account_id, sandbox_id: sandbox.id)

        %{state | prepare_after: now_ms() + @prepare_backoff_ms}
        |> put_vm(%{id: sandbox.id, key: key, sandbox: sandbox, state: :retiring, busy: 0, actions: 0, slot_ms: 0})
        |> destroy(sandbox.id)
        |> yield_idle()

      # At the account's limits: the queue waits for one of its VMs to retire.
      _busy_or_crashed ->
        yield_idle(%{state | prepare_after: now_ms() + @prepare_backoff_ms})
    end
  end

  # A VM that ran leaves room for the next one, so nothing waits out the
  # backoff. The row of a failed preparation leaves none.
  defp handle_task({:destroy, vm_id}, :ok, state) do
    {vm, vms} = Map.pop(state.vms, vm_id)
    state = %{state | vms: vms}
    dispatch(if is_map_key(vm || %{}, :started_mono), do: %{state | prepare_after: now_ms()}, else: state)
  end

  defp handle_task({:destroy, vm_id}, _error, state) do
    Process.send_after(self(), {:destroy, vm_id}, @destroy_retry_ms)
    state
  end

  # A row the reaper deleted has lost its VM: idle VMs are forgotten, and a
  # busy one is retired once its actions end.
  defp handle_task({:renew, ids}, renewed, state) when is_list(renewed) do
    renewed = MapSet.new(renewed)

    Enum.reduce(ids, state, fn id, state ->
      case Map.get(state.vms, id) do
        %{busy: 0} = vm -> if MapSet.member?(renewed, id), do: state, else: %{state | vms: Map.delete(state.vms, vm.id)}
        %{} = vm -> if MapSet.member?(renewed, id), do: state, else: put_vm(state, draining(vm))
        nil -> state
      end
    end)
  end

  defp handle_task({:renew, _ids}, _error, state), do: state

  # Frees the slots an action held and decides whether its VM takes more.
  # An executor that failed, or could not verify its cleanup, may have left
  # something behind in a VM other actions share: no action runs there again.
  defp finish_run(vm, op, result) do
    slot_ms = vm.slot_ms + op.slots * (now_ms() - op.dispatched_mono)
    vm = %{vm | busy: vm.busy - op.slots, slot_ms: slot_ms, idle_since: now_ms()}

    {vm, result} =
      case result do
        {:ok, response, cacheable, :drain} -> {%{vm | state: :draining}, {:ok, response, cacheable}}
        {:error, code, _message} when code in [13, 14] -> {%{vm | state: :draining}, result}
        _ -> {vm, result}
      end

    if vm.actions >= @max_actions or now_ms() - vm.started_mono >= @max_age_ms,
      do: {draining(vm), result},
      else: {vm, result}
  end

  defp draining(%{state: :ready} = vm), do: %{vm | state: :draining}
  defp draining(vm), do: vm

  defp retire_drained(state, %{state: :draining, busy: 0} = vm), do: retire(state, vm, :drained)
  defp retire_drained(state, _vm), do: state

  # Ready VMs idle past the retention, with nothing queued for them, retire.
  # The retention keeps a project's VMs warm between builds, so a build
  # rarely waits for a boot or for a retired VM's room on the Mac; CI, which
  # shares the Macs, gets an idle VM's host back within seconds.
  defp retire_idle(state, now) do
    waiting = waiting_keys(state)
    retention_ms = Environment.remote_execution_macos_idle_seconds() * 1000

    Enum.reduce(Map.values(state.vms), state, fn vm, state ->
      case idle_retirement(vm, waiting, now, retention_ms) do
        nil -> state
        reason -> retire(state, vm, reason)
      end
    end)
  end

  defp idle_retirement(%{state: :ready, busy: 0} = vm, waiting, now, retention_ms) do
    idle_ms = now - vm.idle_since

    cond do
      now - vm.started_mono >= @max_age_ms -> :max_age
      MapSet.member?(waiting, vm.key) -> nil
      idle_ms >= retention_ms -> :idle
      idle_ms >= @yield_ms and MacosCapacity.ci_reserved?(vm.sandbox.node_name) -> :ci
      true -> nil
    end
  end

  defp idle_retirement(_vm, _waiting, _now, _retention_ms), do: nil

  # No VM could be prepared, at the account's limits or on a full fleet, so
  # the VM nothing waits for that has been idle longest gives up its room.
  # Without this a project waits out the retention of another one's VMs.
  defp yield_idle(%{queue: []} = state), do: state

  defp yield_idle(%{queue: [next | _]} = state) do
    waiting = waiting_keys(state)
    idle_ms = min(Environment.remote_execution_macos_idle_seconds() * 1000, @yield_ms)
    now = now_ms()

    state.vms
    |> Map.values()
    |> Enum.filter(
      &(&1.state == :ready and &1.busy == 0 and now - &1.idle_since >= idle_ms and not MapSet.member?(waiting, &1.key))
    )
    |> Enum.min_by(& &1.idle_since, fn -> nil end)
    |> case do
      nil -> state
      vm -> retire(state, vm, :yielded, Map.fetch!(state.ops, next).project_id)
    end
  end

  defp waiting_keys(state), do: MapSet.new(state.queue, &vm_key(Map.fetch!(state.ops, &1)))

  # The VM's time, for pricing: how long it lived and how many slot-seconds
  # its actions held.
  defp retire(state, %{key: {project_id, template}} = vm, reason, waiting_project_id \\ nil) do
    Logger.info("remote execution: macOS VM usage",
      account_id: state.account_id,
      project_id: project_id,
      template: template,
      reason: reason,
      waiting_project_id: waiting_project_id,
      sandbox_id: vm.sandbox.id,
      node: vm.sandbox.node_name,
      lifetime_ms: now_ms() - vm.started_mono,
      actions: vm.actions,
      slot_ms: vm.slot_ms,
      slots: vm_slots(),
      drained: vm.state == :draining
    )

    state |> put_vm(%{vm | state: :retiring}) |> destroy(vm.id)
  end

  defp destroy(state, vm_id) do
    case Map.get(state.vms, vm_id) do
      %{sandbox: sandbox} -> start_task(state, {:destroy, vm_id}, fn -> VMs.destroy(sandbox) end)
      nil -> state
    end
  end

  defp expire_queued(state, now) do
    Enum.reduce(state.queue, state, fn id, state ->
      case Map.get(state.ops, id) do
        %{state: :queued, queued_mono: queued} when now - queued >= @queue_timeout_ms ->
          complete(state, id, {:error, 14, "no macOS execution capacity became available"})

        _ ->
          state
      end
    end)
  end

  defp forget_completed(state, now) do
    ops =
      Map.reject(state.ops, fn {_id, op} -> op.state == :completed and now - op.completed_mono >= @retain_completed_ms end)

    %{state | ops: ops}
  end

  defp complete(state, id, result) do
    op = Map.fetch!(state.ops, id)

    op =
      case result do
        {:ok, response, cacheable} -> %{op | response: response, cacheable: cacheable}
        {:error, code, message} -> %{op | code: code, message: message}
      end

    key = {op.project_id, op.hash, op.size}
    inflight = if Map.get(state.inflight, key) == id, do: Map.delete(state.inflight, key), else: state.inflight

    %{state | inflight: inflight}
    |> put_op(%{op | state: :completed, completed_mono: now_ms(), inputs: nil})
    |> notify(id)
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

  # The same operation view as the Linux scheduler's, which the gateway reads.
  defp view(op) do
    base = %{
      id: op.id,
      state: Atom.to_string(op.state),
      done: op.state == :completed,
      queued_at_unix_us: op.queued_at_unix_us,
      queue_waits_ms: %{},
      response: op.response,
      code: op.code,
      message: op.message
    }

    base = if op.vm, do: Map.put(base, :sandbox_id, op.vm), else: base

    if op.cacheable,
      do: Map.merge(base, %{cacheable: true, action_hash: op.hash, action_size: op.size, cas_endpoint: op.cas_endpoint}),
      else: base
  end

  defp start_task(state, key, fun) do
    task = Task.Supervisor.async_nolink(@tasks, fun)
    %{state | tasks: Map.put(state.tasks, task.ref, key)}
  end

  defp put_op(state, op), do: %{state | ops: Map.put(state.ops, op.id, op)}
  defp put_vm(state, vm), do: %{state | vms: Map.put(state.vms, vm.id, vm)}
  defp now_ms, do: System.monotonic_time(:millisecond)

  @doc """
  The template a macOS action of `xcode_version` (nil for the default Xcode)
  boots, and the Xcode its host selects, as `{template, xcode}`, or
  `{{:error, message}, nil}` when the fleet does not serve it.
  """
  def template(xcode_version) do
    with :ok <- Xcode.served(xcode_version),
         {:ok, template} <- Xcode.template_for(nil, Xcode.template(xcode_version), nil) do
      {template, Xcode.version(template)}
    else
      _ ->
        served = Enum.join(Xcode.versions(), ", ")
        {{:error, "Xcode #{xcode_version} is not available for remote execution; available: #{served}"}, nil}
    end
  end
end
