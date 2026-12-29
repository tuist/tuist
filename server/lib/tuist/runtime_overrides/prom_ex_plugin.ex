defmodule Tuist.RuntimeOverrides.PromExPlugin do
  @moduledoc """
  `tuist_runtime_override_active{switch,value}`: 1 while a TLS downgrade switch
  is set in the server overrides (`Tuist.RuntimeOverrides`), and
  `tuist_shards_private_tls_healthy{store}`: whether in-cluster callers of a
  shard store use its TLS endpoint (`Tuist.Shards.PrivateTLS`). Both feed the
  **TLS runtime override** alerts (k8s-monitoring/tls-downgrade-alert-rules.json).
  """
  use PromEx.Plugin

  alias Tuist.RuntimeOverrides
  alias Tuist.Shards.PrivateTLS

  @impl true
  def polling_metrics(opts) do
    [
      Polling.build(
        :tuist_runtime_overrides,
        Keyword.get(opts, :poll_rate, to_timeout(minute: 1)),
        {__MODULE__, :publish, []},
        [
          last_value([:tuist, :runtime_override, :active],
            event_name: RuntimeOverrides.event(),
            measurement: :active,
            tags: [:switch, :value],
            description: "1 while a TLS downgrade switch is set in the server overrides ConfigMap."
          ),
          last_value([:tuist, :shards, :private_tls, :healthy],
            event_name: PrivateTLS.state_event(),
            measurement: :healthy,
            tags: [:store],
            description: "1 while in-cluster callers of the shard store use its TLS endpoint."
          )
        ]
      )
    ]
  end

  def publish do
    RuntimeOverrides.publish()
    PrivateTLS.publish_states()
  end
end
