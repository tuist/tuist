defmodule Tuist.OnceEvents.CacheAnalyticsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.CacheAnalytics
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    project = ProjectsFixtures.project_fixture()
    started_at = DateTime.add(DateTime.utc_now(), -3600, :second)

    ci_run = run(project, started_at, true)
    action(ci_run, "a", 0, true, 10)
    action(ci_run, "a", 1, true, 15)
    action(ci_run, "b", 0, false, 100)
    action(ci_run, "b", 1, false, 51)
    # A synthetic phase span is not a cache probe and must not count anywhere.
    OnceEvents.ingest_action(ci_run, action_attrs("a", 0, false, 999, "_phase"))
    cache_event(ci_run, "download", 1, bytes_transferred: 1000, duration_ms: 7)
    cache_event(ci_run, "upload", 2, bytes_transferred: 500, duration_ms: 3)
    cache_event(ci_run, "reused", 3, content_size_bytes: 2000)

    local_run = run(project, started_at, false)
    action(local_run, "c", 0, false, 20)
    action(local_run, "c", 1, true, 1)
    cache_event(local_run, "download", 4, bytes_transferred: 300, duration_ms: 5)

    %{project: project, ci_run: ci_run, local_run: local_run}
  end

  describe "summary/2" do
    test "matches the averages and totals over the individual actions and transfers", %{project: project} do
      # Cached: 10 + 15 + 1 = 26 over 3. Executed: 100 + 51 + 20 = 171 over 3.
      assert %{
               read_latency_ms: 9,
               write_latency_ms: 57,
               latency_ms: 33,
               download_bytes: 1300,
               upload_bytes: 500,
               transfer_bytes: 1800,
               download_throughput_bytes_per_second: 50_000,
               upload_throughput_bytes_per_second: 2923,
               throughput_bytes_per_second: 9137
             } = CacheAnalytics.summary(project.id)
    end

    test "the environment narrows the transfers, as it did before", %{project: project} do
      summary = CacheAnalytics.summary(project.id, is_ci: true)

      assert %{download_bytes: 1000, upload_bytes: 500, read_latency_ms: 9, write_latency_ms: 57} = summary
    end

    test "is all zeros for a project without runs" do
      other = ProjectsFixtures.project_fixture()

      assert %{transfer_bytes: 0, latency_ms: 0, read_latency_ms: 0, throughput_bytes_per_second: 0} =
               CacheAnalytics.summary(other.id)
    end
  end

  describe "analytics/2" do
    test "buckets the same lookups, hits, latencies and observations", %{project: project} do
      analytics = CacheAnalytics.analytics(project.id)

      assert Enum.sum(analytics.lookup_values) == 6
      assert Enum.sum(analytics.observation_values) == 4
      assert Enum.max(analytics.hit_rate_values) == 50.0
      assert Enum.max(analytics.latency_values) == 33
      assert Enum.max(analytics.read_latency_values) == 9
      assert Enum.max(analytics.write_latency_values) == 57
      assert Enum.sum(analytics.download_bytes_values) == 1300
      assert Enum.sum(analytics.upload_bytes_values) == 500
    end

    test "the environment narrows the lookups but not the transfers, as it did before", %{project: project} do
      analytics = CacheAnalytics.analytics(project.id, is_ci: true)

      # Cached 25 over 2 and executed 151 over 2 round half up.
      assert Enum.sum(analytics.lookup_values) == 4
      assert Enum.sum(analytics.observation_values) == 4
      assert Enum.max(analytics.read_latency_values) == 13
      assert Enum.max(analytics.write_latency_values) == 76
    end
  end

  describe "run roll-ups" do
    test "equal the sums over the run's own rows, and replays do not inflate them", %{ci_run: ci_run} do
      action(ci_run, "a", 0, true, 10)
      cache_event(ci_run, "download", 1, bytes_transferred: 1000, duration_ms: 7)

      assert %{cached_action_ms_total: 25, executed_action_ms_total: 151, cache_event_count: 3} =
               reload(ci_run)
    end

    test "finalization preserves the confirmed totals", %{local_run: local_run} do
      {:ok, finalized} = OnceEvents.finalize_run(reload(local_run), %{finalization: "finalized", exit_status: 0})

      assert %{cached_action_ms_total: 1, executed_action_ms_total: 20, cache_event_count: 1} = finalized
    end
  end

  defp run(project, started_at, is_ci) do
    {:ok, run} =
      OnceEvents.upsert_run(%{
        project_id: project.id,
        run_id: UUIDv7.generate(),
        kind: "build",
        is_ci: is_ci,
        started_at: started_at
      })

    run
  end

  defp action(run, target, index, cached, duration_ms) do
    {:ok, _} = OnceEvents.ingest_action(run, action_attrs(target, index, cached, duration_ms, "build"))
  end

  defp action_attrs(target, index, cached, duration_ms, capability) do
    %{
      target_execution_id: target,
      capability: capability,
      action_index: index,
      identifier: "#{target}-#{index}",
      result: "succeeded",
      was_cached: cached,
      duration_ms: duration_ms,
      exit_code: 0,
      finished_at: DateTime.utc_now()
    }
  end

  defp cache_event(run, kind, second, attrs) do
    :ok =
      OnceEvents.ingest_cache_event(
        run,
        Map.merge(
          %{
            kind: kind,
            target_execution_id: "a",
            content_hash: "hash-#{second}",
            observed_at: DateTime.from_unix!((1_700_000_000 + second) * 1_000_000, :microsecond)
          },
          Map.new(attrs)
        )
      )
  end

  defp reload(run), do: OnceEvents.get_run(run.project_id, run.run_id)
end
