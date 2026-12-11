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

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Nodes

  require Logger

  # A superseded connection's commands get this long to answer: the longest
  # exec (10 minutes) plus the slack `Tuist.Sandboxes` waits beyond it.
  @superseded_drain_ms to_timeout(minute: 11)

  @impl WebSock
  def init(%{node_name: node_name} = args) do
    {:ok,
     %{
       identity: Map.get(args, :identity, %{platform: "linux"}),
       node_name: node_name,
       tracked?: false,
       superseded?: false,
       pending: %{},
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
      sealed_archives: false,
      archives: false,
      cpu_guarantees: false,
      cache_grants: false,
      cache_drive_in_template: false,
      cache_grants_from_archive: false,
      account_images: false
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
        {:ok, %{state | tracked?: true, info: info}}

      {:error, reason} ->
        Logger.warning("sandboxes: node registration failed", node: state.node_name, reason: inspect(reason))
        {:stop, {:registration_failed, reason}, {1011, "registration failed"}, state}
    end
  end

  defp handle_frame("result", %{"id" => id} = frame, state) do
    case Map.pop(state.pending, id) do
      {nil, _pending} ->
        Logger.warning("sandboxes: node answered an unknown command", node: state.node_name, command_id: id)
        {:ok, state}

      {{ref, from}, pending} ->
        send(from, {:sandbox_result, ref, result(frame)})
        state = %{state | pending: pending}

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
    template = %{name: name, tag: frame["tag"], ready: true}
    templates = [template | Enum.reject(state.info.templates, &(&1.name == name))]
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
        id = "c#{state.next_id}"
        frame = JSON.encode!(%{type: "command", id: id, op: op, args: args})
        pending = Map.put(state.pending, id, {ref, from})
        {:push, {:text, frame}, %{state | next_id: state.next_id + 1, pending: pending}}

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

  def handle_info(:sandbox_node_superseded, state) do
    Logger.info("sandboxes: node connection superseded by a reconnect", node: state.node_name)
    {:stop, :normal, {1000, "superseded"}, state}
  end

  def handle_info(:superseded_drain_expired, state), do: {:stop, :normal, {1000, "superseded"}, state}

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
    |> maybe_merge(:sealed_archives, frame["sealed_archives"], &(&1 == true))
    |> maybe_merge(:archives, frame["archives"], &(&1 == true))
    |> maybe_merge(:cpu_guarantees, frame["cpu_guarantees"], &(&1 == true))
    |> maybe_merge(:cache_grants, frame["cache_grants"], &(&1 == true))
    |> maybe_merge(:cache_drive_in_template, frame["cache_drive_in_template"], &(&1 == true))
    |> maybe_merge(:cache_grants_from_archive, frame["cache_grants_from_archive"], &(&1 == true))
    |> maybe_merge(:account_images, frame["account_images"], &(&1 == true))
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
      budget_bytes: disk["budget_bytes"]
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
