defmodule TuistWeb.Internal.KuraUsageController do
  use TuistWeb, :controller

  alias Boruta.BasicAuth
  alias Boruta.Oauth.Authorization.Client
  alias Tuist.Environment
  alias Tuist.Kura.Identity
  alias Tuist.Kura.ManagedCredentials
  alias Tuist.Kura.SelfHostedClients
  alias Tuist.Kura.Usage

  def create(conn, %{"schema_version" => 1, "events" => events} = params) when is_list(events) do
    with true <- Enum.all?(events, &is_map/1),
         {:ok, evictions} <- optional_list(params, "evictions"),
         {:ok, storage_snapshots} <- optional_list(params, "storage_snapshots") do
      case authorize(conn) do
        {:ok, :unconstrained} ->
          ingest(conn, events, evictions, storage_snapshots, nil)

        # A managed pod's tenant-bound credential keeps the trusted managed
        # ingestion (storage telemetry, origins, demand), but only for its own
        # account: one foreign tenant rejects the whole batch.
        {:ok, {:managed, account}} ->
          handles = Identity.handles(account)

          if events_scoped_to_handles?(events ++ evictions ++ storage_snapshots, handles) do
            {events, evictions, storage_snapshots} =
              Usage.bind_managed_event_ids(account, handles, {events, evictions, storage_snapshots})

            ingest(conn, events, evictions, storage_snapshots, nil)
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "tenant_mismatch"})
          end

        {:ok, {:account, account}} ->
          if events_scoped_to_handles?(events ++ evictions ++ storage_snapshots, Identity.handles(account)) do
            # Storage telemetry from a self-hosted credential is discarded, not
            # persisted: every field in it (region included) is
            # customer-controlled, while claim sizing reads the tables as
            # trusted managed-node signal. Persisting it would let a
            # self-hosted node claiming a governed region resize the account's
            # hosted claim. Usage still ingests, so a node that sends both
            # keeps its metering.
            ingest(conn, events, evictions, storage_snapshots, account)
          else
            conn
            |> put_status(:forbidden)
            |> json(%{error: "tenant_mismatch"})
          end

        {:error, :unauthorized} ->
          conn
          |> put_status(:unauthorized)
          |> json(%{error: "unauthorized"})
      end
    else
      invalid when invalid in [:error, false] ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: "invalid_payload"})
    end
  end

  def create(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "invalid_payload"})
  end

  # Nodes that predate storage telemetry send batches without these keys, so
  # absence is an empty list rather than an error.
  defp optional_list(params, key) do
    case Map.get(params, key, []) do
      list when is_list(list) -> if Enum.all?(list, &is_map/1), do: {:ok, list}, else: :error
      _other -> :error
    end
  end

  defp ingest(conn, events, evictions, storage_snapshots, account) do
    case Usage.ingest_batch(events, evictions, storage_snapshots, account) do
      {:ok, count} ->
        conn
        |> put_status(:accepted)
        |> json(%{accepted: count})

      {:error, :too_many_events} ->
        conn
        |> put_status(:payload_too_large)
        |> json(%{error: "too_many_events"})

      {:error, _reason} ->
        conn
        |> put_resp_header("retry-after", "1")
        |> put_status(:service_unavailable)
        |> json(%{error: "ingestion_unavailable"})
    end
  end

  # A self-hosted credential may only report usage for its own tenant. Rejecting
  # the whole batch on any foreign `tenant_id` keeps a customer's node from
  # attributing traffic or storage telemetry to another account.
  defp events_scoped_to_handles?(events, handles) do
    Enum.all?(events, &(String.downcase(to_string(&1["tenant_id"])) in handles))
  end

  # Mirrors the IntrospectController split: the Tuist-operated control-plane
  # client authorizes through Boruta and ingests unconstrained; a customer
  # self-hosted credential is verified locally and constrained to its account.
  defp authorize(conn) do
    case basic_credentials(conn) do
      {:ok, client_id, client_secret} ->
        cond do
          ManagedCredentials.managed_client_id?(client_id) -> authorize_managed(client_id, client_secret)
          dedicated_kura_client?(client_id) -> authorize_control_plane(client_id, client_secret)
          true -> authorize_self_hosted(client_id, client_secret)
        end

      {:error, :missing_credentials} ->
        {:error, :unauthorized}
    end
  end

  defp authorize_control_plane(client_id, client_secret) do
    case Client.authorize(
           id: client_id,
           source: %{type: "basic", value: client_secret},
           grant_type: "kura_usage"
         ) do
      {:ok, _client} -> {:ok, :unconstrained}
      _ -> {:error, :unauthorized}
    end
  end

  defp authorize_managed(client_id, client_secret) do
    case ManagedCredentials.verify(client_id, client_secret) do
      {:ok, account} -> {:ok, {:managed, account}}
      :error -> {:error, :unauthorized}
    end
  end

  defp authorize_self_hosted(client_id, client_secret) do
    case SelfHostedClients.verify(client_id, client_secret) do
      {:ok, account} -> {:ok, {:account, account}}
      :error -> {:error, :unauthorized}
    end
  end

  defp basic_credentials(conn) do
    with [header | _] <- Plug.Conn.get_req_header(conn, "authorization"),
         {:ok, [client_id, client_secret]} <- BasicAuth.decode(header) do
      {:ok, client_id, client_secret}
    else
      _ -> {:error, :missing_credentials}
    end
  end

  defp dedicated_kura_client?(client_id) do
    Environment.kura_fleet_credential_accepted?() and
      Environment.kura_control_plane_configured?() and
      client_id == Environment.kura_control_plane_client_id()
  end
end
