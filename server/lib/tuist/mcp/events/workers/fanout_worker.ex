defmodule Tuist.MCP.Events.Workers.FanoutWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :mcp_events,
    max_attempts: 5

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.MCP.Events.Payload
  alias Tuist.MCP.Events.Queue
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.Workers.DeliveryWorker
  alias Tuist.Projects.Project
  alias Tuist.Repo

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(second: 30)

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    name = Map.get(args, "event_name", "test_case.marked_flaky")
    now = DateTime.utc_now()

    case target(args) do
      nil ->
        :ok

      data ->
        query = Subscription.active_query(name, args, now)
        enqueue_subscriptions(query, name, args["source_id"], Payload.data(name, args, data), now, nil)
    end
  end

  defp enqueue_subscriptions(base_query, name, source_id, data, now, cursor) do
    query = if cursor, do: where(base_query, [s], s.id > ^cursor), else: base_query

    subscriptions = Repo.all(from s in query, order_by: [asc: s.id], limit: 100, select: {s.id, s.protocol})

    case subscriptions do
      [] ->
        :ok

      _ ->
        jobs =
          Enum.map(subscriptions, fn {id, protocol} ->
            identity = if protocol == :legacy, do: "#{id}:#{source_id}", else: "#{name}:#{source_id}"
            event_id = "evt_" <> Base.url_encode64(:crypto.hash(:sha256, identity), padding: false)
            message_id = if protocol == :legacy, do: event_id, else: "msg_event_" <> Ecto.UUID.generate()

            body = %{
              "eventId" => event_id,
              "name" => name,
              "timestamp" => DateTime.to_iso8601(now),
              "data" => data,
              "cursor" => nil
            }

            key = Queue.key(["delivery", id, event_id])

            {key,
             DeliveryWorker.new(%{
               "subscription_id" => id,
               "event_id" => event_id,
               "message_id" => message_id,
               "body" => body
             })}
          end)

        case Queue.enqueue(jobs) do
          :ok ->
            if length(subscriptions) == 100,
              do: enqueue_subscriptions(base_query, name, source_id, data, now, subscriptions |> List.last() |> elem(0)),
              else: :ok

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp target(%{"project_id" => project_id}) do
    case Repo.get(Project, project_id) do
      nil -> nil
      project -> {Repo.preload(project, :account).account.name, project.name}
    end
  end

  defp target(%{"account_id" => account_id}) do
    case Repo.get(Account, account_id) do
      nil -> nil
      account -> account.name
    end
  end
end
