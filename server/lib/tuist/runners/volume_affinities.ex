defmodule Tuist.Runners.VolumeAffinities do
  @moduledoc """
  Dispatch-time cache-volume affinity: prefer handing a polling runner a queued
  job whose custom cache volumes' masters are already resident on that node, so
  the job attaches them warm instead of cold.

  Affinity is a dispatch-scoring policy over the shared warm pool, plus a soft
  placement preference for new macOS Pods. `select_candidate/3` prefers a
  resident queued job, bounded by an age tolerance so affinity never delays a
  job past the tolerance (the precise operational meaning of the hard rule that
  affinity never starves an account holding no volume).

  ## Residency

  The host reports it: hosts on both platforms advertise one
  `tuist.dev/cache-volume-<scope prefix>` Node label per custom volume or
  checkout lineage they hold a master of. A pool's Nodes are found by its
  platform's fleet label (`fleet_label/1`). A job attaches its custom volumes at runtime, so which
  ones a queued job will attach is predicted from history: the custom volumes
  that jobs with the same account, repository, workflow name and job name
  attached in the last week. A job whose workflow and job name no completed job
  of the week had (a new workflow, a renamed job) is predicted to attach every
  custom volume the repository's jobs attached; one that completed without
  attaching any is predicted to attach none. A candidate counts as resident when the node holds
  any of them. Residency comes only from the host; history only predicts.

  A label's value is the newest generation of the lineage the host holds. A
  host that holds an older generation than the volume's saved HEAD mounts that
  older copy and fetches the HEAD during the job, so when Nodes are compared,
  those holding the HEAD come first (`holding/2`). A host that advertises
  `true` (older agents) says nothing about its generation and counts as holding
  the HEAD, as every holder did before hosts reported generations.

  A macOS Pod is placed before any job is assigned to it, so with one queued job
  and one new Pod there is nothing for dispatch to choose. The scaling signals
  therefore also carry, per queued job, a Node holding the volumes it is
  predicted to attach (`preferred_nodes/3`), and the runners controller prefers
  that Node for the Pod it creates for the job.

  ## Cache room

  A host admits a job's custom volumes only while its cache disk has room for
  what they are expected to write (`CacheVolumes` mirrors runner-cache's
  `Identity.ExpectedBytes`), and an attach it cannot admit runs cold. Affinity pulls an
  account's concurrent jobs toward the same host, so a preference that ignored
  room would stack jobs whose volumes cannot fit together. Every preference here
  therefore requires the job to fit: a host advertises its cache disk capacity
  (`tuist.dev/cache-volume-capacity-gib`), and its room is that capacity less
  the volumes of every job whose runner still occupies it (an open runner
  session), allocated or predicted. Counting predicted volumes matters because a
  job attaches minutes after dispatch, and a second job dispatched in between
  would see the host's own reservations still empty.

  A job that does not fit only loses the preference. Dispatch still hands out
  the oldest queued job, so cache room never delays one. A host that advertises
  no capacity is treated as having room.

  ## Why a node-pull dispatch is enough

  The server cannot place a job on a host of its choosing; it can only answer
  the host that asked. That is sufficient because the preference is
  self-reinforcing: a node that wins a volume's jobs keeps its master resident
  (an attach keeps it from eviction), which keeps the node advertising it, which
  keeps the volume's jobs going there. The fleet settles into a stable partition
  of volumes over hosts without anything scheduling it.

  The prefetch listing places each repository's volumes on a few hosts
  (`VolumePlacement`), so the host that polls first is often not a holder. A
  poll that finds no work marks its Node idle for its pool (`note_idle/2`), and
  one that is handed a job marks it busy. A Node then leaves a young job to a
  Node with an idle runner that holds more of the job's volumes, which takes it
  on its next poll, two seconds later at most. With no such Node the job goes
  out at once, so this never makes a job wait for a busy host.
  """
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.RunnerSessions

  require Logger

  @custom_volume_label_prefix "tuist.dev/cache-volume-"
  @custom_volume_label_scope_length 48
  @cache_capacity_label "tuist.dev/cache-volume-capacity-gib"
  # The Node label a platform's RunnerPools select their fleet by, as their Pods
  # do: macOS hosts carry their CAPI fleet, Linux hosts their CAPI node pool.
  @fleet_labels %{macos: "tuist.dev/fleet", linux: "node.cluster.x-k8s.io/pool"}

  # Which custom volumes a job attaches is only known from history, and a
  # workflow's volumes change on the order of commits, not polls. Reading a
  # week of it joins every use to its job (0.3 s and 2 GB of buffer reads for
  # the busiest repository, December 2026), so it is read every 15 minutes;
  # each volume's saved HEAD, which steering compares with what nodes hold,
  # is re-read every minute.
  @custom_volume_history to_timeout(week: 1)
  @custom_volume_history_ttl to_timeout(minute: 15)
  @custom_volume_prediction_ttl to_timeout(minute: 1)

  # A node advertises on a 30s heartbeat and masters change on the order of a
  # job, so a few seconds of staleness costs at most one cold materialize. This
  # keeps the apiserver read off the per-poll path: nine hosts polling every 2s
  # would otherwise be ~4.5 Node GETs/s, on the latency-sensitive dispatch path.
  @residency_cache_ttl to_timeout(second: 10)

  # A waiting runner polls every two seconds, so a Node that has not polled for
  # two polls has no runner waiting.
  @idle_seconds 5

  defp node_cache_volumes(node_name) when is_binary(node_name) and node_name != "" do
    KeyValueStore.get_or_update(
      [:runner_node_cache_volumes, node_name],
      [ttl: @residency_cache_ttl],
      fn -> fetch_node_cache_volumes(node_name) end
    )
  end

  defp node_cache_volumes(_node_name), do: no_cache_volumes()

  defp fetch_node_cache_volumes(node_name) do
    case K8sClient.get_node(node_name) do
      {:ok, node} ->
        node |> get_in(["metadata", "labels"]) |> cache_volumes_from_node_labels()

      {:error, _reason} ->
        no_cache_volumes()
    end
  rescue
    # A Node read is an optimization input, not a correctness gate, and this
    # runs before the claim — so the cost of letting it escape is not a stranded
    # dispatch but a fleet-wide stall: every poll would 500 for as long as the
    # apiserver is unhappy. Degrade to no preference, which is just
    # oldest-queued. Mirrors how a failed `get_pod` already downgrades to `:ok`
    # and lets dispatch proceed.
    e ->
      Logger.warning("runners: cache residency lookup failed; dispatching without preference",
        node: node_name,
        reason: Exception.message(e)
      )

      no_cache_volumes()
  end

  defp no_cache_volumes, do: %{custom: %{}, capacity_bytes: nil}

  @doc """
  The custom volume lineages a Node's labels advertise as resident, as a map of
  scope prefix to the newest generation it holds (`nil` when the label does not
  say), and its cache disk capacity (`nil` when it advertises none).
  """
  def cache_volumes_from_node_labels(labels) when is_map(labels) do
    %{custom: custom_volumes_from_labels(labels), capacity_bytes: capacity_from_labels(labels)}
  end

  def cache_volumes_from_node_labels(_labels), do: no_cache_volumes()

  @doc """
  Whether `node_name`'s labels advertise a master of the custom volume lineage
  `scope`, read through the same short-lived cache as dispatch. A label can
  lag an eviction by a heartbeat, so callers treat it as a prediction.
  """
  def holds_volume?(node_name, scope) when is_binary(scope) do
    Map.has_key?(node_cache_volumes(node_name).custom, String.slice(scope, 0, @custom_volume_label_scope_length))
  end

  # The custom volume lineages the host holds a master of, as the scope prefix it
  # advertises, with the newest generation it holds.
  defp custom_volumes_from_labels(labels) do
    for {key, value} <- labels,
        String.starts_with?(key, @custom_volume_label_prefix),
        prefix = String.replace_prefix(key, @custom_volume_label_prefix, ""),
        Regex.match?(~r/\A[0-9a-f]{48}\z/, prefix),
        {:ok, generation} <- [label_generation(value)],
        into: %{} do
      {prefix, generation}
    end
  end

  defp label_generation("true"), do: {:ok, nil}

  defp label_generation(value) do
    case Integer.parse(value) do
      {generation, ""} when generation > 0 -> {:ok, generation}
      _ -> :error
    end
  end

  defp capacity_from_labels(labels) do
    case Integer.parse(labels[@cache_capacity_label] || "") do
      {gib, ""} when gib >= 0 -> gib * 1024 * 1024 * 1024
      _ -> nil
    end
  end

  @doc """
  Picks the candidate a polling runner on `node_name` should be handed
  from a top-K list of queued candidates (ordered oldest-enqueued first):
  the oldest one with a custom volume resident on the node and whose
  custom volumes fit in the node's cache room, UNLESS the queue head has
  itself been waiting longer than `:tolerance_seconds`, in which case the
  head is returned so it can't be passed over indefinitely.

  The tolerance bounds how long the head can be delayed by affinity, measured
  from now — not the enqueue gap between the chosen candidate and the head.
  Comparing candidate-vs-head only bounds how far apart the two were enqueued,
  which a burst of affine jobs enqueued within the window can exploit to starve
  the head for far longer than the tolerance. Bounding head age from now caps
  the head's worst-case delay at `:tolerance_seconds`.

  With `:fleet_name`, a job younger than the tolerance is first left out while
  another Node of the pool that holds more of its volumes than this one has an
  idle runner (`note_idle/2`), which takes it on its next poll.

  Returns `nil` for an empty list or when every job was left out, else
  `{candidate, outcome}`. The outcome is
  why that candidate was picked, so dispatch can report whether the preference
  is discriminating at all:

    * `:resident` — a queued job of a resident volume was preferred.
    * `:head_resident` — the head's own volume is resident; nothing was
      reordered but the job still lands warm.
    * `:no_resident_candidate` — the node holds masters, but none of the top-K
      queued jobs belong to them; the head goes out cold.
    * `:no_room` — queued jobs belong to the node's masters, but the node's
      cache room cannot fit the volumes of any of them; the head goes out.
    * `:no_residency` — the node advertises no custom volume masters at all (a
      fresh or cache-off host).
    * `:head_overdue` — a resident candidate was queued, but the head hit the
      starvation bound and took precedence.

  ## Options

    * `:tolerance_seconds` — the starvation bound. Required.
    * `:fleet_name` — the polling runner's pool, whose idle holders get their
      jobs first. Without it nothing is left out.
  """
  def select_candidate(candidates, node_name, opts)

  def select_candidate([], _node_name, _opts), do: nil

  def select_candidate(candidates, node_name, opts) do
    tolerance_seconds = Keyword.fetch!(opts, :tolerance_seconds)
    node = node_cache_volumes(node_name)

    case leave_to_idle_holders(candidates, node_name, node.custom, Keyword.get(opts, :fleet_name), tolerance_seconds) do
      [] -> nil
      candidates -> select_from(candidates, node_name, node, tolerance_seconds)
    end
  end

  @doc """
  Records that a runner of `fleet_name` on `node_name` polled and found no work,
  so for the next #{@idle_seconds} seconds (two polls) `select_candidate/3` on
  other Nodes leaves it the young jobs whose volumes it holds.
  """
  def note_idle(fleet_name, node_name), do: note_poll(fleet_name, node_name, true)

  @doc "Records that a runner of `fleet_name` on `node_name` was handed a job."
  def note_busy(fleet_name, node_name), do: note_poll(fleet_name, node_name, false)

  defp note_poll(fleet_name, node_name, idle) when is_binary(fleet_name) and is_binary(node_name) and node_name != "" do
    KeyValueStore.put(idle_key(fleet_name, node_name), idle,
      ttl: to_timeout(second: @idle_seconds),
      persist_across_deployments: true
    )

    :ok
  end

  defp note_poll(_fleet_name, _node_name, _idle), do: :ok

  @doc """
  Whether a runner of `fleet_name` on `node_name` polled and found no work in
  the last #{@idle_seconds} seconds.
  """
  def idle_node?(fleet_name, node_name), do: idle?(fleet_name, node_name)

  @doc """
  The names of the Nodes `fleet_name`'s RunnerPool selects, read through the
  same short-lived cache as dispatch.
  """
  def fleet_node_names(fleet_name), do: Enum.map(fleet_nodes(fleet_name), & &1.name)

  @doc """
  Whether `node_name`, a Node of `fleet_name`, advertises a custom volume the
  queued `candidate` is predicted to attach, read through the same caches as
  dispatch.
  """
  def holds_candidate?(fleet_name, node_name, candidate) do
    case Enum.find(fleet_nodes(fleet_name), &(&1.name == node_name)) do
      %{custom: custom} -> custom_resident?(custom, candidate)
      nil -> false
    end
  end

  @doc """
  Whether the queued `candidate` would lose more than seconds on a Node that
  holds none of its predicted volumes: any predicted volume other than a cached
  checkout, which a job without it replaces with an ordinary clone.
  """
  def costly_to_miss?(candidate), do: Enum.any?(predicted_volumes(candidate), &(Map.get(&1, :key) != "checkout"))

  defp idle?(fleet_name, node_name),
    do: KeyValueStore.get(idle_key(fleet_name, node_name), persist_across_deployments: true) == true

  defp idle_key(fleet_name, node_name), do: [:runner_idle_node, fleet_name, node_name]

  # Drops the jobs, younger than the tolerance, of which another Node of the pool
  # with an idle runner holds more volumes than this Node: that runner takes them
  # on its next poll, with fewer of them cold. A Node that ran a repository's jobs
  # without being placed to hold it keeps only the volumes those jobs downloaded,
  # so holding some of a job's volumes does not make it the best Node for it.
  defp leave_to_idle_holders(candidates, _node_name, _custom, nil, _tolerance_seconds), do: candidates

  defp leave_to_idle_holders(candidates, node_name, custom, fleet_name, tolerance_seconds) do
    {kept, _idle_holders} =
      Enum.flat_map_reduce(candidates, nil, fn candidate, idle_holders ->
        heads = predicted_heads(candidate)
        held = holding(custom, heads)

        if head_overdue?(candidate, tolerance_seconds) or elem(held, 0) == map_size(heads) do
          {[candidate], idle_holders}
        else
          idle_holders = idle_holders || idle_holders(fleet_name, node_name)

          if Enum.any?(idle_holders, &(holding(&1, heads) > held)),
            do: {[], idle_holders},
            else: {[candidate], idle_holders}
        end
      end)

    kept
  end

  # How many of a job's predicted volumes a Node holds at their saved HEAD, and
  # how many it holds at all, as a tuple that orders Nodes: the HEAD count
  # first, because an older copy only lacks what was saved since, which the
  # job then recompiles or downloads.
  defp holding(custom, heads) do
    Enum.reduce(heads, {0, 0}, fn {prefix, head_generation}, {current, held} ->
      case Map.fetch(custom, prefix) do
        {:ok, generation} -> {current + if(at_head?(generation, head_generation), do: 1, else: 0), held + 1}
        :error -> {current, held}
      end
    end)
  end

  defp at_head?(generation, head_generation) when is_integer(generation) and is_integer(head_generation),
    do: generation >= head_generation

  defp at_head?(_generation, _head_generation), do: true

  defp idle_holders(fleet_name, node_name) do
    for node <- fleet_nodes(fleet_name),
        node.name != node_name,
        map_size(node.custom) > 0,
        idle?(fleet_name, node.name),
        do: node.custom
  end

  defp select_from([head | _] = candidates, node_name, node, tolerance_seconds) do
    if map_size(node.custom) == 0 do
      {head, :no_residency}
    else
      case Enum.filter(candidates, &custom_resident?(node.custom, &1)) do
        [] ->
          {head, :no_resident_candidate}

        resident ->
          room = cache_room(node_name, node.capacity_bytes)

          case Enum.find(resident, &fits?(room, predicted_bytes(&1))) do
            nil -> {head, :no_room}
            # Checked before the starvation bound: an overdue head is handed out
            # either way, and reporting that as `:head_overdue` would hide that
            # the placement was warm anyway and make the bound look more
            # expensive than it is.
            ^head -> {head, :head_resident}
            candidate -> resolve_against_starvation_bound(candidate, head, tolerance_seconds)
          end
      end
    end
  end

  # A candidate is resident when the node holds a lineage of any custom volume a
  # recent job of the same workflow and job attached.
  defp custom_resident?(custom, candidate) do
    candidate |> predicted_heads() |> Enum.any?(fn {prefix, _generation} -> Map.has_key?(custom, prefix) end)
  end

  @doc """
  One Node per queued job in `candidates`, in candidate order and at most
  `limit`: a Node of `fleet_name` that holds a custom volume the job is
  predicted to attach and has cache room for all of them. Room a job is
  assigned is spent before the next job is placed, so a Node appears once per
  job it can fit. A job with no such Node gets no entry.

  The runners controller prefers the i-th Node for the i-th Pod it creates, so
  concurrent Pods are never steered onto a host whose cache disk cannot hold
  all of their volumes.
  """
  def preferred_nodes(fleet_name, candidates, limit) when is_list(candidates) and is_integer(limit) do
    case fleet_nodes(fleet_name) do
      [] ->
        []

      nodes ->
        committed = nodes |> Enum.filter(& &1.capacity_bytes) |> Enum.map(& &1.name) |> committed_bytes()
        rooms = Map.new(nodes, &{&1.name, room(&1.capacity_bytes, Map.get(committed, &1.name, 0))})

        candidates
        |> Enum.reduce_while({[], rooms}, fn candidate, {preferred, rooms} ->
          if length(preferred) == limit do
            {:halt, {preferred, rooms}}
          else
            {:cont, place(candidate, nodes, preferred, rooms)}
          end
        end)
        |> elem(0)
        |> Enum.reverse()
    end
  end

  # The holder of most of the job's volumes at their saved HEAD, then of most of
  # them at all, among those with room for all of them; the one with the most
  # known room on a tie.
  defp place(candidate, nodes, preferred, rooms) do
    heads = predicted_heads(candidate)
    bytes = predicted_bytes(candidate)

    holders =
      for node <- nodes,
          held = holding(node.custom, heads),
          elem(held, 1) > 0,
          fits?(rooms[node.name], bytes),
          do: {node.name, held}

    case Enum.max_by(holders, fn {name, held} -> {held, known_room(rooms[name])} end, fn -> nil end) do
      nil -> {preferred, rooms}
      {name, _held} -> {[name | preferred], Map.update!(rooms, name, &spend(&1, bytes))}
    end
  end

  defp fleet_nodes(fleet_name) do
    KeyValueStore.get_or_update(
      [:runner_fleet_cache_volumes, fleet_name],
      [ttl: @residency_cache_ttl],
      fn -> fetch_fleet_nodes(fleet_name) end
    )
  end

  @doc """
  The Node label whose value is a `platform` RunnerPool's `fleetSelector`.
  """
  def fleet_label(platform) when platform in [:macos, :linux], do: @fleet_labels[platform]

  defp fetch_fleet_nodes(fleet_name) do
    with platform when platform in [:macos, :linux] <- Catalog.fleet_platform(fleet_name),
         {:ok, %{"spec" => %{"fleetSelector" => fleet}}} when is_binary(fleet) <-
           K8sClient.get_runner_pool(Environment.runners_namespace(), fleet_name),
         {:ok, %{"items" => items}} when is_list(items) <-
           K8sClient.list_nodes("#{fleet_label(platform)}=#{fleet}") do
      for item <- items, name = get_in(item, ["metadata", "name"]), is_binary(name) do
        item |> get_in(["metadata", "labels"]) |> cache_volumes_from_node_labels() |> Map.put(:name, name)
      end
    else
      _ -> []
    end
  end

  # A host that advertises no capacity predates the label, and is treated as
  # having room so it keeps the preference it had before.
  defp cache_room(_node_name, nil), do: :unknown

  defp cache_room(node_name, capacity_bytes),
    do: room(capacity_bytes, [node_name] |> committed_bytes() |> Map.get(node_name, 0))

  defp room(nil, _committed), do: :unknown
  defp room(capacity_bytes, committed), do: capacity_bytes - committed

  defp fits?(:unknown, _bytes), do: true
  defp fits?(room, bytes), do: bytes <= room

  defp spend(:unknown, _bytes), do: :unknown
  defp spend(room, bytes), do: room - bytes

  defp known_room(:unknown), do: 0
  defp known_room(room), do: room

  # The cache disk room the jobs occupying `node_names` hold: each job's
  # allocated volumes plus those it is predicted to attach and has not yet.
  defp committed_bytes(node_names) do
    jobs = RunnerSessions.open_jobs_on_nodes(node_names)
    allocated = CacheVolumes.allocated_reserved_bytes(node_names, jobs |> Enum.map(& &1.workflow_job_id) |> Enum.uniq())

    Enum.reduce(jobs, %{}, fn job, committed ->
      bytes =
        job
        |> predicted_volumes()
        |> Map.new(&{&1.id, &1.reserved_bytes})
        |> Map.merge(Map.get(allocated, {job.node_name, job.workflow_job_id}, %{}))
        |> Map.values()
        |> Enum.sum()

      Map.update(committed, job.node_name, bytes, &(&1 + bytes))
    end)
  end

  defp predicted_bytes(candidate), do: candidate |> predicted_volumes() |> Enum.map(& &1.reserved_bytes) |> Enum.sum()

  # The job's predicted volumes as the scope prefix Nodes advertise, with the
  # generation of each one's saved HEAD (`nil` when it has none).
  defp predicted_heads(candidate),
    do:
      candidate
      |> predicted_volumes()
      |> Map.new(&{String.slice(&1.scope, 0, @custom_volume_label_scope_length), Map.get(&1, :generation)})

  defp predicted_volumes(%{account_id: account_id, repository: repository} = candidate)
       when is_integer(account_id) and is_binary(repository) do
    history =
      KeyValueStore.get_or_update(
        [:runner_custom_volume_history, account_id, repository],
        [ttl: @custom_volume_history_ttl],
        fn ->
          since = DateTime.add(DateTime.utc_now(), -@custom_volume_history, :millisecond)
          CacheVolumes.recent_job_volume_ids(account_id, repository, since)
        end
      )

    all_ids = history |> Map.values() |> List.flatten() |> Enum.uniq()

    volumes =
      KeyValueStore.get_or_update(
        [:runner_custom_volume_states, account_id, repository],
        [ttl: @custom_volume_prediction_ttl],
        fn -> CacheVolumes.volume_predictions(all_ids) end
      )

    # A workflow or job seen for the first time (new, renamed, a new matrix
    # entry) has no history of its own: predict what the repository's jobs
    # attached, or none of its jobs would be steered to a holder.
    history
    |> Map.get({Map.get(candidate, :workflow_name), Map.get(candidate, :job_name)}, all_ids)
    |> Enum.flat_map(&List.wrap(Map.get(volumes, &1)))
  end

  defp predicted_volumes(_candidate), do: []

  # The head hit the starvation bound, so affinity must stop passing it over.
  # Reported apart from `:no_resident_candidate` so that `:head_overdue` counts
  # only the warm placements the bound actually gave up — the number the
  # tolerance should be tuned against.
  defp resolve_against_starvation_bound(candidate, head, tolerance_seconds) do
    if head_overdue?(head, tolerance_seconds) do
      {head, :head_overdue}
    else
      {candidate, :resident}
    end
  end

  # The head is overdue once it has been queued longer than the tolerance,
  # measured from now. Past that point affinity must stop passing it over.
  # Queued means since the later of `enqueued_at` and the row's insertion: a
  # Buildkite step that waited on earlier steps carries its build's
  # `scheduled_at`, so it would otherwise arrive already overdue and never be
  # left to a holder.
  @doc false
  def head_overdue?(%{enqueued_at: %DateTime{} = head_enqueued_at} = head, tolerance_seconds) do
    queued_at =
      case head do
        %{inserted_at: %DateTime{} = inserted_at} -> Enum.max([head_enqueued_at, inserted_at], DateTime)
        _ -> head_enqueued_at
      end

    DateTime.diff(DateTime.utc_now(), queued_at, :second) > tolerance_seconds
  end

  # Defensive: a head with no enqueue time can't be aged, so never treat it as
  # overdue — affinity may still prefer a resident candidate.
  def head_overdue?(_head, _tolerance_seconds), do: false
end
