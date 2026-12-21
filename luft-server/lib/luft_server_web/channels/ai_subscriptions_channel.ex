defmodule LuftServerWeb.AISubscriptionsChannel do
  @moduledoc """
  The person's AI subscriptions, live: the join replies with them, and the
  channel pushes `snapshot` with the new list whenever it changes
  (`LuftServer.AISubscriptions.broadcast/1`). Luft stores the subscriptions,
  so every change goes through it. The channel still rechecks the session
  every 15 seconds and leaves once it is gone.
  """
  use Phoenix.Channel

  alias LuftServer.AISubscriptions
  alias LuftServer.Tuist.Scope
  alias LuftServerWeb.ConversationsSocket

  @poll_ms 15_000

  def join("ai_subscriptions", _params, socket) do
    with {:ok, session} <- ConversationsSocket.authenticate(socket),
         # Only while Tuist still lets the person use Luft.
         {:ok, _scope} <- Scope.load(session, session.handle || ""),
         # Subscribe before reading: a change cannot disappear between the two.
         :ok <- Phoenix.PubSub.subscribe(LuftServer.PubSub, AISubscriptions.topic(session)),
         {:ok, index} <- AISubscriptions.index(session) do
      Process.send_after(self(), :poll, @poll_ms)

      {:ok, index, assign(socket, :subscriptions, index)}
    else
      _ -> {:error, %{reason: "not_found"}}
    end
  end

  def handle_in(_event, _payload, socket), do: {:noreply, socket}

  def handle_info({:ai_subscriptions, index}, socket) do
    case ConversationsSocket.authenticate(socket) do
      {:ok, _session} -> {:noreply, show(socket, index)}
      _ -> {:stop, :normal, socket}
    end
  end

  def handle_info(:poll, socket) do
    case ConversationsSocket.authenticate(socket) do
      {:ok, _session} ->
        Process.send_after(self(), :poll, @poll_ms)
        {:noreply, socket}

      _ ->
        {:stop, :normal, socket}
    end
  end

  defp show(socket, index) do
    if index != socket.assigns.subscriptions, do: push(socket, "snapshot", index)
    assign(socket, :subscriptions, index)
  end
end
