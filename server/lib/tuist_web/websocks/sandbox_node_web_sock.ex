defmodule TuistWeb.SandboxNodeWebSock do
  @moduledoc """
  Server side of a sandboxd node connection (protocol in
  `infra/sandboxd/AGENTS.md`). Tracks the node in
  `Tuist.Sandboxes.NodePresence` and subscribes to its command topic on
  `hello` (both through `Tuist.Sandboxes.Nodes`), turns the
  `{:sandbox_command, ...}` messages `Nodes.call/4` broadcasts into
  `command` frames and routes the node's `result`/`stream` frames back
  to the waiting caller by id. Events and reports go straight to the
  `Tuist.Sandboxes` context.
  """

  @behaviour WebSock

  alias Tuist.Draining
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Nodes

  require Logger

  # A superseded connection's commands get this long to answer: the longest
  # exec (10 minutes) plus the slack `Tuist.Sandboxes` waits beyond it.
  @superseded_drain_ms to_timeout(minute: 11)
  # How often a socket whose node takes `reconnect` checks whether this
  # server is draining (`Tuist.Draining` polls its file every 500 ms).
  @drain_check_ms 1_000
  # Draining starts at the pod's 15 s preStop, and Bandit closes sockets
  # up to 15 s after SIGTERM, so the node must have moved by then; past
  # this the socket closes as before.
  @handover_ms to_timeout(second: 25)
  # Results that reach a node's new connection before the old socket has
  # handed it their commands wait this long to be claimed.
  @unclaimed_ms to_timeout(second: 30)
  @unclaimed_max 256

  @impl WebSock
  def init(%{node_name: node_name} = args) do
    {:ok,
     %{
       identity: Map.get(args, :identity, %{platform: "linux"}),
       node_name: node_name,
       tracked?: false,
       superseded?: false,
       # The node takes `reconnect` (hello `handover`): a draining server
       # asks it to open a new connection and hands it this one's commands.
       handover?: false,
       handing_over?: false,
       # Command ids carry it, so ids stay unique once commands of two
       # connections share one.
       id_prefix: "",
       unclaimed: %{},
       pending: %{},
       # When each command went out, to log the slow round trips.
       sent: %{},
       next_id: 1,
       info: empty_info()
     }}
  end

  defp empty_info do
    %{
      platform: "linux",
      generation: nil,
      control_uid: nil,
      admission: %{},
      capacity: %{},
      elastic: %{},
      memory: %{},
      disk: %{},
      templates: [],
      warm_snapshots: %{},
      default_template: nil,
      default_template_tag: nil,
      sandboxes: [],
      daemon_version: nil,
      execution_deadlines: false,
      execution_slots: 0,
      direct_exec_endpoint: nil,
      port_relay_endpoint: nil,
      firecracker_version: nil,
      snapshot_compat: nil,
      lazy_disks: false,
      lazy_disk_snapshots: false,
      sealed_archives: false,
      memory_snapshots: false,
      archives: false,
      cpu_guarantees: false,
      cache_grants: false,
      cache_drive_in_template: false,
      cache_grants_from_archive: false,
      account_images: false,
      exec_holds: false,
      egress: false,
      egress_changes: false
    }
  end

  @impl WebSock
  def handle_in({payload, [opcode: :text]}, state) do
    case JSON.decode(payload) do
      {:ok, %{"type" => type} = frame} when is_binary(type) ->
        if type in ["hello", "report"] and not valid_identity?(frame, state.identity) do
          {:stop, :identity_mismatch, {1008, "node identity changed"}, state}
        else
          handle_frame(type, frame, state)
        end

      _ ->
        Logger.warning("sandboxes: node sent an undecodable frame", node: state.node_name)
        {:ok, state}
    end
  end

  def handle_in({_payload, [opcode: :binary]}, state), do: {:ok, state}

  defp handle_frame("hello", frame, state) do
    info = merge_info(state.info, frame)

    case track(state, info) do
      :ok ->
        Logger.info("sandboxes: node connected",
          node: state.node_name,
          daemon_version: info.daemon_version,
          firecracker_version: info.firecracker_version,
          sandboxes: length(info.sandboxes),
          templates: Enum.map(info.templates, &"#{&1.name}:#{&1.tag}#{if &1.ready, do: "", else: " (building)"}")
        )

        :ok = Sandboxes.reconcile_node_report(state.node_name, frame)
        {:ok, state |> Map.merge(%{tracked?: true, info: info}) |> offer_handover(frame)}

      {:error, reason} ->
        Logger.warning("sandboxes: node registration failed", node: state.node_name, reason: inspect(reason))
        {:stop, {:registration_failed, reason}, {1011, "registration failed"}, state}
    end
  end

  defp handle_frame("result", %{"id" => id} = frame, state) do
    case Map.pop(state.pending, id) do
      {nil, _pending} when state.handover? ->
        # It may belong to a connection the node is handing over, whose
        # socket has not offered us its commands yet.
        {:ok, hold_unclaimed(state, id, frame)}

      {nil, _pending} ->
        Logger.warning("sandboxes: node answered an unknown command", node: state.node_name, command_id: id)
        {:ok, state}

      {{ref, from}, pending} ->
        send(from, {:sandbox_result, ref, result(frame)})
        state = %{state | pending: pending, sent: log_slow_round_trip(state, id, frame)}

        if state.superseded? and pending == %{},
          do: {:stop, :normal, {1000, "superseded"}, state},
          else: {:ok, state}
    end
  end

  defp handle_frame("stream", %{"id" => id} = frame, state) do
    with {ref, from} <- Map.get(state.pending, id),
         {:ok, stream} <- stream_name(frame["stream"]),
         {:ok, data} <- Base.decode64(frame["data_b64"] || "") do
      send(from, {:sandbox_stream, ref, stream, data})
    end

    {:ok, state}
  end

  defp handle_frame("event", %{"event" => "template_ready", "name" => name} = frame, state) when is_binary(name) do
    # The event names only the template and its tag, once per shape built. A
    # remote execution worker lists its templates only in its hello, so what it
    # said there about this tag (`rootfs_source`) and about the template's
    # other tags has to survive the event.
    {known, others} = Enum.split_with(state.info.templates, &(&1.name == name and &1.tag == frame["tag"]))
    template = Map.merge(List.first(known, %{}), %{name: name, tag: frame["tag"], ready: true})
    templates = [template | others]
    state = put_info(state, %{state.info | templates: templates})
    :ok = Sandboxes.handle_node_event(state.node_name, frame)
    {:ok, state}
  end

  defp handle_frame("event", frame, state) do
    :ok = Sandboxes.handle_node_event(state.node_name, frame)
    {:ok, state}
  end

  defp handle_frame("report", frame, state) do
    state = put_info(state, merge_info(state.info, frame))
    :ok = Sandboxes.reconcile_node_report(state.node_name, frame)
    {:ok, state}
  end

  defp handle_frame("egress_log", frame, state) do
    :ok = Sandboxes.EgressLog.ingest(state.node_name, frame)
    {:ok, state}
  end

  defp handle_frame(type, _frame, state) do
    Logger.warning("sandboxes: node sent an unknown frame", node: state.node_name, frame_type: type)
    {:ok, state}
  end

  @impl WebSock
  # Commands arrive over the node's PubSub topic, which an older socket for
  # the same node may still be subscribed to for a moment after a reconnect.
  # Only the socket presence currently names for the node forwards them, so
  # a command in that window runs once.
  def handle_info({:sandbox_command, ref, op, args, from}, state) do
    case Nodes.lookup(state.node_name) do
      {:ok, pid, _info} when pid == self() ->
        id = "#{state.id_prefix}c#{state.next_id}"
        frame = JSON.encode!(%{type: "command", id: id, op: op, args: args})
        pending = Map.put(state.pending, id, {ref, from})
        sent = Map.put(state.sent, id, {op, args[:sandbox_id] || args["sandbox_id"], System.monotonic_time(:millisecond)})
        {:push, {:text, frame}, %{state | next_id: state.next_id + 1, pending: pending, sent: sent}}

      _superseded_or_untracked ->
        {:ok, state}
    end
  end

  # A macOS host connects its new control Pod's connection while the old one
  # still runs commands, and answers them on the old one. New commands go to
  # the new connection; this one closes once its own are answered. A
  # reconnect of the same connection follows a drop, so its pending commands
  # will never be answered here and fail at once.
  def handle_info({:sandbox_node_superseded, control_uid}, %{pending: pending, info: info} = state)
      when map_size(pending) > 0 and is_binary(info.control_uid) and control_uid != info.control_uid do
    drain_superseded(state)
  end

  def handle_info({:sandbox_node_superseded, _control_uid}, state), do: handle_info(:sandbox_node_superseded, state)

  # The node reconnected because this server asked it to: its commands keep
  # running and answer on the new connection, whose socket takes them.
  def handle_info(:sandbox_node_superseded, %{handing_over?: true} = state) do
    if state.tracked?, do: Nodes.untrack(state.node_name)
    state = %{state | tracked?: false, superseded?: true}

    if state.pending == %{} do
      {:stop, :normal, {1000, "handed over"}, state}
    else
      :ok = Nodes.hand_over(state.node_name, state.pending)
      {:ok, state}
    end
  end

  def handle_info(:sandbox_node_superseded, state) do
    Logger.info("sandboxes: node connection superseded by a reconnect", node: state.node_name)
    {:stop, :normal, {1000, "superseded"}, state}
  end

  def handle_info(:superseded_drain_expired, state), do: {:stop, :normal, {1000, "superseded"}, state}

  def handle_info(:drain_check, %{handing_over?: false, superseded?: false} = state) do
    if Draining.draining?() do
      Logger.info("sandboxes: server draining, asking the node to reconnect",
        node: state.node_name,
        pending_commands: map_size(state.pending)
      )

      Process.send_after(self(), :handover_expired, @handover_ms)
      {:push, {:text, JSON.encode!(%{type: "reconnect"})}, %{state | handing_over?: true}}
    else
      Process.send_after(self(), :drain_check, @drain_check_ms)
      {:ok, state}
    end
  end

  def handle_info(:drain_check, state), do: {:ok, state}

  # The node did not move in time: its pending commands fail as before.
  def handle_info(:handover_expired, state), do: {:stop, :normal, {1001, "server stopping"}, state}

  # The node's previous connection, on a draining server, offers its
  # commands. Only the node's current socket takes them.
  def handle_info({:sandbox_node_adopt, old_pid, offered}, %{handover?: true} = state) do
    case Nodes.lookup(state.node_name) do
      {:ok, pid, _info} when pid == self() ->
        {answered, waiting} = Map.split(offered, Map.keys(state.unclaimed))

        Enum.each(answered, fn {id, {ref, from}} ->
          send(from, {:sandbox_result, ref, result(state.unclaimed[id].frame)})
        end)

        send(old_pid, {:sandbox_node_adopted, Map.keys(answered), Map.keys(waiting), self()})

        Logger.info("sandboxes: node connection took over commands from its previous one",
          node: state.node_name,
          pending_commands: map_size(offered)
        )

        {:ok,
         %{state | pending: Map.merge(state.pending, waiting), unclaimed: Map.drop(state.unclaimed, Map.keys(answered))}}

      _superseded_or_untracked ->
        {:ok, state}
    end
  end

  # The new socket took the commands (and already answered those whose
  # results it held): callers of the rest follow it, and this connection
  # closes, which ends it on the node too.
  def handle_info({:sandbox_node_adopted, answered, waiting, pid}, %{handing_over?: true} = state) do
    {adopted, pending} = state.pending |> Map.drop(answered) |> Map.split(waiting)
    Enum.each(adopted, fn {_id, {ref, from}} -> send(from, {:sandbox_rehomed, ref, pid}) end)
    {:stop, :normal, {1000, "handed over"}, %{state | pending: pending}}
  end

  def handle_info(_message, state), do: {:ok, state}

  defp drain_superseded(state) do
    Logger.info("sandboxes: node connection superseded by a reconnect, answering its commands first",
      node: state.node_name,
      pending_commands: map_size(state.pending)
    )

    if state.tracked?, do: Nodes.untrack(state.node_name)
    Process.send_after(self(), :superseded_drain_expired, @superseded_drain_ms)
    {:ok, %{state | tracked?: false, superseded?: true}}
  end

  @impl WebSock
  def terminate(reason, state) do
    node_name = Map.get(state, :node_name)
    pending = Map.get(state, :pending, %{})

    if Map.get(state, :tracked?) and is_binary(node_name), do: Nodes.untrack(node_name)

    Enum.each(pending, fn {_id, {ref, from}} ->
      send(from, {:sandbox_result, ref, {:error, :node_disconnected}})
    end)

    Logger.info("sandboxes: node disconnected",
      node: node_name,
      reason: inspect(reason),
      pending_commands: map_size(pending)
    )

    :ok
  end

  defp offer_handover(%{handover?: false} = state, %{"handover" => true}) do
    Process.send_after(self(), :drain_check, @drain_check_ms)
    prefix = Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)
    %{state | handover?: true, id_prefix: prefix <> "-"}
  end

  defp offer_handover(state, _frame), do: state

  defp hold_unclaimed(state, id, frame) do
    now = System.monotonic_time(:millisecond)
    kept = for {_id, %{at: at}} = entry <- state.unclaimed, now - at < @unclaimed_ms, into: %{}, do: entry

    if map_size(kept) >= @unclaimed_max do
      Logger.warning("sandboxes: node answered an unknown command", node: state.node_name, command_id: id)
      %{state | unclaimed: kept}
    else
      %{state | unclaimed: Map.put(kept, id, %{at: now, frame: frame})}
    end
  end

  defp track(%{tracked?: true} = state, info), do: Nodes.update(state.node_name, info)
  defp track(state, info), do: Nodes.track(state.node_name, info)

  defp put_info(%{tracked?: true} = state, info) do
    _ = Nodes.update(state.node_name, info)
    ready = ready_templates(info.templates)

    # Placement only uses a node's ready templates, so a change there is when
    # the node starts or stops taking sandboxes of a template.
    if ready != ready_templates(state.info.templates) do
      Logger.info("sandboxes: node ready templates changed to #{inspect(ready)}", node: state.node_name)
    end

    %{state | info: info}
  end

  defp put_info(state, info), do: %{state | info: info}

  defp ready_templates(templates), do: templates |> Enum.filter(& &1.ready) |> Enum.map(& &1.name) |> Enum.sort()

  # The round trip runs from pushing the command to reading its result, so
  # less the node's own `elapsed_ms` it is the connection's share: this
  # server's socket, the proxies in front of it and the network to the
  # node. `Nodes.call/4` logs the caller's total next to it.
  defp log_slow_round_trip(state, id, frame) do
    case Map.pop(state.sent, id) do
      {{op, sandbox_id, sent_at}, sent} ->
        round_trip_ms = System.monotonic_time(:millisecond) - sent_at

        if round_trip_ms >= Nodes.slow_call_ms() do
          Logger.info("sandboxes: slow node round trip",
            node: state.node_name,
            node_op: op,
            sandbox_id: sandbox_id,
            command_id: id,
            round_trip_ms: round_trip_ms,
            node_ms: frame["elapsed_ms"]
          )
        end

        sent

      {nil, sent} ->
        sent
    end
  end

  defp result(%{"ok" => true} = frame), do: {:ok, Map.get(frame, "data") || %{}}
  defp result(%{"ok" => false} = frame), do: {:error, Map.get(frame, "error") || "unknown node error"}
  defp result(frame), do: {:error, "malformed result frame: #{inspect(Map.delete(frame, "data"))}"}

  defp stream_name("stdout"), do: {:ok, :stdout}
  defp stream_name("stderr"), do: {:ok, :stderr}
  defp stream_name(_stream), do: :error

  defp valid_identity?(frame, %{platform: "darwin", generation: generation, control_uid: control_uid}) do
    frame["platform"] == "darwin" and frame["generation"] == generation and frame["control_uid"] == control_uid
  end

  defp valid_identity?(frame, %{platform: "linux"}), do: Map.get(frame, "platform", "linux") == "linux"

  defp merge_info(info, frame) do
    info
    |> maybe_merge(:platform, frame["platform"], & &1)
    |> maybe_merge(:generation, frame["generation"], & &1)
    |> maybe_merge(:control_uid, frame["control_uid"], & &1)
    |> maybe_merge(:admission, frame["admission"], & &1)
    |> maybe_merge(:capacity, frame["capacity"], &capacity/1)
    |> maybe_merge(:elastic, frame["elastic"], &elastic/1)
    |> maybe_merge(:memory, frame["memory"], &memory/1)
    |> maybe_merge(:disk, frame["disk"], &disk/1)
    |> maybe_merge(:templates, frame["templates"], &templates/1)
    |> maybe_merge(:warm_snapshots, frame["disk_snapshots"], &warm_snapshots/1)
    |> maybe_merge(:default_template, frame["default_template"], &string/1)
    |> maybe_merge(:default_template_tag, frame["default_template_tag"], &string/1)
    |> maybe_merge(:sandboxes, frame["sandboxes"], &sandboxes/1)
    |> maybe_merge(:daemon_version, frame["daemon_version"], & &1)
    |> maybe_merge(:execution_deadlines, frame["execution_deadlines"], &(&1 == true))
    |> maybe_merge(:execution_slots, frame["execution_slots"], fn value ->
      if is_integer(value) and value in 0..128, do: value, else: 0
    end)
    |> maybe_merge(:firecracker_version, frame["firecracker_version"], & &1)
    |> maybe_merge(:snapshot_compat, frame["snapshot_compat"], &string/1)
    |> maybe_merge(:lazy_disks, frame["lazy_disks"], &(&1 == true))
    |> maybe_merge(:lazy_disk_snapshots, frame["lazy_disk_snapshots"], &(&1 == true))
    |> maybe_merge(:sealed_archives, frame["sealed_archives"], &(&1 == true))
    |> maybe_merge(:memory_snapshots, frame["memory_snapshots"], &(&1 == true))
    |> maybe_merge(:archives, frame["archives"], &(&1 == true))
    |> maybe_merge(:cpu_guarantees, frame["cpu_guarantees"], &(&1 == true))
    |> maybe_merge(:cache_grants, frame["cache_grants"], &(&1 == true))
    |> maybe_merge(:cache_drive_in_template, frame["cache_drive_in_template"], &(&1 == true))
    |> maybe_merge(:cache_grants_from_archive, frame["cache_grants_from_archive"], &(&1 == true))
    |> maybe_merge(:account_images, frame["account_images"], &(&1 == true))
    |> maybe_merge(:exec_holds, frame["exec_holds"], &(&1 == true))
    |> maybe_merge(:egress, frame["egress"], &(&1 == true))
    |> maybe_merge(:egress_changes, frame["egress_changes"], &(&1 == true))
    |> maybe_merge(:direct_exec_endpoint, frame["direct_exec_endpoint"], &direct_exec_endpoint/1)
    |> maybe_merge(:port_relay_endpoint, frame["port_relay_endpoint"], &port_relay_endpoint/1)
    |> maybe_merge(:installable_templates, frame["installable_templates"], &installable_templates/1)
    |> then(fn info ->
      # When the warm VMs were last reported: creates placed since then may
      # have claimed some the report still lists (`MacosCapacity.place/3`).
      if Map.has_key?(frame, "templates") or Map.has_key?(frame, "disk_snapshots"),
        do: Map.put(info, :warm_reported_at, DateTime.utc_now()),
        else: info
    end)
  end

  # The templates the node installs on demand, with the exact args
  # `install_template` takes (sandboxd's `InstallTemplateArgs`).
  defp installable_templates(templates) when is_list(templates) do
    for %{"name" => name, "tag" => tag, "image" => image, "rootfs_bytes" => bytes} <- templates,
        is_binary(name) and is_binary(tag) and is_binary(image) and is_integer(bytes),
        do: %{name: name, tag: tag, image: image, rootfs_bytes: bytes}
  end

  defp installable_templates(_templates), do: []

  defp direct_exec_endpoint("http://" <> _ = endpoint), do: endpoint
  defp direct_exec_endpoint(_endpoint), do: nil

  # `host:port` of a Linux node's port relay (sandboxd's PORT_RELAY_ADDR).
  defp port_relay_endpoint(endpoint) when is_binary(endpoint) do
    if endpoint =~ ~r/\A[0-9A-Za-z.\-]+:\d{1,5}\z/, do: endpoint
  end

  defp port_relay_endpoint(_endpoint), do: nil

  defp string(value) when is_binary(value), do: value
  defp string(_value), do: nil

  defp maybe_merge(info, _key, nil, _normalize), do: info
  defp maybe_merge(info, key, value, normalize), do: Map.put(info, key, normalize.(value))

  defp capacity(%{} = capacity), do: %{memory_bytes: capacity["memory_bytes"], cpus: capacity["cpus"]}
  defp capacity(_capacity), do: %{}

  defp elastic(%{} = elastic) do
    %{
      pod_name: elastic["pod_name"],
      memory_floor_bytes: elastic["memory_floor_bytes"],
      memory_ceiling_bytes: elastic["memory_ceiling_bytes"],
      cpu_floor_milli: elastic["cpu_floor_milli"],
      cpu_ceiling_milli: elastic["cpu_ceiling_milli"]
    }
  end

  defp elastic(_elastic), do: %{}

  defp memory(%{} = memory), do: %{used_bytes: memory["used_bytes"]}
  defp memory(_memory), do: %{}

  defp disk(%{} = disk) do
    %{
      total_bytes: disk["total_bytes"],
      available_bytes: disk["available_bytes"],
      sandboxes_bytes: disk["sandboxes_bytes"],
      templates_bytes: disk["templates_bytes"],
      snapshots_bytes: disk["snapshots_bytes"],
      budget_bytes: disk["budget_bytes"],
      host_total_bytes: disk["host_total_bytes"],
      host_available_bytes: disk["host_available_bytes"]
    }
  end

  defp disk(_disk), do: %{}

  defp templates(templates) when is_list(templates) do
    for %{"name" => name} = template <- templates, is_binary(name) do
      %{
        name: name,
        tag: template["tag"],
        ready: template["ready"] == true,
        rootfs_bytes: template["rootfs_bytes"],
        rootfs_source: if(is_binary(template["rootfs_source"]), do: template["rootfs_source"]),
        warm: for(shape <- List.wrap(template["warm"]), is_binary(shape), do: shape)
      }
    end
  end

  defp templates(_templates), do: []

  # The shapes of booted macOS VMs cloned from each disk snapshot, which a
  # create from it claims (`MacosCapacity.place/3`).
  defp warm_snapshots(snapshots) when is_list(snapshots) do
    for %{"id" => id, "warm" => [_ | _] = warm} <- snapshots, is_binary(id), into: %{} do
      {id, for(shape <- warm, is_binary(shape), do: shape)}
    end
  end

  defp warm_snapshots(_snapshots), do: %{}

  defp sandboxes(sandboxes) when is_list(sandboxes) do
    for %{"id" => id} = sandbox <- sandboxes, is_binary(id) do
      %{
        id: id,
        state: sandbox["state"],
        template: sandbox["template"],
        template_tag: sandbox["template_tag"],
        vcpus: sandbox["vcpus"],
        memory_mb: sandbox["memory_mb"],
        workspace_gb: sandbox["workspace_gb"],
        worker_running: sandbox["worker_running"] == true,
        disk_bytes: sandbox["disk_bytes"]
      }
    end
  end

  defp sandboxes(_sandboxes), do: []
end
