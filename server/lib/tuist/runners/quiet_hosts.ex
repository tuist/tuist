defmodule Tuist.Runners.QuietHosts do
  @moduledoc """
  A quiet-host preference at macOS dispatch: a runner polling from a Mac whose
  other VM slot is running a job leaves a young queued job to an idle runner of
  its pool on a Mac with no running job. It is enforced on the pools
  `:runner_quiet_host_enforced_pool_suffixes` names; every other macOS pool
  only reports what it would decide.

  A Mac runs two guests, and a job next to a running one shares the host's
  cores and memory bandwidth (runnersbench on 18 December 2026: 47.1 s next to
  a running Speechify job against 34.9 and 38.1 s for the other reps). The
  scheduler places warm runners before jobs exist and cannot tell an idle
  guest from a busy one, so only dispatch can choose between warm runners.

  The rule, in candidate order: skip as many young jobs (younger than
  `:runner_quiet_host_tolerance_seconds`) as there are quiet Nodes, other
  Nodes of the pool with an idle runner (`VolumeAffinities.note_idle/2`) and no
  open runner session, then take the next. A Mac counts as busy from the moment
  dispatch hands one of its runners a job (`note_dispatched/1`), before its
  session row exists, so the two idle runners of one quiet Mac do not both take
  jobs of the same fan-out. A job this Node holds cache volumes for (`:resident`
  and `:head_resident` affinity outcomes) counts only quiet Nodes that hold them
  too, so it never goes cold to find a quiet Mac, unless all it would lose is a
  cached checkout (`VolumeAffinities.costly_to_miss?/1`). A fan-out larger than
  the quiet idle stock still goes out at once.

  The rule never fills the last `@whole_host_reserve` Macs with no running job.
  The runners controller reserves those at once for a guest that takes a whole
  host (16 vCPU / 48 GB), retiring their idle runners, and holds up to that many
  reservations in parallel (`maxParallelReservations`). A Mac with a running job
  has to drain first, so steering jobs onto empty Macs would otherwise slow the
  16 vCPU pools.

  Outcomes, one per committed macOS dispatch:

    * `:not_busy` — no other open session on the polling Node.
    * `:no_quiet_runner` — the Node is busy, but no other Node of the pool has
      an idle runner and no running job.
    * `:resident_kept` — the Node holds the job's cache volumes and no quiet
      Node does.
    * `:overdue` — the job is past the tolerance.
    * `:beyond_quiet` — young jobs ahead of it use up the quiet runners, so
      this Node takes a job.
    * `:whole_hosts_kept` — a quiet runner is idle, but leaving the job to it
      would take one of the empty Macs kept for whole-host guests.
    * `:would_defer` — the rule would have left this job to a quiet runner
      (not enforced on this pool).
    * `:error` — the check failed; dispatch went ahead as always.

  On an enforced pool a poll that leaves its job to a quiet runner reports
  `:deferred` once per poll, and takes nothing when no job is left.

  It does not see sandbox sessions on a Node, only runner sessions.
  """
  import Ecto.Query

  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.VolumeAffinities

  require Logger

  @tolerance_seconds 10

  # The runnersbench pool (account lockyer-labs), where a busy neighbour cost
  # the 18 and 21 December 2026 runs 4 to 6 s.
  @enforced_pool_suffixes ["-b27-macos-27"]

  # Every warm runner of a pool polls every two seconds, so the per-Node session
  # counts are read once per pool in that time rather than once per poll.
  @busy_cache_ttl to_timeout(second: 2)

  # A session older than this is billing's clamp, not a running job.
  @max_session_age_seconds 6 * 60 * 60

  @resident_outcomes [:resident, :head_resident]

  # Covers a claim's session insert and the busy counts' cache, which on
  # 23 December 2026 let a quiet Mac's second runner take a second rep of the
  # same fan-out a second after its first.
  @dispatched_ttl to_timeout(second: 15)

  # Empty Macs the rule leaves for whole-host guests: the runners controller's
  # `maxParallelReservations` (infra/runners-controller/controllers/reservation.go).
  @whole_host_reserve 3

  @doc """
  What to hand a runner on `node_name` of `fleet_name`, given the queued
  `candidates` (oldest first), the one volume affinity `picked` and its
  `affinity_outcome`. Returns `{:ok, candidate, outcome}`, or `:defer` when an
  enforced pool leaves every young job to quiet runners. Never raises.
  """
  def decide(fleet_name, node_name, candidates, picked, affinity_outcome)
      when is_binary(fleet_name) and is_binary(node_name) and node_name != "" do
    case outcome(fleet_name, node_name, candidates, picked, affinity_outcome) do
      {:would_defer, quiet_count} ->
        if enforced?(fleet_name),
          do: next_beyond_quiet(candidates, quiet_count),
          else: {:ok, picked, :would_defer}

      outcome ->
        {:ok, picked, outcome}
    end
  rescue
    error ->
      Logger.warning("runners: quiet-host check failed", fleet: fleet_name, reason: Exception.message(error))
      {:ok, picked, :error}
  end

  def decide(_fleet_name, _node_name, _candidates, picked, _affinity_outcome), do: {:ok, picked, :error}

  @doc """
  Records that dispatch handed a runner on `node_name` a job, so the Mac counts
  as busy until its runner session shows up in the busy counts.
  """
  def note_dispatched(node_name) when is_binary(node_name) and node_name != "" do
    KeyValueStore.put(dispatched_key(node_name), true, ttl: @dispatched_ttl, persist_across_deployments: true)
    :ok
  end

  def note_dispatched(_node_name), do: :ok

  defp dispatched?(node_name), do: KeyValueStore.get(dispatched_key(node_name), persist_across_deployments: true) == true

  defp dispatched_key(node_name), do: [:runner_quiet_host_dispatched, node_name]

  defp busy?(busy, node_name), do: Map.get(busy, node_name, 0) > 0 or dispatched?(node_name)

  defp outcome(fleet_name, node_name, candidates, picked, affinity_outcome) do
    nodes = VolumeAffinities.fleet_node_names(fleet_name)
    busy = busy_counts(fleet_name, nodes)

    cond do
      not busy?(busy, node_name) ->
        :not_busy

      VolumeAffinities.head_overdue?(picked, tolerance_seconds()) ->
        :overdue

      true ->
        busy_outcome(fleet_name, node_name, nodes, busy, candidates, picked, affinity_outcome)
    end
  end

  defp busy_outcome(fleet_name, node_name, nodes, busy, candidates, picked, affinity_outcome) do
    resident = affinity_outcome in @resident_outcomes and VolumeAffinities.costly_to_miss?(picked)
    quiet = quiet_idle_nodes(fleet_name, node_name, nodes, busy, picked, resident)
    empty_hosts = Enum.count(nodes, &(Map.get(busy, &1, 0) == 0))
    usable = min(length(quiet), empty_hosts - @whole_host_reserve)
    young_ahead = young_position(candidates, picked)

    cond do
      quiet == [] and resident ->
        :resident_kept

      quiet == [] ->
        :no_quiet_runner

      young_ahead >= length(quiet) ->
        :beyond_quiet

      young_ahead >= usable ->
        :whole_hosts_kept

      true ->
        Logger.info("runners: quiet-host would defer",
          fleet: fleet_name,
          node: node_name,
          workflow_job_id: picked.workflow_job_id,
          quiet_nodes: Enum.join(quiet, ",")
        )

        {:would_defer, usable}
    end
  end

  # The first young job past the ones left to quiet runners. Overdue jobs are
  # never left, and queue order puts them first.
  defp next_beyond_quiet(candidates, quiet_count) do
    {overdue, young} = Enum.split_with(candidates, &VolumeAffinities.head_overdue?(&1, tolerance_seconds()))

    case overdue ++ Enum.drop(young, quiet_count) do
      [candidate | _] -> {:ok, candidate, :beyond_quiet}
      [] -> :defer
    end
  end

  defp quiet_idle_nodes(fleet_name, node_name, nodes, busy, picked, resident) do
    for node <- nodes,
        node != node_name,
        Map.get(busy, node, 0) == 0,
        VolumeAffinities.idle_node?(fleet_name, node),
        not resident or VolumeAffinities.holds_candidate?(fleet_name, node, picked),
        not dispatched?(node),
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

  defp enforced?(fleet_name) do
    :tuist
    |> Application.get_env(:runner_quiet_host_enforced_pool_suffixes, @enforced_pool_suffixes)
    |> Enum.any?(&String.ends_with?(fleet_name, &1))
  end

  defp tolerance_seconds do
    Application.get_env(:tuist, :runner_quiet_host_tolerance_seconds, @tolerance_seconds)
  end
end
