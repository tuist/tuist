defmodule Tuist.Runners.MacosSandboxWarmPools do
  @moduledoc """
  Scaling signals for the pools of pre-booted macOS sandbox VMs.

  A warm pool runs no CI job, so the runner signals of its fleet are always
  zero. Its usage is the macOS sandboxes that booted the pool's image and
  shape from a template, cold or by claiming a warm VM: the boots a warm VM
  serves. Disk snapshot and archive boots never claim one, so they don't
  count. This module reports that usage in the same fields as a CI pool's
  jobs:

    * `learned_warm_floor` is the burst those boots arrive in, the 90th
      percentile of how many arrived in the 30 seconds up to and including
      each one, the rule `Tuist.Runners.LearnedWarmFloors` applies to CI
      jobs. The controller keeps that many warm VMs while the pool is in use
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
  when its event predates the template being recorded.

  One query covers every pool. Each replica caches it for a minute.
  """
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.KeyValueStore

  require Logger

  @history_days 14
  @burst_window_seconds 30
  @burst_quantile 0.9
  @active_within_hours 24
  @in_use_within_minutes 60
  @cache_ttl to_timeout(minute: 1)

  # CONTRACT: the pool names and shapes `infra/helm/tuist/templates/macos-sandboxes.yaml`
  # renders. The default image's pool has no bundle, the 8 GiB one no size
  # suffix, and every pool's VMs have 8 vCPUs.
  @pool_name ~r/runner-pool-macos-sandbox-warm(?:-(bundle-[a-z0-9]+))?(?:-(\d+)gb)?$/
  @vcpus 8

  @doc """
  The `{bundle, vcpus, memory_mb}` a warm pool named `fleet_name` keeps
  booted, with `""` for the default image, or `nil` for any other pool.
  """
  def pool(fleet_name) when is_binary(fleet_name) do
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
  def signals({_bundle, _vcpus, _memory_mb} = pool) do
    case Map.get(usage(), pool) do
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
      KeyValueStore.get_or_update([:runners, :macos_sandbox_warm_usage, :v2], [ttl: @cache_ttl], &compute/0)
    end
  end

  defp compute do
    query = """
    WITH boots AS (
      SELECT
        if(extract(template, '^macos-(bundle-[a-z0-9]+)-xcode-') = {default_bundle:String}, '',
           extract(template, '^macos-(bundle-[a-z0-9]+)-xcode-')) AS bundle,
        vcpus,
        memory_mb,
        inserted_at
      FROM sandbox_events
      WHERE platform = 'darwin'
        AND event = 'started'
        AND boot_source IN ('template', 'warm')
        AND inserted_at >= now() - toIntervalDay({history_days:UInt32})
    ),
    bursts AS (
      SELECT
        bundle,
        vcpus,
        memory_mb,
        inserted_at,
        count() OVER (
          PARTITION BY bundle, vcpus, memory_mb
          ORDER BY toUnixTimestamp(inserted_at)
          RANGE BETWEEN {burst_window_seconds:UInt32} PRECEDING AND CURRENT ROW
        ) AS burst
      FROM boots
    )
    SELECT
      bundle,
      toInt32(vcpus),
      toInt32(memory_mb),
      toInt32(quantileExact({burst_quantile:Float64})(burst)),
      toInt32(uniqExact(toStartOfHour(inserted_at))),
      toInt32(count()),
      toInt32(dateDiff('minute', max(inserted_at), now()))
    FROM bursts
    GROUP BY bundle, vcpus, memory_mb
    HAVING max(inserted_at) >= now() - toIntervalHour({active_within_hours:UInt32})
    """

    params = %{
      default_bundle: default_bundle(),
      history_days: @history_days,
      burst_window_seconds: @burst_window_seconds,
      burst_quantile: @burst_quantile,
      active_within_hours: @active_within_hours
    }

    case ClickHouseRepo.query(query, params) do
      {:ok, %{rows: rows}} ->
        Map.new(rows, fn [bundle, vcpus, memory_mb, floor, hours, boots, last_minutes_ago] ->
          {{bundle, vcpus, memory_mb}, %{floor: floor, hours: hours, boots: boots, last_minutes_ago: last_minutes_ago}}
        end)

      {:error, reason} ->
        Logger.warning("runners: failed to compute macOS sandbox warm pool usage", reason: inspect(reason))
        %{}
    end
  end

  # The bundle whose image the default Xcode boots, as the chart's
  # `tuist.macosSandboxImageKey` picks it: a `macos-26` bundle holding it.
  # Its templates boot the default pool's image.
  defp default_bundle do
    default = List.first(Environment.macos_sandbox_xcode_versions())

    Enum.find_value(Environment.macos_sandbox_bundles(), "", fn bundle ->
      if not bundle.flagged and bundle.os_version == "macos-26" and default in bundle.xcode_versions, do: bundle.name
    end)
  end
end
