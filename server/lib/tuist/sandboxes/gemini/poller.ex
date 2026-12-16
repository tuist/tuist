defmodule Tuist.Sandboxes.Gemini.Poller do
  @moduledoc """
  One polling loop per enabled Gemini Managed Agents self-hosted environment.

  One instance runs per environment in the whole cluster under a `:global`
  name, matching `Tuist.Sandboxes.Anthropic.Poller`. Every iteration calls
  `POST /v1beta/environments:leaseInteractions` with the environment key.
  Each claimed interaction is dispatched on a supervised task to
  `Tuist.Sandboxes.Gemini.Router.dispatch/3` (which heartbeats the lease
  while the sandbox boots or resumes and then hands off to `sbx-worker`).
  In-flight interaction IDs are tracked so a lease is never dispatched twice.
  """
  use GenServer, restart: :transient

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Gemini.Client
  alias Tuist.Sandboxes.Gemini.Router
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @task_supervisor Tuist.Sandboxes.Gemini.TaskSupervisor
  @default_poll_interval_ms 2_000
  @min_backoff_ms 1_000
  @max_backoff_ms 30_000
  @refresh_interval to_timeout(second: 30)

  def start_link(opts) do
    agent_environment_id = Keyword.fetch!(opts, :agent_environment_id)
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, name(agent_environment_id)))
  end

  def name(agent_environment_id), do: {:global, {__MODULE__, agent_environment_id}}

  def whereis(agent_environment_id) do
    case :global.whereis_name({__MODULE__, agent_environment_id}) do
      :undefined -> nil
      pid -> pid
    end
  end

  def running_agent_environment_ids do
    for {__MODULE__, agent_environment_id} <- :global.registered_names(), do: agent_environment_id
  end

  def worker_id, do: "tuist-#{node()}"

  @impl GenServer
  def init(opts) do
    agent_environment_id = Keyword.fetch!(opts, :agent_environment_id)

    case Sandboxes.get_agent_environment_by_id(agent_environment_id) do
      {:ok, %AgentEnvironment{kind: :gemini_managed_agents, enabled: true} = agent_environment} ->
        Logger.info("sandboxes: gemini poller started",
          agent_environment_id: agent_environment.id,
          environment_id: agent_environment.anthropic_environment_id
        )

        Process.send_after(self(), :refresh, Keyword.get(opts, :refresh_interval, @refresh_interval))

        state = %{
          agent_environment: agent_environment,
          worker_id: Keyword.get(opts, :worker_id, worker_id()),
          backoff_ms: @min_backoff_ms,
          poll_interval_ms: Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms),
          refresh_interval: Keyword.get(opts, :refresh_interval, @refresh_interval),
          in_flight: %{}
        }

        {:ok, state, {:continue, :poll}}

      _ ->
        :ignore
    end
  end

  @impl GenServer
  def handle_continue(:poll, state), do: {:noreply, poll(state)}

  @impl GenServer
  def handle_info(:poll, state), do: {:noreply, poll(state)}

  def handle_info(:refresh, state) do
    case Sandboxes.get_agent_environment_by_id(state.agent_environment.id) do
      {:ok, %AgentEnvironment{kind: :gemini_managed_agents, enabled: true} = agent_environment} ->
        Process.send_after(self(), :refresh, state.refresh_interval)
        {:noreply, %{state | agent_environment: agent_environment}}

      _ ->
        Logger.info("sandboxes: gemini poller stopping, environment removed or disabled",
          agent_environment_id: state.agent_environment.id
        )

        {:stop, :normal, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    in_flight =
      case Enum.find(state.in_flight, fn {_id, task_ref} -> task_ref == ref end) do
        {interaction_id, ^ref} -> Map.delete(state.in_flight, interaction_id)
        nil -> state.in_flight
      end

    {:noreply, %{state | in_flight: in_flight}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp poll(%{agent_environment: agent_environment} = state) do
    # One Gemini self-hosted environment maps to one persistent sandbox, which
    # serves one active interaction residency at a time.
    if map_size(state.in_flight) > 0 or sandbox_busy?(agent_environment) do
      Process.send_after(self(), :poll, state.poll_interval_ms)
      state
    else
      case Client.lease_interactions(
             agent_environment.anthropic_environment_id,
             agent_environment.environment_key,
             state.worker_id,
             max_new_interactions: 1
           ) do
        {:ok, %{leases: [], poll_backoff_ms: server_backoff_ms}} ->
          delay = min(max(state.poll_interval_ms, server_backoff_ms), @max_backoff_ms)
          Process.send_after(self(), :poll, delay)
          %{state | backoff_ms: @min_backoff_ms}

        {:ok, %{leases: leases}} ->
          in_flight = Enum.reduce(leases, state.in_flight, &dispatch_lease(&1, &2, agent_environment, state.worker_id))
          Process.send_after(self(), :poll, state.poll_interval_ms)
          %{state | backoff_ms: @min_backoff_ms, in_flight: in_flight}

        {:error, reason} ->
          Logger.warning("sandboxes: gemini lease poll failed",
            agent_environment_id: agent_environment.id,
            environment_id: agent_environment.anthropic_environment_id,
            reason: inspect(reason),
            backoff_ms: state.backoff_ms
          )

          Process.send_after(self(), :poll, state.backoff_ms)
          %{state | backoff_ms: min(state.backoff_ms * 2, @max_backoff_ms)}
      end
    end
  end

  defp dispatch_lease(%{"interaction_id" => interaction_id} = lease, in_flight, agent_environment, worker_id)
       when is_binary(interaction_id) and interaction_id != "" do
    if Map.has_key?(in_flight, interaction_id) do
      in_flight
    else
      {:ok, pid} =
        Task.Supervisor.start_child(@task_supervisor, fn ->
          Router.dispatch(agent_environment, lease, worker_id: worker_id)
        end)

      ref = Process.monitor(pid)
      Map.put(in_flight, interaction_id, ref)
    end
  end

  defp dispatch_lease(_lease, in_flight, _agent_environment, _worker_id), do: in_flight

  defp sandbox_busy?(%AgentEnvironment{} = agent_environment) do
    case Sandboxes.get_sandbox_for_session(agent_environment.id, agent_environment.anthropic_environment_id) do
      %Sandbox{state: sandbox_state} when sandbox_state in [:creating, :resuming] -> true
      %Sandbox{residency_work_id: work_id} when is_binary(work_id) -> true
      _ -> false
    end
  end
end
