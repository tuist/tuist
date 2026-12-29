defmodule Tuist.Shards.PrivateTLS do
  @moduledoc """
  Whether a shard storage target's in-cluster TLS endpoint
  (`private_tls_endpoint`) answers, so in-cluster callers move to TLS while it
  does and stay on the plaintext endpoint otherwise.

  Every web pod probes each target with a signed HEAD on its bucket every 30
  seconds. A target turns healthy after two passing probes in a row, or at
  once when the client refuses its certificate or host name, which is what an
  interceptor causes. Healthy is final for the pod's life: a later failure,
  a refused certificate or a dropped connection alike, leaves callers on TLS
  to fail until the endpoint answers again, so neither an interceptor nor an
  on-path attacker who drops TLS moves them to plaintext. Every change of
  state and every failure while healthy is logged; the state is published as
  `tuist_shards_private_tls_healthy`, which the **TLS runtime override**
  alerts read.

  `TUIST_SHARD_STORAGE_PRIVATE_TLS=off` keeps every caller on plaintext without
  a deploy (set it in the server overrides and restart the server); it is
  reported as a runtime override (`Tuist.RuntimeOverrides`).
  """
  use GenServer

  alias Tuist.Environment
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage

  require Logger

  @interval to_timeout(second: 30)
  @passes_needed 2
  @state_event [:tuist, :shards, :private_tls, :state]

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def healthy?(id) do
    System.get_env("TUIST_SHARD_STORAGE_PRIVATE_TLS") != "off" and :persistent_term.get({__MODULE__, id}, false)
  end

  def state_event, do: @state_event

  @doc "Publishes every probed target's state, for the polling gauge."
  def publish_states do
    for {id, %{"private_tls_endpoint" => endpoint}} <- Environment.shard_storage_targets(), is_binary(endpoint) do
      :telemetry.execute(@state_event, %{healthy: if(healthy?(id), do: 1, else: 0)}, %{store: id})
    end
  end

  @impl true
  def init(_opts) do
    send(self(), :probe)
    {:ok, %{}}
  end

  @impl true
  def handle_info(:probe, passes) do
    passes =
      for {id, %{"private_tls_endpoint" => endpoint} = config} <- Environment.shard_storage_targets(),
          is_binary(endpoint),
          into: %{} do
        was_healthy? = :persistent_term.get({__MODULE__, id}, false)

        {count, healthy?} =
          case probe(id, config) do
            :ok ->
              count = Map.get(passes, id, 0) + 1
              {count, was_healthy? or count >= @passes_needed}

            {:error, :tls_refused, reason} ->
              Logger.error(
                "shard storage #{id}: TLS endpoint #{endpoint} failed verification, keeping callers off plaintext: #{inspect(reason)}"
              )

              {0, true}

            {:error, reason} ->
              if was_healthy?, do: log_failing(id, endpoint, reason)
              {0, was_healthy?}
          end

        publish(id, endpoint, was_healthy?, healthy?)
        {id, count}
      end

    Process.send_after(self(), :probe, @interval)
    {:noreply, passes}
  end

  defp probe(id, config) do
    with {:ok, target} <- ShardStorage.tls_target(id, config),
         {:error, reason} <- Storage.probe(target) do
      if tls_refused?(reason), do: {:error, :tls_refused, reason}, else: {:error, reason}
    else
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # OTP's ssl client reports every handshake it refused, a certificate chain or
  # host name that did not verify included, as {:tls_alert, _}, however deep
  # the HTTP client and ExAws wrap it.
  defp tls_refused?({:tls_alert, _}), do: true
  defp tls_refused?(%{__exception__: true, reason: reason}), do: tls_refused?(reason)
  defp tls_refused?(%{} = map), do: map |> Map.values() |> Enum.any?(&tls_refused?/1)
  defp tls_refused?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.any?(&tls_refused?/1)
  defp tls_refused?(list) when is_list(list), do: Enum.any?(list, &tls_refused?/1)
  defp tls_refused?(_), do: false

  defp log_failing(id, endpoint, reason) do
    Logger.warning(
      "shard storage #{id}: TLS endpoint #{endpoint} stopped answering, keeping callers off plaintext: #{inspect(reason)}"
    )
  end

  # Writing a :persistent_term triggers a global GC, so only on change.
  defp publish(id, endpoint, was_healthy?, healthy?) do
    if was_healthy? != healthy? do
      if healthy?, do: Logger.info("shard storage #{id}: TLS endpoint #{endpoint} healthy, callers move to TLS")
      :persistent_term.put({__MODULE__, id}, healthy?)
    end
  end
end
