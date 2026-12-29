defmodule Tuist.Sandboxes.Events do
  @moduledoc """
  Records sandbox lifecycle and activation events to `sandbox_events`.
  A sandbox runs from a `started` event until the next `paused`,
  `archived`, `failed` or `deleted` one. A simulator host's
  `simulator_started` and `simulator_stopped` events mark one of its
  simulators becoming its account's and going away, which
  `Tuist.Sandboxes.Pricing` bills.
  """

  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxEvent

  @events ~w(created started paused archived failed deleted setup api_command_succeeded simulator_app_launched simulator_network_viewed simulator_started simulator_stopped)
  @stop_events ~w(paused archived failed deleted)
  @boot_sources ~w(template template_fallback disk_snapshot disk_snapshot_archive memory_snapshot archive warm)

  def stop_events, do: @stop_events

  @doc """
  Records `event` for the sandbox now. `:boot_source`, `:duration_ms` and
  `:wait_ms` describe a boot on its `started` event, and `:inserted_at` dates an event
  that happened before it was observed. A `failed` row also keeps what the
  sandbox failed with (the row's `error_message`, or `:error_message`), its
  node and its template, so the failure outlives the row, which a caller's
  retry or a delete removes. A `started` row keeps the node it started on,
  so slow boots can be told apart by host, and its template, which
  `Tuist.Runners.MacosSandboxWarmPools` learns each image's warm floor from.
  """
  def record(sandbox, event, extra \\ %{})

  # A warm pool's host belongs to nobody until claimed, whose claim records
  # its `created` and `started` (`Sandboxes.adopt/4`).
  def record(%Sandbox{account_id: nil}, event, _extra) when event in @events, do: :ok

  def record(%Sandbox{} = sandbox, event, extra) when event in @events do
    failed? = event == "failed"
    on_node? = failed? or event == "started"

    SandboxEvent.Buffer.insert(%{
      id: UUIDv7.generate(),
      account_id: sandbox.account_id,
      sandbox_id: sandbox.id,
      event: event,
      source: source(sandbox),
      vcpus: sandbox.vcpus,
      memory_mb: sandbox.memory_mb,
      workspace_gb: sandbox.workspace_gb || 0,
      boot_source: Map.get(extra, :boot_source, ""),
      duration_ms: Map.get(extra, :duration_ms, 0),
      wait_ms: Map.get(extra, :wait_ms, 0),
      guaranteed_cpu_milli: Sandbox.guaranteed_cpu_milli(sandbox),
      error_message: (failed? && Map.get(extra, :error_message, sandbox.error_message)) || "",
      node_name: (on_node? && sandbox.node_name) || "",
      template: (on_node? && sandbox.template) || "",
      platform: to_string(sandbox.platform),
      repository: repository(sandbox, on_node?),
      inserted_at: Map.get_lazy(extra, :inserted_at, &NaiveDateTime.utc_now/0)
    })

    :ok
  end

  # The repository of a Mac created for one, which sizes its warm pool.
  defp repository(%Sandbox{platform: :darwin, repository: repository}, true) when is_binary(repository), do: repository
  defp repository(_sandbox, _on_node?), do: ""

  @doc """
  The extra attributes of a boot's `started` event: what it booted from
  (a template, the template after a disk snapshot or its archive failed, a
  disk snapshot on its node or from its archive, a disk snapshot's memory
  on its node, or a sandbox archive), the
  `duration_ms` it took to place and boot the VM, and the `wait_ms` of it
  that passed before the create that booted the VM was sent (waits for
  room, placement, failed attempts before a fallback).
  """
  def boot(source, duration_ms, wait_ms \\ 0)
      when source in @boot_sources and is_integer(duration_ms) and is_integer(wait_ms) do
    duration_ms = max(duration_ms, 0)
    %{boot_source: source, duration_ms: duration_ms, wait_ms: wait_ms |> max(0) |> min(duration_ms)}
  end

  @doc """
  Records an Orb's `.agents/setup` run from its log's birth and modification
  times (Unix seconds), dated when setup finished. A log older than the
  sandbox came with the disk snapshot it was cloned from, so setup did not
  run in this sandbox.
  """
  def record_setup(%Sandbox{} = sandbox, started_s, finished_s) when is_integer(started_s) and is_integer(finished_s) do
    started_at = DateTime.from_unix!(started_s)
    finished_at = DateTime.from_unix!(finished_s)

    if started_s > 0 and not DateTime.before?(started_at, sandbox.inserted_at) and
         not DateTime.before?(finished_at, started_at) do
      record(sandbox, "setup", %{
        duration_ms: (finished_s - started_s) * 1000,
        inserted_at: %{DateTime.to_naive(finished_at) | microsecond: {0, 6}}
      })
    else
      :ok
    end
  end

  @doc """
  Records the event for a state change, if the change is one.
  """
  def record_transition(previous, sandbox, extra \\ %{})

  def record_transition(%Sandbox{state: state}, %Sandbox{state: state}, _extra), do: :ok

  # A restore that could not boot puts the sandbox back where it was.
  def record_transition(%Sandbox{state: :creating}, %Sandbox{state: :archived}, _extra), do: :ok

  # A recovered sandbox's run already ended with its `failed` event.
  def record_transition(%Sandbox{state: :error}, %Sandbox{state: :paused}, _extra), do: :ok

  def record_transition(%Sandbox{}, %Sandbox{} = sandbox, extra) do
    case transition_event(sandbox.state) do
      nil -> :ok
      event -> record(sandbox, event, extra)
    end
  end

  defp transition_event(:running), do: "started"
  defp transition_event(:paused), do: "paused"
  defp transition_event(:archived), do: "archived"
  defp transition_event(:error), do: "failed"
  defp transition_event(_state), do: nil

  # A simulator host's usage is billed on its own date
  # (`Tuist.Sandboxes.Pricing.simulators_billing_started?/0`), so its
  # events say so.
  def source(%Sandbox{simulator_host: true}), do: "simulator"
  def source(%Sandbox{amp_orb_id: orb_id}) when is_binary(orb_id), do: "amp"
  def source(%Sandbox{agent_environment_id: id}) when not is_nil(id), do: "claude"
  def source(%Sandbox{}), do: "api"
end
