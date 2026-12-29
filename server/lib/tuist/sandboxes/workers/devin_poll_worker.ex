defmodule Tuist.Sandboxes.Workers.DevinPollWorker do
  @moduledoc """
  Serves connected Devin outposts. The minutely cron enqueues one job per
  enabled integration; each polls its outposts' pending sessions every five
  seconds for about 50 seconds, claims as many as `max_sessions` leaves room
  for, and hands each claim to `Tuist.Sandboxes.Workers.DevinSessionWorker`.

  The room counts the sessions Devin says Tuist holds claimed, so a claim
  whose start is still queued or waiting for a machine counts at once.
  """
  use Oban.Worker,
    queue: :devin,
    max_attempts: 1,
    unique: [period: 120, keys: [:integration_id], states: [:available, :scheduled, :executing]]

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegration
  alias Tuist.Sandboxes.DevinIntegrations
  alias Tuist.Sandboxes.Workers.DevinSessionWorker

  require Logger

  # A session whose start ran this recently is left in the queue: one that
  # could not start, such as when no Mac is free, would otherwise be claimed
  # and handed back every poll.
  @start_cooldown_seconds 60

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"integration_id" => id}} = job) do
    case DevinIntegrations.get_by_id(id) do
      %DevinIntegration{enabled: true, api_token: token} = integration when is_binary(token) ->
        # Its sessions sign in to Tuist by organization; a failure retries next poll.
        _ = DevinIntegrations.ensure_org_id(integration)
        result = poll(integration)
        DevinIntegrations.record_poll(integration, error_message(result))

        if match?({:ok, _}, result) and DateTime.diff(DateTime.utc_now(), job.inserted_at) < 50,
          do: {:snooze, 5},
          else: :ok

      _ ->
        :ok
    end
  end

  def perform(_job) do
    Enum.each(DevinIntegrations.list_enabled(), fn integration ->
      %{integration_id: integration.id} |> new() |> Oban.insert()
    end)

    :ok
  end

  @doc "Claims the pending sessions the integration has room for. Answers how many it claimed."
  def poll(%DevinIntegration{} = integration) do
    with {:ok, held} <- held_sessions(integration) do
      room = integration.max_sessions - held

      Enum.reduce_while(DevinIntegrations.outposts(integration), {:ok, 0}, fn outpost_id, {:ok, claimed} ->
        with true <- claimed < room || {:halt, {:ok, claimed}},
             {:ok, entries} <- Client.devins(integration.api_token, %{outpost: outpost_id, phase: "pending"}),
             {:ok, more} <- claim(integration, outpost_id, entries, room - claimed) do
          {:cont, {:ok, claimed + more}}
        else
          {:halt, _} = halt -> halt
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp held_sessions(integration) do
    acceptor_id = DevinIntegrations.acceptor_id(integration)

    Enum.reduce_while(DevinIntegrations.outposts(integration), {:ok, 0}, fn outpost_id, {:ok, count} ->
      case Client.devins(integration.api_token, %{outpost: outpost_id, phase: "claimed", acceptor_id: acceptor_id}) do
        {:ok, entries} -> {:cont, {:ok, count + length(entries)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp claim(integration, outpost_id, entries, room) do
    acceptor_id = DevinIntegrations.acceptor_id(integration)

    entries
    |> Enum.reject(&recently_started?(integration, Client.session_id(&1)))
    |> Enum.take(room)
    |> Enum.reduce_while({:ok, 0}, fn entry, {:ok, claimed} ->
      session_id = Client.session_id(entry)

      case Client.claim(integration.api_token, session_id, acceptor_id) do
        {:ok, %{"status" => %{"connect_token" => token, "gateway_url" => gateway}} = entry}
        when is_binary(token) and is_binary(gateway) ->
          platform = DevinIntegrations.platform(integration, outpost_id)

          case integration |> DevinSessionWorker.new_start(entry, platform) |> Oban.insert() do
            {:ok, %Oban.Job{conflict?: false}} ->
              {:cont, {:ok, claimed + 1}}

            # An earlier start of the session is still running or retrying:
            # hand the session back rather than hold it with nobody serving it.
            _ ->
              Client.release(integration.api_token, session_id, acceptor_id)
              {:cont, {:ok, claimed}}
          end

        {:ok, _entry} ->
          Logger.warning("sandboxes: devin claim carried no gateway connection", session_id: session_id)
          Client.release(integration.api_token, session_id, acceptor_id)
          {:cont, {:ok, claimed}}

        # Another worker claimed it first.
        {:error, :conflict} ->
          {:cont, {:ok, claimed}}

        # A token that may read but not claim never serves a session.
        {:error, :unauthorized} ->
          {:halt, {:error, :unauthorized}}

        {:error, reason} ->
          Logger.warning("sandboxes: devin claim failed", session_id: session_id, reason: inspect(reason))
          {:cont, {:ok, claimed}}
      end
    end)
  end

  defp recently_started?(integration, session_id) do
    since = DateTime.add(DateTime.utc_now(), -@start_cooldown_seconds)
    worker = DevinSessionWorker |> to_string() |> String.replace_prefix("Elixir.", "")

    Repo.exists?(
      from(j in Oban.Job,
        where:
          j.worker == ^worker and fragment("?->>'phase'", j.args) == "start" and
            fragment("?->>'integration_id'", j.args) == ^integration.id and
            fragment("?->>'session_id'", j.args) == ^session_id and j.attempted_at > ^since
      )
    )
  end

  defp error_message({:ok, _}), do: nil
  defp error_message({:error, :unauthorized}), do: "Devin refused the service user's token. It needs Outposts write."
  defp error_message({:error, reason}), do: "Could not reach Devin: #{inspect(reason)}"
end
