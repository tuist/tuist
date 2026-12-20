defmodule Tuist.Sandboxes.Workers.GrokBuildPollWorker do
  @moduledoc """
  Serves connected Grok Build pools. The minutely cron enqueues one job per
  enabled integration; each reads its pools' queues every five seconds for
  about 50 seconds and hands each agent to
  `Tuist.Sandboxes.Workers.GrokBuildSessionWorker`:

    * A claimed-but-offline request whose worker is one of Tuist's is a
      follow-up for an agent whose sandbox Tuist paused: Tuist mints a new
      session token for the claim and wakes that sandbox.
    * An unclaimed request is a new agent: Tuist claims it, with a session
      token, for a new worker ID, while `max_sessions` leaves room.

  The room counts the agents that have a session job in flight, so a claim
  whose start is still queued or waiting for a machine counts at once.

  An hourly cron (`sweep: true`) queues each integration's sweep of paused
  sandboxes whose agents were archived meanwhile.
  """
  use Oban.Worker,
    queue: :grok_build,
    max_attempts: 1,
    unique: [period: 120, keys: [:integration_id, :sweep], states: [:available, :scheduled, :executing]]

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes.GrokBuild.Client
  alias Tuist.Sandboxes.GrokBuildIntegration
  alias Tuist.Sandboxes.GrokBuildIntegrations
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.GrokBuildSessionWorker

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"integration_id" => id}} = job) do
    case GrokBuildIntegrations.get_by_id(id) do
      %GrokBuildIntegration{enabled: true, api_key: key} = integration when is_binary(key) ->
        result = poll(integration)
        GrokBuildIntegrations.record_poll(integration, error_message(result))

        if match?({:ok, _}, result) and DateTime.diff(DateTime.utc_now(), job.inserted_at) < 50,
          do: {:snooze, 5},
          else: :ok

      _ ->
        :ok
    end
  end

  # The hourly cron: sweep the paused sandboxes of agents archived meanwhile.
  def perform(%Oban.Job{args: %{"sweep" => true}}) do
    Enum.each(GrokBuildIntegrations.list_enabled(), fn integration ->
      integration |> GrokBuildSessionWorker.new_sweep() |> Oban.insert()
    end)

    :ok
  end

  def perform(_job) do
    Enum.each(GrokBuildIntegrations.list_enabled(), fn integration ->
      %{integration_id: integration.id} |> new() |> Oban.insert()
    end)

    :ok
  end

  @doc "Wakes and claims the agents the integration has room for. Answers how many it handed on."
  def poll(%GrokBuildIntegration{} = integration) do
    busy = busy_agents(integration)

    Enum.reduce_while(GrokBuildIntegrations.pool_names(), {:ok, 0}, fn pool, {:ok, started} ->
      room = integration.max_sessions - MapSet.size(busy) - started

      with true <- room > 0 || {:halt, {:ok, started}},
           {:ok, entries} <- Client.pending_requests(integration.api_key, pool),
           {:ok, more} <- serve(integration, pool, Enum.reject(entries, &MapSet.member?(busy, &1["id"])), room) do
        {:cont, {:ok, started + more}}
      else
        {:halt, _} = halt -> halt
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # Follow-ups first: their person is waiting and their claim lapses.
  defp serve(integration, pool, entries, room) do
    {wakes, fresh} = Enum.split_with(entries, &is_binary(&1["claimedWorkerId"]))

    wakes
    |> Enum.filter(&GrokBuildSessionWorker.own_worker?(integration, &1["claimedWorkerId"]))
    |> Enum.map(&{:wake, &1})
    |> Enum.concat(Enum.map(fresh, &{:claim, &1}))
    |> Enum.reduce_while({:ok, 0}, fn
      _entry, {:ok, started} when started >= room ->
        {:halt, {:ok, started}}

      {action, entry}, {:ok, started} ->
        case handle(action, integration, pool, entry) do
          :started -> {:cont, {:ok, started + 1}}
          :skipped -> {:cont, {:ok, started}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
    end)
  end

  defp handle(:wake, integration, pool, %{"id" => agent_id, "claimedWorkerId" => worker_id}) do
    case sandbox_for_worker(integration, worker_id) do
      # Its sandbox is gone, such as after its retention: free the claim so
      # the agent comes back unclaimed and starts over on a new one.
      nil ->
        _ = Client.release(integration.api_key, agent_id)
        :skipped

      %Sandbox{} ->
        case Client.session_token(integration.api_key, agent_id, worker_id) do
          {:ok, token} -> enqueue(integration, agent_id, worker_id, pool, token)
          {:error, :unauthorized} -> {:error, :unauthorized}
          {:error, reason} -> log_skip("wake", agent_id, reason)
        end
    end
  end

  defp handle(:claim, integration, pool, %{"id" => agent_id}) do
    worker_id = GrokBuildSessionWorker.new_worker_id(integration)

    case Client.claim(integration.api_key, agent_id, worker_id) do
      {:ok, token} ->
        enqueue(integration, agent_id, worker_id, pool, token)

      # Another worker claimed it first.
      {:error, :conflict} ->
        :skipped

      # A key that may read but not claim never serves an agent.
      {:error, :unauthorized} ->
        {:error, :unauthorized}

      # The claim may have gone through with its answer lost, under a worker
      # ID nobody serves: free it so the agent comes back to the queue.
      {:error, reason} ->
        _ = Client.release(integration.api_key, agent_id)
        log_skip("claim", agent_id, reason)
    end
  end

  defp enqueue(integration, agent_id, worker_id, pool, token) do
    case integration |> GrokBuildSessionWorker.new_start(agent_id, worker_id, pool, token) |> Oban.insert() do
      {:ok, %Oban.Job{conflict?: false}} ->
        :started

      # An earlier start of the agent is still running or retrying: hand the
      # agent back rather than hold it with nobody serving it.
      _ ->
        _ = Client.release(integration.api_key, agent_id)
        :skipped
    end
  end

  defp log_skip(action, agent_id, reason) do
    Logger.warning("sandboxes: grok build #{action} failed", agent_id: agent_id, reason: inspect(reason))
    :skipped
  end

  defp sandbox_for_worker(integration, worker_id) do
    Repo.one(
      from(s in Sandbox,
        where:
          s.grok_build_integration_id == ^integration.id and s.grok_build_worker_id == ^worker_id and
            s.state != :deleted
      )
    )
  end

  @doc "The agents of the integration that have a session job in flight."
  def busy_agents(integration) do
    worker = GrokBuildSessionWorker |> to_string() |> String.replace_prefix("Elixir.", "")

    from(j in Oban.Job,
      where:
        j.worker == ^worker and fragment("?->>'integration_id'", j.args) == ^integration.id and
          j.state in ["available", "scheduled", "executing", "retryable"] and
          not is_nil(fragment("?->>'agent_id'", j.args)),
      select: fragment("?->>'agent_id'", j.args),
      distinct: true
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp error_message({:ok, _}), do: nil

  defp error_message({:error, :unauthorized}), do: "Grok Build refused the service account key. It needs the agent scope."

  defp error_message({:error, reason}), do: "Could not reach Grok Build: #{inspect(reason)}"
end
