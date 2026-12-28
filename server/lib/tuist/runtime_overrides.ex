defmodule Tuist.RuntimeOverrides do
  @moduledoc """
  The TLS downgrade switches an operator sets in the `<release>-server-overrides`
  ConfigMap (Helm's `server.runtimeOverrides`, read through envFrom). The chart
  never renders that ConfigMap, so a switch outlives every deploy; this module
  is how one is seen: logged at boot and published as
  `tuist_runtime_override_active` (`Tuist.RuntimeOverrides.PromExPlugin`), which
  the **TLS runtime override** alert reads.
  """
  require Logger

  @switches ~w(TUIST_INTERNAL_TLS_CAP TUIST_SHARD_STORAGE_PRIVATE_TLS TUIST_PULSE_TLS_OVERRIDE)
  @event [:tuist, :runtime_override, :state]

  def switches, do: @switches
  def event, do: @event

  @doc "The switches set in `env`, as `{name, value}`."
  def active(env \\ System.get_env()) do
    for name <- @switches, value = env[name], value not in [nil, ""], do: {name, value}
  end

  def log_active(env \\ System.get_env()) do
    for {name, value} <- active(env) do
      Logger.warning("runtime override in effect: #{name}=#{value} (server-overrides ConfigMap)")
    end

    :ok
  end

  @doc "Publishes every switch at 0 or 1, so a cleared switch reads 0 rather than stale."
  def publish(env \\ System.get_env()) do
    set = Map.new(active(env))

    for name <- @switches do
      :telemetry.execute(@event, %{active: if(Map.has_key?(set, name), do: 1, else: 0)}, %{
        switch: name,
        value: Map.get(set, name, "")
      })
    end

    :ok
  end
end
