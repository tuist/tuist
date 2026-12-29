defmodule Tuist.Sandboxes.Gemini.Router do
  @moduledoc """
  Routes a leased Gemini Managed Agents interaction to the persistent sandbox
  of its environment: waits for capacity if needed, finds or creates the
  sandbox, resumes it when paused, records the residency, and starts
  `sbx-worker` inside the VM with only the short-lived `lease_token` (never
  the environment key or API key).

  While the sandbox is booting or resuming, a background heartbeat process
  renews the interaction lease every 5 seconds via `Gemini.Client.heartbeat/5`
  so Gemini's 15-second lease TTL never expires during cold start or capacity
  waits. Once `sbx-worker` starts, it attaches to the WebSocket stream and
  takes over in-band heartbeats until the interaction finishes, after which
  the sandbox auto-pauses and persists its disk for the next interaction.
  """

  alias Tuist.Environment
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Gemini.Client
  alias Tuist.Sandboxes.Router, as: SharedRouter

  require Logger

  @default_heartbeat_interval_ms 5_000
  @default_admission_retry_ms 5_000
  @default_handoff_timeout_ms 120_000

  def dispatch(agent_environment, lease, opts \\ [])

  def dispatch(
        %AgentEnvironment{} = agent_environment,
        %{"interaction_id" => interaction_id, "lease_token" => lease_token} = lease,
        opts
      )
      when is_binary(interaction_id) and is_binary(lease_token) do
    worker_id = Keyword.get(opts, :worker_id, "tuist-#{node()}")
    heartbeat_interval_ms = Keyword.get(opts, :heartbeat_interval_ms, @default_heartbeat_interval_ms)
    admission_retry_ms = Keyword.get(opts, :admission_retry_ms, @default_admission_retry_ms)
    handoff_timeout_ms = Keyword.get(opts, :handoff_timeout_ms, @default_handoff_timeout_ms)
    session_id = session_id_for(agent_environment, lease)
    deadline_ms = System.monotonic_time(:millisecond) + handoff_timeout_ms

    with_lease_heartbeat(
      agent_environment,
      worker_id,
      interaction_id,
      lease_token,
      heartbeat_interval_ms,
      fn ->
        with :ok <- await_admission(agent_environment, session_id, deadline_ms, admission_retry_ms),
             {:ok, sandbox, created?} <- SharedRouter.find_or_create_sandbox(agent_environment, session_id),
             {:ok, sandbox} <- Sandboxes.prepare_residency(sandbox, interaction_id, created: created?),
             {:ok, _data} <-
               start_worker(
                 sandbox,
                 worker_environment(agent_environment, lease, sandbox),
                 interaction_id
               ) do
          Logger.info("sandboxes: gemini worker started",
            sandbox_id: sandbox.id,
            node: sandbox.node_name,
            agent_environment_id: agent_environment.id,
            work_id: interaction_id
          )

          :ok
        else
          {:error, reason} ->
            Logger.error("sandboxes: failed to route gemini interaction",
              agent_environment_id: agent_environment.id,
              work_id: interaction_id,
              reason: inspect(reason)
            )

            {:error, reason}
        end
      end
    )
  end

  def dispatch(%AgentEnvironment{} = agent_environment, lease, _opts) do
    Logger.error("sandboxes: malformed gemini lease",
      agent_environment_id: agent_environment.id,
      work_id: is_map(lease) && lease["interaction_id"]
    )

    {:error, :malformed_lease}
  end

  defp session_id_for(%AgentEnvironment{} = agent_environment, _lease) do
    agent_environment.anthropic_environment_id
  end

  defp await_admission(agent_environment, session_id, deadline_ms, retry_ms) do
    case Capacity.admission(agent_environment, session_id) do
      :ok ->
        :ok

      {:error, reason} ->
        remaining_ms = deadline_ms - System.monotonic_time(:millisecond)

        if remaining_ms > 0 do
          receive do
            :lease_cancelled -> {:error, :lease_cancelled}
          after
            min(retry_ms, remaining_ms) ->
              await_admission(agent_environment, session_id, deadline_ms, retry_ms)
          end
        else
          {:error, reason}
        end
    end
  end

  defp check_lease_active do
    receive do
      :lease_cancelled -> {:error, :lease_cancelled}
    after
      0 -> :ok
    end
  end

  defp start_worker(sandbox, env, interaction_id) do
    case check_lease_active() do
      {:error, :lease_cancelled} ->
        _ = Sandboxes.end_residency(sandbox.id, interaction_id)
        {:error, :lease_cancelled}

      :ok ->
        case Sandboxes.start_worker(sandbox, env) do
          {:ok, _data} = ok ->
            ok

          {:error, reason} ->
            _ = Sandboxes.end_residency(sandbox.id, interaction_id)
            {:error, reason}
        end
    end
  end

  # Keeps Gemini's 15-second interaction lease alive while the sandbox boots,
  # resumes, or waits for capacity. Stops as soon as `fun` returns or the
  # caller process exits.
  defp with_lease_heartbeat(agent_environment, worker_id, interaction_id, lease_token, interval_ms, fun)
       when is_integer(interval_ms) and interval_ms > 0 do
    caller = self()
    stop_ref = make_ref()

    # It monitors its caller and stops with it.
    # credo:disable-for-lines:3 Credo.Checks.DisallowUnsupervisedProcesses
    {:ok, heartbeat_pid} =
      Task.start(fn ->
        caller_ref = Process.monitor(caller)

        heartbeat_loop(
          caller,
          caller_ref,
          stop_ref,
          agent_environment,
          worker_id,
          interaction_id,
          lease_token,
          interval_ms
        )
      end)

    try do
      fun.()
    after
      send(heartbeat_pid, {:stop, stop_ref})
    end
  end

  defp with_lease_heartbeat(_agent_environment, _worker_id, _interaction_id, _lease_token, _interval_ms, fun) do
    fun.()
  end

  defp heartbeat_loop(
         caller,
         caller_ref,
         stop_ref,
         agent_environment,
         worker_id,
         interaction_id,
         lease_token,
         interval_ms
       ) do
    receive do
      {:stop, ^stop_ref} ->
        :ok

      {:DOWN, ^caller_ref, :process, ^caller, _reason} ->
        :ok
    after
      interval_ms ->
        case Client.heartbeat(
               agent_environment.anthropic_environment_id,
               agent_environment.environment_key,
               worker_id,
               interaction_id,
               lease_token
             ) do
          {:ok, :renewed} ->
            heartbeat_loop(
              caller,
              caller_ref,
              stop_ref,
              agent_environment,
              worker_id,
              interaction_id,
              lease_token,
              interval_ms
            )

          {:ok, :cancelled} ->
            send(caller, :lease_cancelled)
            :ok

          {:error, reason} ->
            Logger.warning("sandboxes: gemini lease heartbeat failed",
              agent_environment_id: agent_environment.id,
              work_id: interaction_id,
              reason: inspect(reason)
            )

            heartbeat_loop(
              caller,
              caller_ref,
              stop_ref,
              agent_environment,
              worker_id,
              interaction_id,
              lease_token,
              interval_ms
            )
        end
    end
  end

  defp worker_environment(agent_environment, lease, sandbox) do
    env = %{
      "ANTHROPIC_WORK_ID" => lease["interaction_id"],
      "SBX_GEMINI_INTERACTION_ID" => lease["interaction_id"],
      "SBX_GEMINI_LEASE_TOKEN" => lease["lease_token"],
      "SBX_GEMINI_ENVIRONMENT_ID" => session_id_for(agent_environment, lease)
    }

    env =
      if sandbox.platform == :darwin,
        do: Map.put(env, "SBX_WORKDIR", Sandboxes.workspace(sandbox)),
        else: env

    case Environment.gemini_api_url_override() do
      nil -> env
      base_url -> Map.put(env, "SBX_GEMINI_BASE_URL", base_url)
    end
  end
end
