defmodule Tuist.Runners.QuietHosts do
  @moduledoc """
  Shadow-mode check of a quiet-host preference at macOS dispatch: whether a
  runner polling from a Mac whose other VM slot is running a job should leave
  a young queued job to an idle runner of its pool on a Mac with no running
  job. It only reports what it would decide; dispatch is unchanged.

  A Mac runs two guests, and a job next to a running one shares the host's
  cores and memory bandwidth (runnersbench on 18 December 2026: 47.1 s next to
  a running Speechify job against 34.9 and 38.1 s for the other reps). The
  scheduler places warm runners before jobs exist and cannot tell an idle
  guest from a busy one, so only dispatch can choose between warm runners.

  The rule it reports on, in candidate order: skip as many young jobs (younger
  than `:runner_quiet_host_tolerance_seconds`) as there are other Nodes of the
  pool with an idle runner (`VolumeAffinities.note_idle/2`) and no open runner
  session, then take the next. A job the Node holds cache volumes for
  (`:resident` and `:head_resident` affinity outcomes) is never skipped, and a
  fan-out larger than the quiet idle stock still goes out at once.

  Outcomes, one per committed macOS dispatch:

    * `:not_busy` — no other open session on the polling Node.
    * `:no_quiet_runner` — the Node is busy, but no other Node of the pool has
      an idle runner and no running job.
    * `:resident_kept` — the Node holds the job's cache volumes.
    * `:overdue` — the job is past the tolerance.
    * `:beyond_quiet` — young jobs ahead of it would have used up the quiet
      runners, so this Node would still have taken a job.
    * `:would_defer` — the rule would have left this job to a quiet runner.
    * `:error` — the check failed; dispatch went ahead as always.

  It does not see sandbox sessions on a Node, only runner sessions.
  """
  import Ecto.Query

  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.VolumeAffinities

  require Logger

  @tolerance_seconds 10

  # Every warm runner of a pool polls every two seconds, so the per-Node session
  # counts are read once per pool in that time rather than once per poll.
  @busy_cache_ttl to_timeout(second: 2)

  # A session older than this is billing's clamp, not a running job.
  @max_session_age_seconds 6 * 60 * 60

  @resident_outcomes [:resident, :head_resident]

  @doc """
  The shadow outcome for handing `picked` to a runner on `node_name` of
  `fleet_name`, given the queued `candidates` (oldest first) dispatch chose it
  from and volume affinity's `affinity_outcome`. Never raises.
  """
  def shadow_outcome(fleet_name, node_name, candidates, picked, affinity_outcome)
      when is_binary(fleet_name) and is_binary(node_name) and node_name != "" do
    decide(fleet_name, node_name, candidates, picked, affinity_outcome)
  rescue
    error ->
      Logger.warning("runners: quiet-host shadow check failed", fleet: fleet_name, reason: Exception.message(error))
      :error
  end

  def shadow_outcome(_fleet_name, _node_name, _candidates, _picked, _affinity_outcome), do: :error

  defp decide(fleet_name, node_name, candidates, picked, affinity_outcome) do
    nodes = VolumeAffinities.fleet_node_names(fleet_name)
    busy = busy_counts(fleet_name, nodes)

    cond do
      Map.get(busy, node_name, 0) == 0 ->
        :not_busy

      affinity_outcome in @resident_outcomes ->
        :resident_kept

      VolumeAffinities.head_overdue?(picked, tolerance_seconds()) ->
        :overdue

      true ->
        quiet = quiet_idle_nodes(fleet_name, node_name, nodes, busy)
        young_ahead = young_position(candidates, picked)

        cond do
          quiet == [] ->
            :no_quiet_runner

          young_ahead < length(quiet) ->
            Logger.info("runners: quiet-host shadow would defer",
              fleet: fleet_name,
              node: node_name,
              workflow_job_id: picked.workflow_job_id,
              quiet_nodes: Enum.join(quiet, ",")
            )

            :would_defer

          true ->
            :beyond_quiet
        end
    end
  end

  defp quiet_idle_nodes(fleet_name, node_name, nodes, busy) do
    for node <- nodes,
        node != node_name,
        Map.get(busy, node, 0) == 0,
        VolumeAffinities.idle_node?(fleet_name, node),
        do: node
  end

  # How many young jobs precede `picked` in queue order: the rule skips the
  # first young jobs, one per quiet runner.
  defp young_position(candidates, picked) do
    candidates
    |> Enum.take_while(&(&1.workflow_job_id != picked.workflow_job_id))
    |> Enum.count(&(not VolumeAffinities.head_overdue?(&1, tolerance_seconds())))
  end

  defp busy_counts(_fleet_name, []), do: %{}

  defp busy_counts(fleet_name, nodes) do
    KeyValueStore.get_or_update([:runner_quiet_host_busy, fleet_name], [ttl: @busy_cache_ttl], fn ->
      since = DateTime.add(DateTime.utc_now(), -@max_session_age_seconds, :second)

      from(s in RunnerSession,
        where: is_nil(s.ended_at) and s.node_name in ^nodes and s.started_at >= ^since,
        group_by: s.node_name,
        select: {s.node_name, count(s.id)}
      )
      |> Repo.all()
      |> Map.new()
    end)
  end

  defp tolerance_seconds do
    Application.get_env(:tuist, :runner_quiet_host_tolerance_seconds, @tolerance_seconds)
  end
end
