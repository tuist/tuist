defmodule Tuist.Kura.AnalyticsSigning do
  @moduledoc """
  The keys the Kura analytics webhooks (`/webhooks/cache`, `/webhooks/bazel-*`
  and the rest mounted in `TuistWeb.Endpoint`) accept a signature from.

  Every managed Kura pod signs with one fleet-wide key, so a key read off any
  pod signs events into every account's projects. With managed credentials on
  (`kuraController.managedCredentials.enabled`), the Kura controller gives each
  pod `tenant_key/2` of its own tenant instead, and a body verifies against the
  tenant key of the one account it names. The fleet keys
  (`Tuist.Environment.cache_webhook_secrets/0`) stay accepted until
  `TUIST_KURA_ANALYTICS_TENANT_KEYS_ONLY` is set, so pods without a tenant key
  and self-hosted nodes keep reporting. Each verified request is counted by
  which kind of key signed it (`tuist_kura_analytics_webhooks_verified_count`):
  set the flag only once `key="fleet"` stays at zero, because Kura retries a
  refused batch indefinitely.

  Each request's log line also names the fleet key it was signed with, or its
  tenant key derived from (`webhook_key_id`, such as `fleet/cache_api_key` or
  `tenant/kura:1a2b3c4d5e6f`): `cache_api_key` for the legacy cache service's
  `CACHE_API_KEY`, otherwise the first 12 hex digits of the key's SHA-256.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Kura.Identity
  alias Tuist.Repo

  # The Kura controller derives each pod's key the same way from the
  # instance's tenant ID (`Identity.tenant_id/1`); keep the two in step.
  @context "tuist.kura.analytics-signing-key.v1:"

  # Kura forwards whichever spelling each client used (any letter case of the
  # current name, an older name around a rename, or the tenant ID), so one
  # account's batch can carry several. Handles are compared case-insensitively,
  # as the reservations are.
  @max_handles 32

  def tenant_key(fleet_key, tenant_id) when is_binary(fleet_key) and is_binary(tenant_id) do
    :hmac
    |> :crypto.mac(:sha256, fleet_key, @context <> tenant_id)
    |> Base.url_encode64(padding: false)
  end

  @doc """
  The `TuistWeb.Plugs.WebhookPlug` secret resolver: labelled tenant keys of the
  account the body names, then the fleet keys unless tenant keys are required.
  """
  def webhook_secrets(%Plug.Conn{body_params: params}) do
    fleet_keys = Environment.cache_webhook_secrets()
    legacy = legacy_key()

    tenant_keys =
      case fleet_keys != [] and named_account(params) do
        account when is_map(account) ->
          tenant = Identity.tenant_id(account)
          Enum.map(fleet_keys, &{"tenant", tenant_key(&1, tenant), "tenant/" <> key_id(&1, legacy)})

        _ ->
          []
      end

    if Environment.kura_analytics_tenant_keys_only?() do
      tenant_keys
    else
      tenant_keys ++ Enum.map(fleet_keys, &{"fleet", &1, "fleet/" <> key_id(&1, legacy)})
    end
  end

  defp legacy_key do
    case Environment.cache_api_key() do
      key when is_binary(key) -> String.trim(key)
      _ -> nil
    end
  end

  # Trimmed, as Kura's keys are, so a stored value with stray whitespace still
  # reads as the legacy key.
  defp key_id(fleet_key, legacy) do
    if String.trim(fleet_key) == legacy do
      "cache_api_key"
    else
      "kura:" <> (:sha256 |> :crypto.hash(fleet_key) |> Base.encode16(case: :lower) |> binary_part(0, 12))
    end
  end

  # The handlers write into the projects of whichever account each
  # `account_handle` names, interpolated into "account/project" and matched
  # exactly against `account_handle_reservations`
  # (`Tuist.Projects.projects_by_full_handles/1`). A tenant key may cover the
  # body only when the handles it carries, top-level or in `events`, resolve to
  # one account.
  #
  # This runs before the signature is checked, so anything other than a few
  # plain string handles, which is all Kura sends, gets no tenant key and no
  # query.
  defp named_account(params) do
    with {:ok, handles} <- account_handles(params),
         [account] <-
           Repo.all(
             from(r in "account_handle_reservations",
               join: a in Account,
               on: a.id == r.account_id,
               where: r.name in ^handles,
               distinct: true,
               select: %{name: a.name, kura_tenant_id: a.kura_tenant_id}
             )
           ) do
      account
    else
      _ -> nil
    end
  end

  # A missing handle interpolates to "" in the handlers, which no account
  # reserves.
  defp account_handles(params) when is_map(params) do
    events =
      case Map.get(params, "events") do
        events when is_list(events) -> for %{} = event <- events, do: Map.get(event, "account_handle")
        _ -> []
      end

    handles = Enum.reject([Map.get(params, "account_handle") | events], &is_nil/1)

    with true <- Enum.all?(handles, &plain_handle?/1),
         handles = handles |> Enum.map(&String.downcase/1) |> Enum.uniq(),
         true <- length(handles) in 1..@max_handles do
      {:ok, handles}
    else
      _ -> :error
    end
  end

  defp account_handles(_params), do: :error

  defp plain_handle?(handle),
    do:
      is_binary(handle) and byte_size(handle) in 1..255 and String.valid?(handle) and not String.contains?(handle, <<0>>)
end
