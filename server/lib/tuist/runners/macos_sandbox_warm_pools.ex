defmodule Tuist.Runners.MacosSandboxWarmPools do
  @moduledoc """
  Scaling signals for the pools of pre-booted macOS sandbox VMs.

  A warm pool runs no CI job, so the runner signals of its fleet are always
  zero. Its usage is the macOS sandboxes that booted the pool's image and
  shape from a template, cold or by claiming a warm VM: the boots a warm VM
  serves. A repository's pool, which the server keeps for the repository's
  current disk snapshot (`sync/0`), counts the repository's Macs of its
  shape however they booted. Sandbox archive restores never count. This
  module reports that usage in the same fields as a CI pool's jobs:

    * `learned_warm_floor` is the burst those boots arrive in, the 90th
      percentile of how many arrived in the 2 minutes up to and including
      each one. CI jobs (`Tuist.Runners.LearnedWarmFloors`) use 30 seconds,
      but a warm VM takes about 20 s or more to replace, so creates a few
      seconds apart drain a pool sized by 30 s: in December 2026 MobileNext's
      chains of 3 to 4 creates 5 to 20 s apart learned a floor of 2 and
      booted cold. The controller keeps that many warm VMs while the pool is in use
      and one while it is quiet, capped by the pool's
      `maxLearnedWarmPoolFloor`.
    * `hours_with_jobs` counts the hours of the last 14 days with a boot,
      and `cold_jobs` the boots, which is what the controller ranks warm
      floors by.
    * `p95_concurrent_last_hour` is 1 after a boot in the last hour, which
      marks the pool in use.

  Every field is 0 when the pool had no boot in the last day, so a pool
  nobody uses holds nothing.

  The boots are the `started` events of `sandbox_events`, which outlive the
  sandboxes a delete removes. A pool's image is its bundle's
  (`runner-pool-macos-sandbox-warm-<bundle>`), or the default Xcode's for a
  pool without one. A boot counts toward the pool of its template's bundle
  (`macos-<bundle>-xcode-*`), and toward the default pool when that is the
  default Xcode's bundle, when its template is another one (`macos`), or
  when its event predates the template being recorded. A repository Mac
  counts only toward its repository's pool.

  One query covers every pool. Each replica caches it for a minute.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots

  require Logger

  @history_days 14
  @burst_window_seconds 120
  @burst_quantile 0.9
  @active_within_hours 24
  @in_use_within_minutes 60
  @cache_ttl to_timeout(minute: 1)

  # CONTRACT: the pool names and shapes `infra/helm/tuist/templates/macos-sandboxes.yaml`
  # renders. The default image's pool has no bundle, the 8 GiB one no size
  # suffix, and every pool's VMs have 8 vCPUs.
  @pool_name ~r/runner-pool-macos-sandbox-warm(?:-(bundle-[a-z0-9]+(?:-macos-\d+)?))?(?:-(\d+)gb)?$/
  # A repository's pool, which `sync/0` names after its disk snapshot.
  @snapshot_pool_name ~r/^macos-warm-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:-(\d+)gb)?$/
  @snapshot_pool_label "tuist.dev/macos-sandbox-repository-pool"
  @snapshot_annotation "tuist.dev/macos-sandbox-snapshot"
  @vcpus 8

  @doc """
  The `{bundle, vcpus, memory_mb}` a warm pool named `fleet_name` keeps
  booted, with `""` for the default image, `{:disk_snapshot, id, vcpus,
  memory_mb}` for a repository's pool, or `nil` for any other pool.
  """
  def pool(fleet_name) when is_binary(fleet_name) do
    case Regex.run(@snapshot_pool_name, fleet_name) do
      [_match, id] -> {:disk_snapshot, id, @vcpus, 8192}
      [_match, id, gb] -> {:disk_snapshot, id, @vcpus, String.to_integer(gb) * 1024}
      nil -> template_pool(fleet_name)
    end
  end

  defp template_pool(fleet_name) do
    case Regex.run(@pool_name, fleet_name) do
      nil -> nil
      [_match] -> {"", @vcpus, 8192}
      [_match, bundle] -> {bundle, @vcpus, 8192}
      [_match, bundle, gb] -> {bundle, @vcpus, String.to_integer(gb) * 1024}
    end
  end

  @doc """
  The usage signals of the warm pool `pool/1` returned.
  """
  def signals({:disk_snapshot, id, vcpus, memory_mb}) do
    case Repo.get(DiskSnapshot, id) do
      %DiskSnapshot{account_id: account_id, repository: repository, template: template} when is_binary(repository) ->
        to_signals(Map.get(usage(), {:repository, account_id, repository, template, vcpus, memory_mb}))

      _gone ->
        to_signals(nil)
    end
  end

  def signals({_bundle, _vcpus, _memory_mb} = pool), do: to_signals(Map.get(usage(), pool))

  defp to_signals(usage) do
    case usage do
      nil ->
        %{learned_warm_floor: 0, hours_with_jobs: 0, cold_jobs: 0, p95_concurrent_last_hour: 0}

      %{floor: floor, hours: hours, boots: boots, last_minutes_ago: last_minutes_ago} ->
        %{
          learned_warm_floor: floor,
          hours_with_jobs: hours,
          cold_jobs: boots,
          p95_concurrent_last_hour: if(last_minutes_ago < @in_use_within_minutes, do: 1, else: 0)
        }
    end
  end

  defp usage do
    if Environment.test?() do
      compute()
    else
      KeyValueStore.get_or_update([:runners, :macos_sandbox_warm_usage, :v4], [ttl: @cache_ttl], &compute/0)
    end
  end

  # A repository Mac (`repository` set) is keyed by its account,
  # repository and template, since a create only boots a snapshot of the
  # template it asks for; every other Mac by its image's bundle.
  defp compute do
    # ClickHouse 25.7, the oldest supported release, binds no query parameters
    # inside a window frame, so the frame's window is written into the query.
    query = """
    WITH boots AS (
      SELECT
        if(repository = '', 0, account_id) AS account,
        repository,
        if(repository != '', template,
           if(extract(template, '^macos-(bundle-[a-z0-9-]+)-xcode-') = {default_bundle:String}, '',
              extract(template, '^macos-(bundle-[a-z0-9-]+)-xcode-'))) AS bundle,
        vcpus,
        memory_mb,
        inserted_at
      FROM sandbox_events
      WHERE platform = 'darwin'
        AND event = 'started'
        AND (boot_source IN ('template', 'warm')
             OR (repository != '' AND boot_source IN ('template_fallback', 'disk_snapshot', 'disk_snapshot_archive')))
        AND inserted_at >= now() - toIntervalDay({history_days:UInt32})
    ),
    bursts AS (
      SELECT
        account,
        repository,
        bundle,
        vcpus,
        memory_mb,
        inserted_at,
        count() OVER (
          PARTITION BY account, repository, bundle, vcpus, memory_mb
          ORDER BY toUnixTimestamp(inserted_at)
          RANGE BETWEEN #{@burst_window_seconds} PRECEDING AND CURRENT ROW
        ) AS burst
      FROM boots
    )
    SELECT
      toInt64(account),
      toString(repository),
      bundle,
      toInt32(vcpus),
      toInt32(memory_mb),
      toInt32(quantileExact({burst_quantile:Float64})(burst)),
      toInt32(uniqExact(toStartOfHour(inserted_at))),
      toInt32(count()),
      toInt32(dateDiff('minute', max(inserted_at), now()))
    FROM bursts
    GROUP BY account, repository, bundle, vcpus, memory_mb
    HAVING max(inserted_at) >= now() - toIntervalHour({active_within_hours:UInt32})
    """

    params = %{
      default_bundle: default_bundle(),
      history_days: @history_days,
      burst_quantile: @burst_quantile,
      active_within_hours: @active_within_hours
    }

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: rows}} ->
        Map.new(rows, fn [account_id, repository, bundle, vcpus, memory_mb, floor, hours, boots, last_minutes_ago] ->
          key =
            if repository == "",
              do: {bundle, vcpus, memory_mb},
              else: {:repository, account_id, repository, bundle, vcpus, memory_mb}

          {key, %{floor: floor, hours: hours, boots: boots, last_minutes_ago: last_minutes_ago}}
        end)

      {:error, reason} ->
        Logger.warning("runners: failed to compute macOS sandbox warm pool usage", reason: inspect(reason))
        %{}
    end
  end

  @doc """
  Keeps one warm pool per shape for each repository whose Macs booted in
  the last day (the usage `signals/1` reads), booting the repository's
  newest ready disk snapshot of the template its Macs asked for while a
  host holds it, and deletes the pools
  of snapshots no repository needs any more. A pool copies the chart's
  warm pool of the snapshot's image and shape, which sets its fleet and
  autoscaling, so a snapshot without such a pool gets none. The pool is
  named after its snapshot: a rebuilt snapshot gets a new pool and the old
  one goes. It carries none of the runner image line labels, so an image
  rollout never moves it off its snapshot's image.
  """
  def sync do
    namespace = Environment.runners_namespace()

    with {:ok, pools} <- Client.list_runner_pools(namespace) do
      template_pools =
        Enum.filter(pools, &(get_in(&1, ["metadata", "labels", "tuist.dev/managed-by"]) == "helm" and warm_pool?(&1)))

      desired = desired_snapshot_pools(namespace, template_pools)
      desired_names = MapSet.new(desired, & &1["metadata"]["name"])

      stale =
        for pool <- pools,
            get_in(pool, ["metadata", "labels", @snapshot_pool_label]) == "true",
            name = pool["metadata"]["name"],
            not MapSet.member?(desired_names, name),
            do: name

      Enum.each(desired, &apply_pool/1)
      Enum.each(stale, &delete_pool(namespace, &1))
      :ok
    end
  end

  defp warm_pool?(pool), do: get_in(pool, ["metadata", "labels", "tuist.dev/macos-sandbox-warm"]) == "true"

  defp desired_snapshot_pools(namespace, template_pools) do
    for {{:repository, account_id, repository, template, vcpus, memory_mb}, _usage} <- usage(),
        vcpus == @vcpus,
        %DiskSnapshot{} = snapshot <- [newest_ready_snapshot(account_id, repository, template)],
        DiskSnapshots.held_nodes(snapshot) != [],
        template_pool <- [
          Enum.find(
            template_pools,
            &(&1["spec"]["image"] == snapshot.template_tag and &1["spec"]["podMemoryMB"] == memory_mb)
          )
        ],
        template_pool != nil do
      snapshot_pool_manifest(namespace, template_pool, snapshot, memory_mb)
    end
  end

  defp newest_ready_snapshot(account_id, repository, template) do
    Repo.one(
      from(s in DiskSnapshot,
        where:
          s.account_id == ^account_id and s.repository == ^repository and s.template == ^template and
            s.platform == :darwin and s.state == :ready,
        order_by: [desc: s.inserted_at],
        limit: 1
      )
    )
  end

  @doc false
  def snapshot_pool_manifest(namespace, %{"metadata" => metadata, "spec" => spec}, %DiskSnapshot{id: id}, memory_mb) do
    name = if memory_mb == 8192, do: "macos-warm-#{id}", else: "macos-warm-#{id}-#{div(memory_mb, 1024)}gb"

    labels =
      (metadata["labels"] || %{})
      |> Map.take(["app.kubernetes.io/component", "tuist.dev/macos-sandbox-warm", "tuist.dev/service", "tuist.dev/stack"])
      |> Map.merge(%{"tuist.dev/runner-pool" => name, "tuist.dev/managed-by" => "server", @snapshot_pool_label => "true"})

    %{
      "apiVersion" => "tuist.dev/v1alpha1",
      "kind" => "RunnerPool",
      "metadata" => %{
        "name" => name,
        "namespace" => namespace,
        "labels" => labels,
        "annotations" => %{@snapshot_annotation => id}
      },
      "spec" => spec |> Map.delete("replicas") |> Map.put("dispatchLabel", name)
    }
  end

  defp apply_pool(manifest) do
    case Client.apply(manifest) do
      {:ok, _pool} ->
        :ok

      {:error, reason} ->
        Logger.warning("runners: failed to apply a repository's warm macOS sandbox pool",
          pool: manifest["metadata"]["name"],
          reason: inspect(reason)
        )
    end
  end

  defp delete_pool(namespace, name) do
    case Client.delete("/apis/tuist.dev/v1alpha1/namespaces/#{namespace}/runnerpools/#{name}") do
      result when result in [:ok, {:error, :not_found}] ->
        Logger.info("runners: deleted a repository's warm macOS sandbox pool", pool: name)

      {:error, reason} ->
        Logger.warning("runners: failed to delete a repository's warm macOS sandbox pool",
          pool: name,
          reason: inspect(reason)
        )
    end
  end

  # The bundle whose image the `macos` template boots: its templates boot the
  # default pool's image.
  defp default_bundle, do: Tuist.Sandboxes.Xcode.default_bundle() || ""
end
