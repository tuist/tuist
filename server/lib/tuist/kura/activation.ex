defmodule Tuist.Kura.Activation do
  @moduledoc """
  Authenticates the shared wildcard gateway's first cache request and starts
  managed capacity immediately. Only regional managed URLs leave this boundary;
  the original request is still authorized by Kura before accessing artifacts.
  """
  alias Tuist.Billing
  alias Tuist.Environment
  alias Tuist.Kura
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Lifecycle
  alias Tuist.Kura.Origins
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Regions
  alias Tuist.Kura.Registrations
  alias Tuist.Kura.StableEndpoint
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker
  alias Tuist.OAuth.Introspection

  @doc """
  `write: true` when the gateway marked the request as a cache write. Only a
  write cancels an `:unused` drain; reads during it, and every request once a
  drain is past teardown, answer `{:error, :not_found}` (a cache miss) instead
  of `:pending`, because nothing provisions for the account until the drain
  resolves and each `202` makes the gateway poll again.
  """
  def resolve(host, token, opts \\ [])

  def resolve(host, token, opts) when is_binary(host) and is_binary(token) do
    with true <- Environment.tuist_hosted?(),
         {:ok, handle} <- account_handle(host),
         # A cache token issued before its organization was deleted still carries
         # grants for the account, which must not get an instance again.
         %{organization_deleted_at: nil} = account <- Identity.account_for_handle(handle),
         true <- handle in Identity.client_handles(account),
         {:authenticated, %{active: true} = identity} <- {:authenticated, Introspection.token_response(token)},
         {:billing, false} <- {:billing, payment_required?(identity, account)},
         %{active: true, cache_grants: grants} <- Introspection.token_response(token, account),
         true <- has_grants?(grants) do
      activate(account, identity, Keyword.get(opts, :write, false))
    else
      {:authenticated, _} -> {:error, :unauthorized}
      {:billing, true} -> {:error, :payment_required}
      _ -> {:error, :forbidden}
    end
  end

  def resolve(_host, _token, _opts), do: {:error, :unauthorized}

  defp activate(account, identity, write?) do
    cond do
      Billing.cache_access_blocked?(account) -> {:error, :payment_required}
      account.custom_cache_endpoints_enabled or Registrations.list_endpoints(account) != [] -> {:error, :conflict}
      true -> route(account, Origins.value(Map.get(identity, :cache_origin)), write?)
    end
  end

  defp route(account, origin, write?) do
    servers = Kura.managed_cache_endpoints(account, origin)
    hold = if servers == [], do: Lifecycle.activation_hold(account.id)

    if hold == :teardown or (hold == :unused and not write?) do
      Demand.record(account.id, origin, traffic: true)
      {:error, :not_found}
    else
      route(account, origin, servers, hold)
    end
  end

  defp route(account, origin, servers, hold) do
    desired = PlacerRegions.serving_regions(account, Enum.map(servers, & &1.region))
    host = StableEndpoint.host(account)
    endpoints = Enum.filter(servers, &eligible?(&1, desired, host))
    kick? = servers == [] and Demand.instance_expected?(account) and Demand.claim_provision_kick(account.id)
    # A request the gateway admitted is a client about to move bytes, so it
    # counts as traffic and returns even an instance held as `:idle`.
    Demand.record(account.id, origin, persist_origin: kick?, traffic: true)
    if kick?, do: {:ok, _job} = ProvisionOnDemandWorker.enqueue(account, traffic: true)
    if kick? and hold == :unused, do: :ok = Lifecycle.record_unused_drain_upload(account.id)

    case endpoints do
      [%{url: url} | _] when is_binary(url) -> {:ok, url}
      _ -> :pending
    end
  end

  defp eligible?(server, desired, host) do
    server.move_phase == :none and server.region in desired and
      StableEndpoint.supported?(Regions.get(server.region)) and StableEndpoint.ready?(server, host)
  end

  defp account_handle(host) do
    suffix =
      case Environment.env() do
        :prod -> ".cache.tuist.dev"
        :can -> "-canary.cache.tuist.dev"
        :stag -> "-staging.cache.tuist.dev"
        _ -> nil
      end

    if suffix && String.ends_with?(host, suffix) do
      handle = String.replace_suffix(host, suffix, "")

      if Regex.match?(~r/\A[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?\z/, handle) and
           not StableEndpoint.reserved_handle?(handle) do
        {:ok, handle}
      else
        :error
      end
    else
      :error
    end
  end

  # Billing removes grants. Verified refusal claims may explain a denial even
  # with empty grants, but must never become permission to route or provision.
  defp payment_required?(identity, account) do
    handle = String.downcase(account.name)
    Enum.any?(Map.get(identity, :cache_payment_required, []), &(String.downcase(&1) == handle))
  end

  defp has_grants?(grants) do
    Enum.any?(["account", "project"], fn kind ->
      Enum.any?(["read", "write"], &(get_in(grants, [kind, &1]) not in [nil, []]))
    end)
  end
end
