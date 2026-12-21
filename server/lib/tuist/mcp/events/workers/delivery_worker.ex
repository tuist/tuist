defmodule Tuist.MCP.Events.Workers.DeliveryWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :mcp_events,
    max_attempts: 7

  import Ecto.Query

  alias Tuist.MCP.Events.Callback
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.SubscriptionAuthorization
  alias Tuist.Repo

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(second: 10)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"subscription_id" => id, "event_id" => event_id, "body" => body} = args}) do
    case Repo.get(Subscription, id) do
      nil ->
        :ok

      subscription ->
        if SubscriptionAuthorization.authorized?(subscription) do
          # Keep the identity of deliveries already queued before message IDs
          # were separated from event IDs, including any retries in flight.
          deliver(subscription, Map.get(args, "message_id", event_id), body)
        else
          delete_subscription(subscription.id)

          if subscription.protocol == :extension and DateTime.after?(subscription.refresh_before, DateTime.utc_now()) do
            Callback.post(
              subscription.callback_url,
              subscription.signing_secret,
              subscription.id,
              "msg_terminated_" <> Ecto.UUID.generate(),
              JSON.encode!(%{"type" => "terminated", "error" => %{"code" => -32_024, "message" => "Forbidden"}})
            )
          end

          :ok
        end
    end
  end

  defp deliver(%{automation_id: id, event_name: name} = subscription, event_id, body) when not is_nil(id) do
    case body do
      %{"name" => ^name, "data" => %{"automation_id" => ^id}} -> post(subscription, event_id, body)
      _ -> {:discard, :invalid_target}
    end
  end

  defp deliver(subscription, event_id, body), do: post(subscription, event_id, body)

  defp post(subscription, event_id, body) do
    encoded = JSON.encode!(body)

    if byte_size(encoded) > 262_144 do
      {:discard, :payload_too_large}
    else
      result = Callback.post(subscription.callback_url, subscription.signing_secret, subscription.id, event_id, encoded)
      handle_response(result, subscription)
    end
  end

  defp handle_response({:ok, %{status: status}}, subscription) when status in 200..299 do
    reset_timeouts(subscription.id)
    :ok
  end

  defp handle_response({:ok, %{status: 410}}, %{protocol: :legacy} = subscription),
    do: delete_subscription(subscription.id)

  defp handle_response({:ok, %{status: 410}}, _subscription), do: {:discard, :event_rejected}
  defp handle_response({:ok, %{status: 413}}, _subscription), do: {:discard, :payload_rejected}
  defp handle_response({:ok, %{status: status}}, _subscription), do: {:error, {:callback_status, status}}

  defp handle_response({:error, :timeout}, subscription) do
    {_, attempts} =
      Repo.update_all(
        from(s in Subscription,
          where: s.id == ^subscription.id,
          select: {s.consecutive_timeouts, s.first_timeout_at},
          update: [
            inc: [consecutive_timeouts: 1],
            set: [first_timeout_at: fragment("COALESCE(first_timeout_at, CURRENT_TIMESTAMP)")]
          ]
        ),
        []
      )

    if subscription.protocol == :legacy and
         Enum.any?(attempts, fn {count, first_at} ->
           count >= 3 and DateTime.diff(DateTime.utc_now(), first_at, :second) >= 300
         end) do
      delete_subscription(subscription.id)
    else
      {:error, :timeout}
    end
  end

  defp handle_response({:error, :overloaded}, _subscription), do: {:snooze, 5}
  defp handle_response({:error, :invalid_callback_url}, _subscription), do: {:discard, :invalid_callback_url}
  defp handle_response({:error, reason}, _subscription), do: {:error, reason}

  defp reset_timeouts(id) do
    Repo.update_all(from(s in Subscription, where: s.id == ^id),
      set: [consecutive_timeouts: 0, first_timeout_at: nil]
    )
  end

  defp delete_subscription(id) do
    Repo.delete_all(from s in Subscription, where: s.id == ^id)
    :ok
  end
end
