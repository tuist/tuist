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
          if transition(subscription, :remove) == :removed and subscription.protocol == :extension and
               DateTime.after?(subscription.refresh_before, DateTime.utc_now()) do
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

  defp handle_response({:ok, %{status: 410}}, %{protocol: :legacy} = subscription) do
    transition(subscription, :remove)
    :ok
  end

  defp handle_response({:ok, %{status: status}}, subscription) do
    transition(subscription, :reset)

    case status do
      status when status in 200..299 -> :ok
      410 -> {:discard, :event_rejected}
      413 -> {:discard, :payload_rejected}
      _ -> {:error, {:callback_status, status}}
    end
  end

  defp handle_response({:error, %Req.TransportError{reason: :timeout}}, subscription),
    do: handle_response({:error, :timeout}, subscription)

  defp handle_response({:error, :timeout}, subscription) do
    if transition(subscription, :timeout) in [:removed, :missing], do: :ok, else: {:error, :timeout}
  end

  defp handle_response({:error, :overloaded}, _subscription), do: {:snooze, 5}
  defp handle_response({:error, :invalid_callback_url}, _subscription), do: {:discard, :invalid_callback_url}

  defp handle_response({:error, reason}, subscription) do
    transition(subscription, :reset)
    {:error, reason}
  end

  # Lock only after the callback. A refresh can rotate the encrypted secret
  # without changing the subscription ID or its second-precision deadline.
  defp transition(sent, event) do
    {:ok, result} =
      Repo.transaction(fn ->
        case Repo.one(from s in Subscription, where: s.id == ^sent.id, lock: "FOR UPDATE") do
          nil ->
            :missing

          current when current.refresh_before == sent.refresh_before and current.signing_secret == sent.signing_secret ->
            advance(current, event)

          _ ->
            :refreshed
        end
      end)

    result
  end

  defp advance(subscription, :remove) do
    Repo.delete!(subscription)
    :removed
  end

  defp advance(subscription, :reset) do
    subscription |> Ecto.Changeset.change(consecutive_timeouts: 0, first_timeout_at: nil) |> Repo.update!()
  end

  defp advance(subscription, :timeout) do
    now = DateTime.utc_now(:second)
    first = subscription.first_timeout_at || now
    count = subscription.consecutive_timeouts + 1

    if subscription.protocol == :legacy and count >= 3 and DateTime.diff(now, first) >= 300 do
      advance(subscription, :remove)
    else
      subscription |> Ecto.Changeset.change(consecutive_timeouts: count, first_timeout_at: first) |> Repo.update!()
    end
  end
end
