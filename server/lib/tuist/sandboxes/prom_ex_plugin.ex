defmodule Tuist.Sandboxes.PromExPlugin do
  @moduledoc "Sandbox capacity outcomes, bounded by node and operation; no account or session labels."
  use PromEx.Plugin

  alias Tuist.Environment
  alias Tuist.Sandboxes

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
      )
    ]
  end

  # Only web pods track node presence; any other pod would count every
  # sandbox as stranded.
  def publish_stranded do
    if Environment.web?() do
      count = Sandboxes.stranded_sandboxes() |> Map.values() |> Enum.sum()
      :telemetry.execute([:tuist, :sandboxes, :stranded], %{count: count}, %{})
    end
  end
end
