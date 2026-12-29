defmodule Tuist.Sandboxes.PromExPlugin do
  @moduledoc "Sandbox capacity outcomes, bounded by node and operation; no account or session labels."
  use PromEx.Plugin

  alias Tuist.Environment
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Simulators

  @impl true
  def event_metrics(_opts) do
    [
      Event.build(:sandbox_capacity, [
        counter([:tuist, :sandboxes, :capacity, :operations, :total],
          event_name: [:tuist, :sandboxes, :capacity],
          tags: [:node, :operation, :outcome],
          description: "Sandbox capacity operations by outcome."
        ),
        distribution([:tuist, :sandboxes, :capacity, :duration, :milliseconds],
          event_name: [:tuist, :sandboxes, :capacity],
          measurement: :duration,
          unit: {:native, :millisecond},
          tags: [:node, :operation, :outcome],
          reporter_options: [buckets: [10, 50, 100, 250, 500, 1000, 2500, 5000, 15_000]],
          description: "Sandbox growth admission and reclaim latency."
        ),
        counter([:tuist, :sandboxes, :refusals, :total],
          event_name: [:tuist, :sandboxes, :refused],
          tags: [:platform, :operation],
          description: "Sandbox creates and archive restores that every node refused for room."
        )
      ]),
      Event.build(:sandbox_simulator_creates, [
        counter([:tuist, :sandboxes, :simulators, :creates, :total],
          event_name: [:tuist, :sandboxes, :simulators, :create],
          tags: [:platform, :boot_source, :outcome, :code],
          description:
            "Cloud simulator creates by outcome (ready, failed, refused), error code and boot source (warm, warm_mac, spare, packed, cold, refill)."
        ),
        distribution([:tuist, :sandboxes, :simulators, :create, :duration, :milliseconds],
          event_name: [:tuist, :sandboxes, :simulators, :create],
          measurement: :duration,
          unit: :millisecond,
          tags: [:platform, :boot_source],
          keep: &(&1.outcome == "ready"),
          reporter_options: [
            buckets: [
              500,
              1000,
              2500,
              5000,
              10_000,
              15_000,
              20_000,
              30_000,
              45_000,
              60_000,
              90_000,
              120_000,
              180_000,
              300_000
            ]
          ],
          description: "Time from a cloud simulator create to its simulator being ready."
        )
      ])
    ]
  end

  # One fleet-wide value, overwritten by every poll: a per-node series would
  # keep its last count after the node came back.
  @impl true
  def polling_metrics(opts) do
    [
      Polling.build(
        :tuist_sandboxes_stranded,
        Keyword.get(opts, :poll_rate, to_timeout(minute: 1)),
        {__MODULE__, :publish_stranded, []},
        [
          last_value([:tuist, :sandboxes, :stranded],
            event_name: [:tuist, :sandboxes, :stranded],
            measurement: :count,
            description: "Linux agent sandboxes on nodes whose daemon is away while the Kubernetes Node exists."
          )
        ]
      ),
      Polling.build(
        :tuist_sandboxes_simulator_packing,
        Keyword.get(opts, :poll_rate, to_timeout(minute: 1)),
        {__MODULE__, :publish_simulator_packing, []},
        [
          last_value([:tuist, :sandboxes, :simulators, :hosts],
            event_name: [:tuist, :sandboxes, :simulators, :packing],
            measurement: :hosts,
            tags: [:platform, :pool],
            description: "Hosts holding cloud simulators, by platform and pool (account or warm)."
          ),
          last_value([:tuist, :sandboxes, :simulators, :ready],
            event_name: [:tuist, :sandboxes, :simulators, :packing],
            measurement: :simulators,
            tags: [:platform, :pool],
            description: "Ready cloud simulators on those hosts, by platform and pool (account or warm)."
          )
        ]
      )
    ]
  end

  # Every web pod publishes the same fleet-wide counts; queries take `max`.
  # Each platform and pool publishes, at 0 when empty, so a series does not
  # keep its last count once its hosts are gone.
  def publish_simulator_packing do
    if Environment.web?() do
      counts = Map.new(Simulators.packing(), &{{&1.platform, &1.pool}, &1})

      for platform <- [:ios, :android], pool <- [:account, :warm] do
        %{hosts: hosts, simulators: simulators} = Map.get(counts, {platform, pool}, %{hosts: 0, simulators: 0})

        :telemetry.execute(
          [:tuist, :sandboxes, :simulators, :packing],
          %{hosts: hosts, simulators: simulators},
          %{platform: platform, pool: pool}
        )
      end
    end
  end

  # Only web pods track node presence; any other pod would count every
  # sandbox as stranded. A pod that just booted has not synced presence from
  # its peers either: in production every new web pod's first poll counted
  # all ~50 Linux agent sandboxes (2026-12-12, each rollout), so it publishes
  # nothing until presence had time to arrive.
  @presence_settle_ms to_timeout(minute: 2)

  def publish_stranded(uptime_ms \\ elem(:erlang.statistics(:wall_clock), 0)) do
    if Environment.web?() and uptime_ms >= @presence_settle_ms do
      count = Sandboxes.stranded_sandboxes() |> Map.values() |> Enum.sum()
      :telemetry.execute([:tuist, :sandboxes, :stranded], %{count: count}, %{})
    end
  end
end
