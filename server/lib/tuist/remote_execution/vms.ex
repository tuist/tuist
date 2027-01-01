defmodule Tuist.RemoteExecution.VMs do
  @moduledoc """
  Single-use execution VMs and the account concurrency cap. A `sandboxes` row
  exists before its VM is created and is deleted only after the node
  acknowledges deletion, so creating, idle, busy and uncertain VMs all charge
  the account's vCPU and memory limits across every scheduler and replica.

  The owning scheduler renews its rows' leases in batches. A row whose lease
  lapsed belongs to a lost scheduler; `reap/0` deletes its VM. None of these
  functions run per action except `execute/4` and `lease/4`, which only talk to the node.
  """
  import Ecto.Query

  alias Tuist.Cache
  alias Tuist.Kubernetes.Client, as: KubernetesClient
  alias Tuist.Projects
  alias Tuist.RemoteExecution.Settings
  alias Tuist.RemoteExecution.Usage
  alias Tuist.Repo
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @lease_seconds 60
  # The node refuses a create after its deadline. A reserved row's first lease
  # outlives that deadline, so reaping can never race a create still in flight.
  @create_deadline_seconds 120
  @reserved_lease_seconds 190
  @skew_seconds 5
  @node_timeout_ms 130_000
  @exec_timeout_ms 780_000
  @max_stdout_bytes 262_144
  @max_response_bytes 131_072
  @token_ttl_seconds 1800
  # A lease the gateway does not use returns its VM to the pool after this.
  @claim_timeout_ms 30_000

  def lease_seconds, do: @lease_seconds

  def reserve(account_id, %Settings{} = settings, memory_gb \\ Settings.default_memory_gb()) do
    shape = Settings.shape(memory_gb)

    step(:reserve, fn ->
      Repo.transaction(fn ->
        charge(account_id, settings, shape.vcpus, shape.memory_mb)

        %Sandbox{}
        |> Sandbox.create_changeset(%{
          account_id: account_id,
          purpose: :remote_execution,
          template: "bazel",
          vcpus: shape.vcpus,
          memory_mb: shape.memory_mb,
          workspace_gb: Settings.vm_workspace_gb()
        })
        |> Ecto.Changeset.change(
          template_tag: settings.image_tag,
          execution_lease_expires_at: DateTime.add(now(), @reserved_lease_seconds, :second)
        )
        |> burst(settings, memory_gb, shape)
        |> Repo.insert!()
      end)
    end)
  end

  # Under the account's lock, rolls back with `:busy` unless the account's
  # limits hold another VM of `vcpus` and `memory_mb` beside its Linux and
  # macOS execution VMs.
  defp charge(account_id, settings, vcpus, memory_mb) do
    step(:account_lock, fn -> lock_account(account_id) end)

    %{cpu_milli: cpu_milli, memory_mb: used_mb} =
      Repo.one(
        from(s in Sandbox,
          where: s.account_id == ^account_id and s.purpose == :remote_execution,
          select: %{
            # A bursting VM charges the guarantee it was reserved with, not
            # the vCPUs it boots with.
            cpu_milli: coalesce(sum(coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000)), 0),
            memory_mb: coalesce(sum(s.memory_mb), 0)
          }
        )
      )

    if cpu_milli + vcpus * 1000 > settings.vcpus * 1000 or used_mb + memory_mb > settings.memory_gb * 1024,
      do: Repo.rollback(:busy)
  end

  @macos_vcpus 8
  @macos_memory_mb 16_384
  @macos_workspace_gb 60
  @macos_create_timeout_ms 300_000
  @macos_executor "/usr/local/libexec/tuist-sandbox/sbx-executor"

  @doc """
  Reserves a macOS execution VM (`Tuist.RemoteExecution.MacosScheduler`) of
  `template` against the account's limits, once for the whole VM however
  many actions it runs. `xcode_version` is the Xcode its host selects.
  """
  def reserve_macos(account_id, %Settings{} = settings, template, xcode_version) do
    Repo.transaction(fn ->
      charge(account_id, settings, @macos_vcpus, @macos_memory_mb)

      %Sandbox{}
      |> Sandbox.create_changeset(%{
        account_id: account_id,
        platform: :darwin,
        purpose: :remote_execution,
        template: template,
        vcpus: @macos_vcpus,
        memory_mb: @macos_memory_mb,
        workspace_gb: @macos_workspace_gb
      })
      |> Ecto.Changeset.change(
        xcode_version: xcode_version,
        execution_lease_expires_at: DateTime.add(now(), @reserved_lease_seconds, :second)
      )
      |> Repo.insert!()
    end)
  end

  @doc """
  Places and boots a reserved macOS VM on a Mac whose grant has room
  (`Tuist.Sandboxes.MacosCapacity`), then holds it there: an execution VM
  is never paused between its actions.
  """
  def prepare_macos(%Sandbox{} = sandbox) do
    with {:ok, node} <- MacosCapacity.place(sandbox),
         # Placement recorded the host's incarnation, which every command to it names.
         node_uid = Repo.one(from(s in Sandbox, where: s.id == ^sandbox.id, select: s.node_uid)),
         sandbox = %{sandbox | node_name: node, node_uid: node_uid},
         {:ok, _} <-
           Nodes.call(node, "create", host_args(sandbox, macos_create_args(sandbox)), timeout: @macos_create_timeout_ms),
         {:ok, _} <-
           Nodes.call(
             node,
             "hold_residency",
             host_args(sandbox, %{
               sandbox_id: sandbox.id,
               work_id: "remote-execution",
               issued_at_ms: System.system_time(:millisecond)
             }),
             timeout: 30_000
           ) do
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [state: :running])
      {:ok, %{sandbox | state: :running}}
    else
      _ -> {:error, Repo.reload(sandbox) || sandbox}
    end
  end

  defp macos_create_args(sandbox) do
    args = %{
      sandbox_id: sandbox.id,
      template: sandbox.template,
      vcpus: sandbox.vcpus,
      memory_mb: sandbox.memory_mb,
      workspace_gb: sandbox.workspace_gb,
      hostname: "rbe-" <> String.slice(sandbox.id, 0, 8),
      cpu_guarantee_milli: Sandbox.guaranteed_cpu_milli(sandbox)
    }

    if sandbox.xcode_version, do: Map.put(args, :xcode_version, sandbox.xcode_version), else: args
  end

  # A Mac runs only commands naming its current incarnation (`node_uid`), as
  # agent sandboxes' calls do (`Tuist.Sandboxes`); Linux nodes take none.
  defp host_args(%Sandbox{platform: :darwin, node_uid: node_uid}, args), do: Map.put(args, :node_uid, node_uid)
  defp host_args(_sandbox, args), do: args

  # A bursting VM boots with more vCPUs than its shape, which validation does
  # not offer, and keeps the shape's as its guarantee.
  defp burst(changeset, %Settings{burst: true} = settings, memory_gb, shape),
    do:
      Ecto.Changeset.change(changeset,
        vcpus: Settings.boot_vcpus(settings, memory_gb),
        guaranteed_cpu_milli: shape.vcpus * 1000
      )

  defp burst(changeset, _settings, _memory_gb, _shape), do: changeset

  @doc """
  Places and boots a pristine VM for a reserved row. On failure, returns the
  time before which an unconfirmed create may still arrive. `on_grow` runs
  when no node has room until a carve-out grows (`Capacity.place_execution/3`).
  """
  def prepare(%Sandbox{} = sandbox, %Settings{} = settings, on_grow \\ fn -> :ok end) do
    case step(:place, fn -> Capacity.place_execution(sandbox, sandbox.template_tag, on_grow) end) do
      {:ok, node} ->
        sandbox = %{sandbox | node_name: node}
        deadline = DateTime.add(now(), @create_deadline_seconds, :second)

        args = %{
          sandbox_id: sandbox.id,
          template: "bazel",
          template_tag: sandbox.template_tag,
          vcpus: sandbox.vcpus,
          memory_mb: sandbox.memory_mb,
          workspace_gb: sandbox.workspace_gb,
          hostname: "rbe-" <> String.slice(sandbox.id, 0, 8),
          expires_at_unix: DateTime.to_unix(deadline),
          # Its whole shape, against agents' guarantees on the node.
          cpu_guarantee_milli: Sandbox.guaranteed_cpu_milli(sandbox)
        }

        case step(:create, fn -> Nodes.call(node, "create", args, timeout: @node_timeout_ms) end) do
          {:ok, _} ->
            Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id), set: [state: :running])
            preconnect(sandbox, settings.cas_endpoint)
            {:ok, %{sandbox | state: :running}}

          {:error, _} ->
            {:error, sandbox, deadline}
        end

      {:error, _} ->
        {:error, sandbox, nil}
    end
  end

  # Optional image capability: a transport connection only. No action input or
  # credential reaches the guest before an action is assigned to it.
  defp preconnect(sandbox, endpoint) do
    step(:preconnect, fn ->
      Nodes.call(
        sandbox.node_name,
        "exec",
        %{sandbox_id: sandbox.id, cmd: ["/usr/local/bin/sbx-executor", "--prepare-cas", endpoint], timeout_ms: 5000},
        timeout: 6000
      )
    end)
  end

  @doc """
  Runs one action in a prepared VM. `token` is a project cache credential the
  scheduler reuses across that project's VMs; a fresh one is issued when nil
  and returned so the scheduler can cache it.
  """
  def execute(%Sandbox{} = sandbox, request, project_id, token) do
    {token, issued} = token_for(project_id, token)

    result =
      case token do
        nil -> {:error, 14, "execution cache unavailable"}
        token -> run(sandbox, request, project_id, token)
      end

    {result, issued}
  end

  @doc """
  Holds a prepared VM for a direct caller: its node runs the executor once
  the caller claims the exec with the nonce whose SHA-256 is `nonce_sha256`,
  and only the caller receives the output. Returns `:claimed` after that
  action ran and `:unclaimed` when the claim expired with the VM untouched,
  with the issued credential as in `execute/4`.

  `scope` is the project's CAS (`endpoint`, `account`, `instance`). The
  caller writes the request, so the node runs it only when it names this
  scope, and serves its blob cache only for it.
  """
  def lease(%Sandbox{} = sandbox, nonce_sha256, project_id, token, scope) do
    {token, issued} = token_for(project_id, token)

    args = %{
      sandbox_id: sandbox.id,
      cmd: ["/usr/local/bin/sbx-executor"],
      env: %{"SBX_EXECUTION_TOKEN" => token},
      cwd: "/workspace",
      timeout_ms: @exec_timeout_ms,
      claim: %{nonce_sha256: nonce_sha256, env: "SBX_EXECUTION_REQUEST", timeout_ms: @claim_timeout_ms, scope: scope}
    }

    result =
      with token when is_binary(token) <- token,
           {:ok, data} <-
             Nodes.call(sandbox.node_name, "exec", args, timeout: @claim_timeout_ms + @exec_timeout_ms + 10_000) do
        if data["unclaimed"] == true do
          :unclaimed
        else
          Usage.record(sandbox, project_id, "leased", data)
          :claimed
        end
      else
        _ -> {:error, :lease_failed}
      end

    {result, issued}
  end

  def claim_timeout_ms, do: @claim_timeout_ms

  defp token_for(project_id, nil), do: issue_token(project_id)
  defp token_for(_project_id, token), do: {token, nil}

  defp issue_token(project_id) do
    project = project_id |> Projects.get_project_by_id() |> Repo.preload(:account)

    case Cache.issue_cache_token(project, scope: "#{project.account.name}/#{project.name}", ttl: @token_ttl_seconds) do
      {:ok, token, _claims} ->
        expires_at = System.system_time(:second) + @token_ttl_seconds
        {token, {token, expires_at}}

      _ ->
        {nil, nil}
    end
  end

  defp run(sandbox, request, project_id, token) do
    # The action's guarantee weighs the VM while it runs (sandboxd's exec).
    {guarantee, request} = Map.pop(request, :cpu_guarantee_milli)
    # Only the usage log names the invocation; the executor has no use for it.
    {invocation_id, request} = Map.pop(request, :invocation_id)

    args = %{
      sandbox_id: sandbox.id,
      cmd: executor(sandbox),
      env: %{"SBX_EXECUTION_REQUEST" => JSON.encode!(request), "SBX_EXECUTION_TOKEN" => token},
      cwd: if(sandbox.platform == :darwin, do: "/", else: "/workspace"),
      timeout_ms: @exec_timeout_ms
    }

    args = if guarantee, do: Map.put(args, :cpu_guarantee_milli, guarantee), else: args

    Process.put(:remote_execution_stdout, [])

    on_stream = fn
      {:stdout, data} -> Process.put(:remote_execution_stdout, [Process.get(:remote_execution_stdout), data])
      _ -> :ok
    end

    result =
      Nodes.call(sandbox.node_name, "exec", host_args(sandbox, args),
        timeout: @exec_timeout_ms + 10_000,
        on_stream: on_stream
      )

    stdout = IO.iodata_to_binary(Process.delete(:remote_execution_stdout))

    # The VM ran the executor whatever it printed, so its time counts even
    # when the result cannot be decoded.
    with {:ok, data} <- result, do: record_usage(sandbox, request, invocation_id, project_id, data, stdout)
    if sandbox.platform == :darwin, do: log_retiring(sandbox, project_id, result, stdout)

    case result do
      {:ok, %{"exit_code" => 0}} when byte_size(stdout) <= @max_stdout_bytes -> decode(stdout)
      _ -> {:error, 14, "execution worker failed"}
    end
  end

  # A macOS VM runs many actions, each as its own user, so the executor runs
  # as root through the guest's `sudo` (`infra/sandbox-image/remote-execution-macos.md`).
  defp executor(%Sandbox{platform: :darwin}),
    do: ["/usr/bin/sudo", "-n", "--preserve-env=SBX_EXECUTION_REQUEST,SBX_EXECUTION_TOKEN", @macos_executor]

  defp executor(_sandbox), do: ["/usr/local/bin/sbx-executor"]

  # macOS remote execution is not billed yet: its price is still open, so
  # its actions are logged for the pricing work instead of recorded on the
  # Linux meter (`Usage`). A shared macOS VM runs many actions, each as its
  # own UID, so the line also carries what attributes an artifact a later
  # action finds in the VM to the action that left it: the action's UID
  # (reported by the executor), its action digest and the Bazel invocation
  # that asked for it.
  defp record_usage(%Sandbox{platform: :darwin} = sandbox, request, invocation_id, project_id, data, stdout) do
    Logger.info("remote execution: macOS action usage",
      account_id: sandbox.account_id,
      project_id: project_id,
      sandbox_id: sandbox.id,
      action_uid: action_uid(stdout),
      action_digest: "#{request[:hash]}/#{request[:size]}",
      # The client's own string: quoted, so a line break cannot forge a line.
      invocation_id: invocation_id && inspect(invocation_id),
      duration_ms: data["duration_ms"]
    )
  end

  defp record_usage(sandbox, _request, _invocation_id, project_id, data, _stdout),
    do: Usage.record(sandbox, project_id, "scheduled", data)

  # Why an action makes the scheduler retire its shared VM: the executor
  # failed, or could not verify its cleanup and says which check failed.
  defp log_retiring(sandbox, project_id, result, stdout) do
    reason =
      case {result, JSON.decode(stdout)} do
        {{:ok, %{"exit_code" => 0}}, {:ok, %{"drain" => true} = answer}} -> answer["drain_reason"] || "drained"
        {{:ok, %{"exit_code" => 0}}, {:ok, _answer}} -> nil
        {{:ok, %{"exit_code" => 0}}, _} -> "unreadable result"
        {{:ok, data}, _} -> "executor exited #{inspect(data["exit_code"])}"
        {{:error, error}, _} -> "node call failed: #{inspect(error, limit: 5, printable_limit: 200)}"
      end

    if reason,
      do:
        Logger.warning("remote execution: macOS executor failed",
          account_id: sandbox.account_id,
          project_id: project_id,
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          reason: reason
        )
  end

  # The action's UID, as the executor reports it in its result JSON
  # (`internal/executor/executor.go`); nil when the output cannot be read.
  defp action_uid(stdout) do
    case JSON.decode(stdout) do
      {:ok, %{"uid" => uid}} when is_integer(uid) and uid > 0 -> uid
      _ -> nil
    end
  end

  # A macOS executor whose cleanup it could not verify asks for its VM to be
  # retired (`drain`), after answering the action it ran.
  defp decode(stdout) do
    with {:ok, %{"response" => response, "cacheable" => cacheable} = result} when is_boolean(cacheable) <-
           JSON.decode(stdout),
         {:ok, bytes} when byte_size(bytes) <= @max_response_bytes <- Base.decode64(response) do
      if result["drain"] == true, do: {:ok, response, cacheable, :drain}, else: {:ok, response, cacheable}
    else
      _ -> {:error, 13, "invalid execution result"}
    end
  end

  @doc """
  Deletes the VM and then its row. `not_before` holds an unconfirmed create's
  reservation until the node can no longer accept that create.

  Deleting a placed VM frees room on its node for every account, so it is
  announced on `room_topic/0`: schedulers waiting for node room retry then,
  not on their next tick.
  """
  def destroy(%Sandbox{} = sandbox, not_before \\ nil) do
    if not_before do
      wait = DateTime.diff(DateTime.add(not_before, @skew_seconds, :second), now(), :millisecond)
      if wait > 0, do: Process.sleep(wait)
    end

    with :ok <- delete_vm(sandbox) do
      Repo.delete_all(from(s in Sandbox, where: s.id == ^sandbox.id and s.purpose == :remote_execution))

      if sandbox.node_name,
        do: Phoenix.PubSub.broadcast(Tuist.PubSub, room_topic(), {:remote_execution_room, sandbox.node_name})

      :ok
    end
  end

  def room_topic, do: "remote_execution:room"

  defp delete_vm(%Sandbox{node_name: nil}), do: :ok

  defp delete_vm(%Sandbox{node_name: node} = sandbox) do
    case Nodes.call(node, "delete", delete_args(sandbox), timeout: @node_timeout_ms) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # A delete names the Mac's current incarnation, not the row's: a row whose
  # create never reached the host may carry a stale one, and the host answers
  # success for a VM it does not hold (`Tuist.Sandboxes` deletes the same way).
  defp delete_args(%Sandbox{platform: :darwin, node_name: node, id: id}) do
    case Nodes.lookup(node) do
      {:ok, _pid, %{generation: generation}} -> %{sandbox_id: id, node_uid: generation}
      _ -> %{sandbox_id: id}
    end
  end

  defp delete_args(%Sandbox{id: id}), do: %{sandbox_id: id}

  @doc "Extends the leases of the given rows; returns the ids that still exist."
  def renew([]), do: []

  def renew(ids) do
    lease = DateTime.add(now(), @lease_seconds, :second)

    {_count, renewed} =
      Repo.update_all(
        from(s in Sandbox,
          where: s.id in ^ids and s.purpose == :remote_execution,
          select: s.id,
          update: [set: [execution_lease_expires_at: fragment("GREATEST(?, ?)", s.execution_lease_expires_at, ^lease)]]
        ),
        []
      )

    renewed
  end

  @doc "Hands rows of a stopping scheduler to the reaper immediately."
  def expire([]), do: :ok

  def expire(ids) do
    expired = DateTime.add(now(), -@reserved_lease_seconds, :second)

    Repo.update_all(
      from(s in Sandbox, where: s.id in ^ids and s.purpose == :remote_execution),
      set: [execution_lease_expires_at: expired]
    )

    :ok
  end

  @doc """
  Deletes VMs whose scheduler stopped renewing them. Failures retry on the
  next run. A row whose node left the cluster is dropped without a delete:
  no node will ever acknowledge one, and the row would otherwise charge its
  account's limits for good (2026-12-02: six such rows held 10 vCPUs and
  20 GB of the tuist account for up to 19 days).
  """
  def reap do
    cutoff = DateTime.add(now(), -@skew_seconds, :second)

    rows =
      Repo.all(
        from(s in Sandbox,
          where: s.purpose == :remote_execution,
          where: is_nil(s.execution_lease_expires_at) or s.execution_lease_expires_at < ^cutoff,
          order_by: [asc: s.execution_lease_expires_at],
          limit: 100
        )
      )

    removed = rows |> Enum.map(& &1.node_name) |> Enum.uniq() |> Enum.filter(&node_removed?/1) |> MapSet.new()
    {orphaned, placed} = Enum.split_with(rows, &MapSet.member?(removed, &1.node_name))
    Enum.each(orphaned, &drop_orphan(&1, cutoff))

    placed
    |> Task.async_stream(&destroy/1, max_concurrency: 8, timeout: @node_timeout_ms + 10_000, on_timeout: :kill_task)
    |> Stream.run()
  end

  # Gone means disconnected and its Kubernetes Node answers 404, as for agent
  # sandboxes (`Sandboxes.release_removed_nodes/0`); any other answer keeps the row.
  defp node_removed?(nil), do: false

  defp node_removed?(node_name) do
    not Nodes.connected?(node_name) and
      node_name
      |> String.replace_suffix(Nodes.execution_daemon_suffix(), "")
      |> KubernetesClient.get_node(timeout: 5_000) == {:error, :not_found}
  end

  defp drop_orphan(sandbox, cutoff) do
    {dropped, _} =
      Repo.delete_all(
        from(s in Sandbox,
          where: s.id == ^sandbox.id and s.purpose == :remote_execution and s.node_name == ^sandbox.node_name,
          where: is_nil(s.execution_lease_expires_at) or s.execution_lease_expires_at < ^cutoff
        )
      )

    if dropped > 0 do
      Logger.warning("remote execution: dropped a VM row whose node left the cluster",
        sandbox_id: sandbox.id,
        account_id: sandbox.account_id,
        node: sandbox.node_name
      )
    end
  end

  @doc """
  What the account's rows whose lease lapsed charge against its limits, as
  `{cpu_milli, memory_mb}`. No live scheduler renews them, so its own VMs never
  count here: they are rows a stopped scheduler handed to the reaper, or ones
  the reaper cannot delete yet, which `reserve/3` still charges.
  """
  def lapsed_charge(account_id) do
    Repo.one(
      from(s in Sandbox,
        where: s.account_id == ^account_id and s.purpose == :remote_execution,
        where: is_nil(s.execution_lease_expires_at) or s.execution_lease_expires_at < ^now(),
        select: {coalesce(sum(coalesce(s.guaranteed_cpu_milli, s.vcpus * 1000)), 0), coalesce(sum(s.memory_mb), 0)}
      )
    )
  end

  def count(account_id) do
    Repo.aggregate(
      from(s in Sandbox, where: s.account_id == ^account_id and s.purpose == :remote_execution),
      :count
    )
  end

  # Times one step of a VM's preparation; the account and node locks wait
  # while holding a pooled connection, so these split a slow prepare into
  # lock waits, placement and the node's calls.
  defp step(name, fun) do
    started = System.monotonic_time()
    result = fun.()

    :telemetry.execute(
      [:tuist, :remote_execution, :prepare_step],
      %{duration: System.monotonic_time() - started},
      %{step: name, outcome: if(match?({:error, _}, result), do: "error", else: "ok")}
    )

    result
  end

  defp lock_account(id), do: Repo.query!("SELECT pg_advisory_xact_lock(7303, $1::integer)", [id])
  defp now, do: DateTime.utc_now(:second)
end
