defmodule Tuist.MCP.Events.Publisher do
  @moduledoc false

  alias Tuist.MCP.Events.Catalog
  alias Tuist.MCP.Events.Queue
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.Workers.FanoutWorker
  alias Tuist.Repo

  def publish(name, data, source_id) do
    if Catalog.supported?(name) do
      publish_supported(name, data, source_id)
    else
      {:error, :unsupported_event}
    end
  end

  def publish_batch(_name, [], _target), do: :ok

  def publish_batch(name, entries, target) when is_list(entries) and is_map(target) do
    if Catalog.supported?(name) and active_subscriptions?(name, target) do
      jobs =
        Enum.map(entries, fn {data, source_id} ->
          args = data |> Map.put("event_name", name) |> Map.put("source_id", to_string(source_id))
          {Queue.key(["fanout", name, target, to_string(source_id)]), FanoutWorker.new(args)}
        end)

      Queue.enqueue_fanout(jobs)
    end

    :ok
  end

  defp publish_supported(name, data, source_id) do
    if active_subscriptions?(name, data) do
      enqueue(name, data, source_id)
    else
      :ok
    end
  end

  defp enqueue(name, data, source_id) do
    args = data |> Map.put("event_name", name) |> Map.put("source_id", to_string(source_id))
    key = Queue.key(["fanout", name, Map.take(data, ~w(project_id account_id automation_id)), to_string(source_id)])
    jobs = [{key, FanoutWorker.new(args)}]
    if Map.has_key?(data, "automation_id"), do: Queue.enqueue(jobs), else: Queue.enqueue_fanout(jobs)
  end

  defp active_subscriptions?(name, data) do
    Repo.exists?(Subscription.active_query(name, data, DateTime.utc_now()))
  end
end
