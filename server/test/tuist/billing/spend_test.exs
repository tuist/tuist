defmodule Tuist.Billing.SpendTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Billing.Spend
  alias Tuist.Billing.UsageMeters
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.RemoteExecution.UsageEvent
  alias Tuist.Runners.Billing, as: RunnerBilling
  alias Tuist.Runners.CacheVolumeBilling
  alias Tuist.Sandboxes.Analytics
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  @start ~U[2026-11-01 00:00:00.000000Z]
  @period {@start, ~U[2026-12-01 00:00:00.000000Z]}

  setup do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)
    stub(DateTime, :utc_now, fn -> ~U[2026-11-16 00:00:00.000000Z] end)
    stub(UsageMeters, :cache_downloads, fn _, _, _ -> [] end)
    stub(UsageMeters, :test_case_runs, fn _, _, _ -> [] end)
    stub(UsageMeters, :project_names, fn _ -> %{} end)
    %{account: account}
  end

  test "prices the projected quantities after discounts and spends each platform allowance once", %{account: account} do
    stub(UsageMeters, :cache_downloads, fn _, _, _ ->
      [%{date: ~D[2026-11-02], project_id: 1, runners: true, bytes: 220_000_000_000, requests: 1_200_000}]
    end)

    stub(UsageMeters, :test_case_runs, fn _, _, _ ->
      [%{date: ~D[2026-11-02], project_id: 1, runners: false, status: "success", count: 4_000_000}]
    end)

    stub(CacheVolumeBilling, :period_breakdown, fn ^account, @period ->
      %{billed: Money.new(100, :USD), included: 200_000_000_000, trial_covered: 0, projected: 220_000_000_000}
    end)

    linux_usage(account, 2_000 * 60_000, 1_000 * 60_000, 1_000 * 60_000)

    # Linux's 2,500 minutes cover the runners and half the remote execution.
    # At the same pace runners alone will use them all by the period end.
    assert Spend.snapshot(account, @period) == %{
             "runners" => %{actual: 0, projected: 360},
             "remote_execution" => %{actual: 120, projected: 480},
             "sandboxes" => %{actual: 240, projected: 480},
             "storage" => %{actual: 100, projected: 200},
             "tests" => %{actual: 0, projected: 600},
             "cache" => %{actual: 100, projected: 1_400},
             "all" => %{actual: 560, projected: 3_520}
           }
  end

  test "projects 251 Linux runner minutes at 10% elapsed before converting to cents", %{account: account} do
    stub(DateTime, :utc_now, fn -> ~U[2026-11-04 00:00:00.000000Z] end)
    linux_usage(account, 251 * 60_000, 30_000, 15_000)

    # Cumulative projected overages of 10, 15 and 17.5 minutes cost 2, 3 and 4 cents.
    snapshot = Spend.snapshot(account, @period)
    assert snapshot["runners"] == %{actual: 0, projected: 2}
    assert snapshot["remote_execution"] == %{actual: 0, projected: 1}
    assert snapshot["sandboxes"] == %{actual: 0, projected: 1}
  end

  test "remote execution spends the remaining Linux tier and sandboxes cross the next cent", %{account: account} do
    stub(DateTime, :utc_now, fn -> ~U[2026-11-04 00:00:00.000000Z] end)
    linux_usage(account, 249 * 60_000 + 30_000, 60_000, 24_000)

    # Five free minutes remain. Remote execution adds 1.2 cents and sandboxes add 0.96.
    snapshot = Spend.snapshot(account, @period)
    assert snapshot["runners"].projected == 0
    assert snapshot["remote_execution"].projected == 1
    assert snapshot["sandboxes"].projected == 1
  end

  test "does not infer a total from partial projections", %{account: account} do
    stub(CacheVolumeBilling, :period_breakdown, fn _, _ -> %{history_complete: false} end)
    snapshot = Spend.snapshot(account, @period)
    assert snapshot["cache"].projected == 0
    assert snapshot["storage"] == %{actual: 0, projected: nil}
    assert snapshot["all"] == %{actual: 0, projected: nil}
  end

  test "does not extrapolate trial usage into paid compute", %{account: account} do
    account = %{account | runner_trial_started_at: @start, runner_trial_ended_at: ~U[2026-11-10 00:00:00Z]}
    snapshot = Spend.snapshot(account, @period)

    for key <- ~w(runners remote_execution sandboxes all) do
      assert is_nil(snapshot[key].projected)
    end

    assert snapshot["tests"].projected == 0
  end

  test "does not extrapolate early or closed periods", %{account: account} do
    for now <- [~U[2026-11-02 00:00:00.000000Z], ~U[2026-12-02 00:00:00.000000Z]] do
      stub(DateTime, :utc_now, fn -> now end)
      snapshot = Spend.snapshot(account, @period)
      assert is_nil(snapshot["runners"].projected)
      assert is_nil(snapshot["cache"].projected)
      assert is_nil(snapshot["tests"].projected)
      assert is_nil(snapshot["all"].projected)
    end
  end

  test "does not treat free usage as billed spend" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    snapshot = Spend.snapshot(account, @period)
    assert map_size(snapshot) == 7
    assert Enum.all?(snapshot, fn {_, row} -> row == %{actual: 0, projected: nil} end)
  end

  defp linux_usage(account, runner_ms, remote_ms, sandbox_ms) do
    stub(RunnerBilling, :compute_units_by_platform, fn _, _, _ -> [%{platform: :linux, total_units: runner_ms}] end)

    stub(RunnerBilling, :compute_milliseconds_per_bucket, fn
      _, _, _, :day, [platforms: [:linux]] -> [{~D[2026-11-02], runner_ms}]
      _, _, _, :day, _ -> []
    end)

    IngestRepo.insert_all(UsageEvent, [
      %{
        id: UUIDv7.generate(),
        account_id: account.id,
        project_id: 1,
        sandbox_id: UUIDv7.generate(),
        mode: "scheduled",
        vcpus: 2,
        memory_mb: 8192,
        duration_ms: remote_ms,
        inserted_at: ~N[2026-11-02 00:00:00.000000]
      }
    ])

    stub(Environment, :sandboxes_billing_starts_at, fn -> @start end)
    days = [%{date: ~D[2026-11-02], macos_ms: 0, linux_vcpu_ms: 3 * sandbox_ms, linux_gib_ms: 0}]
    stub(Analytics, :billable_usage, fn _, _, _ -> days end)
    stub(Analytics, :billable_usage, fn _, _, _, _ -> days end)
  end
end
