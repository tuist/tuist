defmodule Tuist.MCP.Events.Subscriptions do
  @moduledoc false

  import Ecto.Query

  alias Tuist.Accounts.User
  alias Tuist.MCP.Events
  alias Tuist.MCP.Events.Callback
  alias Tuist.MCP.Events.Catalog
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.SubscriptionAuthorization
  alias Tuist.Repo

  require Logger

  @default_ttl_ms 7 * 24 * 60 * 60 * 1_000
  @minimum_ttl_ms 60 * 60 * 1_000
  @maximum_ttl_ms 30 * 24 * 60 * 60 * 1_000
  @maximum_subscriptions_per_user 25

  def subscribe(conn, params) do
    result = do_subscribe(conn, params)
    if Events.extension?(params), do: result, else: legacy_result(:subscribe, result)
  end

  defp do_subscribe(conn, %{"name" => name, "arguments" => args, "delivery" => delivery} = params)
       when is_map(args) and is_map(delivery) do
    cond do
      not Catalog.supported?(name) -> {:error, -32_023, "Event not found", %{"kind" => "event"}}
      Events.extension?(params) -> validate_subscription(conn, params, name, args, delivery)
      true -> subscribe_supported(conn, params, name, args, delivery)
    end
  end

  defp do_subscribe(_conn, _params), do: {:error, -32_602, "Invalid event subscription"}

  defp validate_subscription(conn, params, name, args, delivery) do
    cond do
      delivery["mode"] != "webhook" ->
        {:error, -32_026, "Unsupported delivery mode", %{"feature" => "deliveryMode", "value" => delivery["mode"]}}

      not is_binary(delivery["url"]) or not Callback.valid_secret?(delivery["secret"]) ->
        {:error, -32_602, "Invalid callback URL or secret"}

      not valid_url?(delivery["url"]) ->
        {:error, -32_602, "Callback URL must use HTTPS"}

      true ->
        subscribe_supported(conn, params, name, args, delivery)
    end
  end

  defp valid_url?(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  defp subscribe_supported(conn, params, name, args, delivery) do
    with {:ok, user, credential, target} <- SubscriptionAuthorization.authorized_target(conn, name, args),
         %{"mode" => "webhook", "url" => url, "secret" => secret} when is_binary(url) <- delivery,
         true <- Callback.valid_secret?(secret),
         protocol = if(Events.extension?(params), do: :extension, else: :legacy),
         id = subscription_id(user.id, credential, url, name, target, protocol),
         true <- subscription_available?(user.id, id),
         :ok <- verify_endpoint(user.id, url, secret, id, protocol) do
      ttl_ms = requested_ttl(params["ttlMs"])
      refresh_before = DateTime.utc_now() |> DateTime.add(ttl_ms, :millisecond) |> DateTime.truncate(:second)

      attrs =
        credential
        |> Map.merge(target)
        |> Map.merge(%{
          id: id,
          user_id: user.id,
          event_name: name,
          protocol: protocol,
          callback_url: url,
          signing_secret: secret,
          refresh_before: refresh_before
        })

      case save_subscription(attrs) do
        {:ok, :ok} ->
          {:ok,
           %{"id" => id, "refreshBefore" => DateTime.to_iso8601(refresh_before), "cursor" => nil, "truncated" => false}}

        {:error, :limit} ->
          {:error, -32_025, "Subscription limit reached",
           %{"limit" => "subscriptions", "max" => @maximum_subscriptions_per_user}}

        {:error, {:changeset, changeset}} ->
          Logger.error("MCP event subscription could not be saved: #{inspect(changeset.errors)}")
          {:error, -32_603, "Subscription could not be saved"}
      end
    else
      {:error, :invalid_arguments} ->
        {:error, -32_602, "Invalid event arguments"}

      {:error, :invalid_url} ->
        if Events.extension?(params),
          do: {:error, -32_602, "Invalid callback URL"},
          else: {:error, -32_015, "Callback verification failed", %{"reason" => "invalid_url"}}

      {:error, reason}
      when reason in [:connection_refused, :timeout, :tls_error, :http_4xx, :http_5xx, :challenge_failed] ->
        {:error, -32_027, "Callback verification failed", %{"reason" => Atom.to_string(reason)}}

      false ->
        if Events.extension?(params),
          do:
            {:error, -32_025, "Subscription limit reached",
             %{"limit" => "subscriptions", "max" => @maximum_subscriptions_per_user}},
          else: {:error, -32_602, "Invalid or unauthorized event subscription"}

      _ ->
        {:error, -32_024, "Forbidden"}
    end
  end

  def unsubscribe(conn, params) do
    result = do_unsubscribe(conn, params)
    if Events.extension?(params), do: result, else: legacy_result(:unsubscribe, result)
  end

  defp do_unsubscribe(conn, %{"name" => name, "arguments" => args, "delivery" => %{"url" => url}} = params)
       when is_map(args) and is_binary(url) do
    if Catalog.supported?(name),
      do: unsubscribe_supported(conn, name, args, url, if(Events.extension?(params), do: :extension, else: :legacy)),
      else: {:error, -32_023, "Event not found", %{"kind" => "event"}}
  end

  defp do_unsubscribe(_conn, _params), do: {:error, -32_602, "Invalid event subscription"}

  defp unsubscribe_supported(conn, name, args, url, protocol) do
    case SubscriptionAuthorization.authorized_target(conn, name, args) do
      {:ok, user, credential, target} ->
        id = subscription_id(user.id, credential, url, name, target, protocol)

        case Repo.delete_all(from s in Subscription, where: s.id == ^id and s.user_id == ^user.id) do
          {0, _} -> {:error, -32_023, "Subscription not found", %{"kind" => "subscription"}}
          _ -> {:ok, %{}}
        end

      {:error, :invalid_arguments} ->
        {:error, -32_602, "Invalid event arguments"}

      _ ->
        {:error, -32_024, "Forbidden"}
    end
  end

  defp legacy_result(:unsubscribe, {:error, -32_023, _, %{"kind" => "subscription"}}), do: {:ok, %{}}
  defp legacy_result(:unsubscribe, {:error, -32_024, _}), do: {:ok, %{}}
  defp legacy_result(:unsubscribe, {:error, -32_602, "Invalid event arguments"}), do: {:ok, %{}}
  defp legacy_result(_method, {:error, -32_023, _, _}), do: {:error, -32_602, "Invalid event subscription"}
  defp legacy_result(_method, {:error, -32_025, _, _}), do: {:error, -32_602, "Subscription limit reached"}

  defp legacy_result(_method, {:error, -32_027, _, %{"reason" => reason}}) do
    reason =
      case reason do
        reason when reason in ["connection_refused", "tls_error"] -> "unreachable"
        reason when reason in ["http_4xx", "http_5xx"] -> "challenge_failed"
        reason -> reason
      end

    {:error, -32_015, "Callback verification failed", %{"reason" => reason}}
  end

  defp legacy_result(_method, {:error, -32_024, _}), do: {:error, -32_602, "Invalid or unauthorized event subscription"}

  defp legacy_result(_method, {:error, -32_602, "Invalid event arguments"}),
    do: {:error, -32_602, "Invalid or unauthorized event subscription"}

  defp legacy_result(_method, result), do: result

  defp subscription_available?(user_id, id) do
    now = DateTime.utc_now()

    # Replacing a live subscription costs no slot. An expired row awaiting
    # pruning competes for capacity just like a new subscription.
    active_others = from s in Subscription, where: s.user_id == ^user_id and s.refresh_before > ^now and s.id != ^id
    Repo.aggregate(active_others, :count, :id) < @maximum_subscriptions_per_user
  end

  defp verify_endpoint(_user_id, url, secret, id, :legacy), do: Callback.verify(url, secret, id)

  defp verify_endpoint(user_id, url, secret, id, :extension) do
    now = DateTime.utc_now()

    # The encrypted URL cannot be compared in SQL. The per-user cap bounds this
    # scan, and a live row is proof of a successful handshake for this principal.
    verified? =
      Subscription
      |> where([s], s.user_id == ^user_id and s.refresh_before > ^now)
      |> Repo.all()
      |> Enum.any?(&(&1.callback_url == url))

    if verified?, do: :ok, else: Callback.verify(url, secret, id)
  end

  defp save_subscription(attrs) do
    Repo.transaction(fn ->
      Repo.one!(from user in User, where: user.id == ^attrs.user_id, select: user.id, lock: "FOR NO KEY UPDATE")

      if subscription_available?(attrs.user_id, attrs.id) do
        case %Subscription{}
             |> Subscription.changeset(attrs)
             |> Repo.insert(
               on_conflict: {:replace, [:signing_secret, :refresh_before, :updated_at]},
               conflict_target: :id
             ) do
          {:ok, _subscription} -> :ok
          {:error, changeset} -> Repo.rollback({:changeset, changeset})
        end
      else
        Repo.rollback(:limit)
      end
    end)
  end

  defp subscription_id(user_id, credential, url, event_name, target, protocol) do
    credential_id = credential[:oauth_grant_id] || credential[:account_token_id] || credential[:agent_registration_id]

    target_id =
      case target do
        %{automation_id: id} -> "#{target.account_id}:#{target.project_id}:#{id}"
        _ -> target[:project_id] || "account:#{target[:account_id]}"
      end

    identity = "#{user_id}:#{credential_id}:#{url}:#{event_name}:#{target_id}"
    # Preserve existing subscription IDs and isolate extension opt-ins from them.
    identity = if protocol == :legacy, do: identity, else: "ext-events:#{identity}"
    digest = :crypto.hash(:sha256, identity)
    "sub_" <> Base.url_encode64(digest, padding: false)
  end

  defp requested_ttl(ttl) when is_integer(ttl) and ttl > 0, do: ttl |> min(@maximum_ttl_ms) |> max(@minimum_ttl_ms)
  defp requested_ttl(_ttl), do: @default_ttl_ms
end
