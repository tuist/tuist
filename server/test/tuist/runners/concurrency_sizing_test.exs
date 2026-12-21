defmodule Tuist.Runners.ConcurrencySizingTest do
  # Sizing intentionally shares a transaction-level fleet budget lock.
  use TuistTestSupport.Cases.DataCase, async: false

  import Ecto.Query
  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.BillingFixtures

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.ConcurrencyHistory
  alias Tuist.Runners.ConcurrencySizing
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Workers.ConcurrencySizingWorker
  alias Tuist.Runners.WorkflowJobs

  setup :set_mimic_from_context

  setup do
    stub(Tuist.FeatureFlags, :runner_concurrency_growth_enabled?, fn _ -> true end)
    account = account_fixture()
    subscription_fixture(account_id: account.id, plan: :pro)
    %{account: account, now: DateTime.utc_now()}
  end

  test "grows a paid account for a blocked job, preserves admission and records an idempotent history", %{
    account: account,
    now: now
  } do
    # Pro starts at six macOS guests; a burst of three more queued jobs gets
    # room for all three in one step, plus 25% headroom: 72/216 → 90/270,
    # rounded to whole guests.
    fill_macos(account)
    for _ <- 1..3, do: queue(account, now)

    assert {:ok, %{vcpus: 96, memory_gb: 288}} = ConcurrencySizing.grow(account, :macos, :queue, now)
    assert Concurrency.limits_for(account, :linux) == %{vcpus: 64, memory_gb: 128}
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, now)

    changes = Repo.all(from h in ConcurrencyHistory, where: h.account_id == ^account.id and h.source == "automatic")
    assert [%{platform: :macos, vcpus: 96, memory_gb: 288, reason: "queue:" <> _}] = changes

    for n <- 1..6 do
      assert {:ok, _} =
               Claims.attempt(unique_id(), account.id, "macos-pool", "after-growth-#{n}", %{
                 platform: :macos,
                 vcpus: 8,
                 memory_gb: 24
               })
    end

    assert {:error, {:concurrency_limit_reached, _}} =
             Claims.attempt(unique_id(), account.id, "macos-pool", "still-bounded", %{
               platform: :macos,
               vcpus: 8,
               memory_gb: 24
             })
  end

  test "does not resize Air, disabled runners, or an operator-held account", %{now: now, account: paid} do
    air = account_fixture()

    for account <- [air, paid] do
      fill_macos(account)
      queue(account, now)
    end

    assert {:ok, :unchanged} = ConcurrencySizing.grow(air, :macos, :queue, now)
    stub(Environment, :runners_available?, fn -> false end)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(paid, :macos, :queue, now)
    stub(Tuist.FeatureFlags, :runner_concurrency_growth_enabled?, fn _ -> false end)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(paid, :macos, :queue, now)
  end

  test "does not mistake free account headroom, stale queues or invalid shapes for pressure", %{
    account: account,
    now: now
  } do
    job_id = queue(account, now)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, now)
    fill_macos(account)

    Repo.query!("UPDATE runner_workflow_jobs SET enqueued_at = $1 WHERE workflow_job_id = $2", [
      DateTime.add(now, -3601, :second),
      job_id
    ])

    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, now)

    Repo.query!("UPDATE runner_workflow_jobs SET enqueued_at = $1, vcpus = 1000 WHERE workflow_job_id = $2", [
      DateTime.add(now, -120, :second),
      job_id
    ])

    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, now)
  end

  test "a refused claim sizes its account once its job has waited 15 seconds", %{account: account, now: now} do
    fill_macos(account)
    job_id = queue(account, now)

    Repo.query!("UPDATE runner_workflow_jobs SET enqueued_at = $1 WHERE workflow_job_id = $2", [
      DateTime.add(now, -20, :second),
      job_id
    ])

    assert :ok = ConcurrencySizing.request(account.id, :macos)
    assert :ok = ConcurrencySizing.request(account.id, :macos)
    assert [%{args: args, scheduled_at: scheduled_at}] = all_enqueued(worker: ConcurrencySizingWorker)
    assert args == %{"account_id" => account.id, "platform" => "macos"}
    assert DateTime.diff(scheduled_at, DateTime.utc_now()) in 10..15

    # The held job plus 25% headroom: 56/168 → 70/210, rounded to whole guests.
    assert :ok = perform_job(ConcurrencySizingWorker, args)
    assert Concurrency.limits_for(account, :macos) == %{vcpus: 72, memory_gb: 216}
  end

  test "recurring sizing ignores a single spike and separates CPU from memory", %{account: account, now: now} do
    # Second-highest peak 56/168 plus 25%: 70/210, rounded to whole guests.
    for days_ago <- [2, 4], _ <- 1..7, do: session(account, now, days_ago, :macos, 8, 24)
    for _ <- 1..20, do: session(account, now, 1, :macos, 8, 24)
    assert {:ok, %{vcpus: 72, memory_gb: 216}} = ConcurrencySizing.grow(account, :macos, :daily, now)

    # 80/320 plus 25%: memory-heavy jobs grow memory further than CPU.
    for days_ago <- [2, 4], _ <- 1..10, do: session(account, now, days_ago, :linux, 8, 32)
    assert {:ok, %{vcpus: 100, memory_gb: 400}} = ConcurrencySizing.grow(account, :linux, :daily, now)
  end

  test "one active day is not recurring demand, and completion prevents phantom overlaps", %{account: account, now: now} do
    for _ <- 1..4, do: session(account, now, 1, :macos, 8, 24)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :daily, now)

    # On another day four pods were reclaimed sequentially: old sessions lack
    # ended_at, but recorded job completion must keep their peaks at one pod.
    for offset <- 0..3 do
      row = session(account, now, 3, :macos, 8, 24, offset * 120)

      Repo.update_all(from(s in RunnerSession, where: s.id == ^row.id),
        set: [ended_at: nil, job_ended_at: DateTime.add(row.started_at, 60, :second)]
      )
    end

    # With no release or completion evidence at all, an orphan is not
    # affirmative evidence of hours of concurrent demand.
    for _ <- 1..4 do
      row = session(account, now, 5, :macos, 8, 24)
      Repo.update_all(from(s in RunnerSession, where: s.id == ^row.id), set: [ended_at: nil])
    end

    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :daily, now)
  end

  test "honors the absolute ceiling without reducing existing grants", %{account: account, now: now} do
    # Forty guests a day ask for 400/1200 with headroom; 50% of 320/960 would
    # allow 480/1440, so the ceiling is what stops it.
    configure_macos(account, 320, 960, now)
    for days_ago <- [1, 2], _ <- 1..40, do: session(account, now, days_ago, :macos, 8, 24)
    assert {:ok, %{vcpus: 384, memory_gb: 1152}} = ConcurrencySizing.grow(account, :macos, :daily, now)

    # A larger contract remains above the automatic ceiling, untouched.
    configure_macos(account, 448, 1344, now)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :daily, now)
    assert Concurrency.limits_for(account, :macos) == %{vcpus: 448, memory_gb: 1344}
  end

  test "grows a low limit hourly and past doubling, a high one at most 50% a day", %{account: account, now: now} do
    configure_macos(account, 8, 24, now)
    claim_macos(account, 1)

    # 8 → 32 vCPU: room for both queued jobs and one more guest of headroom,
    # four times the limit in one step.
    for _ <- 1..2, do: queue(account, now)
    assert {:ok, %{vcpus: 32, memory_gb: 96}} = ConcurrencySizing.grow(account, :macos, :queue, now)

    # Below the threshold the cooldown is an hour.
    claim_macos(account, 3)
    queue(account, DateTime.add(now, 30, :minute))
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, DateTime.add(now, 30, :minute))

    # Ten more queued jobs ask for 104/312; fast growth stops at the threshold.
    later = DateTime.add(now, 2, :hour)
    for _ <- 1..10, do: queue(account, later)
    assert {:ok, %{vcpus: 96, memory_gb: 288}} = ConcurrencySizing.grow(account, :macos, :queue, later)

    # At the threshold, the next growth waits a full day.
    claim_macos(account, 8)
    queue(account, DateTime.add(now, 4, :hour))
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, DateTime.add(now, 4, :hour))

    next_day = DateTime.add(now, 26, :hour)
    # Ten more queued jobs ask for well past 50%; one step stops at 144/432.
    for _ <- 1..10, do: queue(account, next_day)
    assert {:ok, %{vcpus: 144, memory_gb: 432}} = ConcurrencySizing.grow(account, :macos, :queue, next_day)

    # Past the threshold a step adds at most 50%, here 128 → 192 on Linux.
    {:ok, _} = Concurrency.update_limits(account, %{runner_linux_vcpus_limit: 128, runner_linux_memory_gb_limit: 512})

    Repo.update_all(from(h in ConcurrencyHistory, where: h.account_id == ^account.id and h.platform == :linux),
      set: [recorded_at: DateTime.add(now, -2, :day)]
    )

    for days_ago <- [1, 2], _ <- 1..30, do: session(account, now, days_ago, :linux, 8, 32)
    assert {:ok, %{vcpus: 192, memory_gb: 768}} = ConcurrencySizing.grow(account, :linux, :daily, now)
  end

  test "a low limit grows to the hour's peak demand, not only what waits now", %{account: account, now: now} do
    # Twenty minutes ago twelve 8 vCPU/32 GB jobs ran at once, which the 64/128
    # Pro default held back. Now one more waits behind a full limit.
    for _ <- 1..12 do
      ran(account, DateTime.add(now, -40, :minute), DateTime.add(now, -39, :minute), DateTime.add(now, -20, :minute))
    end

    # Neither a job that never started nor one that ran before the hour is demand.
    skipped = ran(account, DateTime.add(now, -30, :minute), nil, DateTime.add(now, -30, :minute))
    Repo.query!("UPDATE runner_workflow_jobs SET vcpus = 16, memory_gb = 64 WHERE workflow_job_id = $1", [skipped])

    for _ <- 1..20,
        do: ran(account, DateTime.add(now, -3, :hour), DateTime.add(now, -3, :hour), DateTime.add(now, -2, :hour))

    fill(account, :linux)
    queue(account, now, :linux, 8, 32)

    # Waiting now is 72/160; the hour's peak is 96/384, plus 25%: 120/480.
    assert {:ok, %{vcpus: 120, memory_gb: 480}} = ConcurrencySizing.grow(account, :linux, :queue, now)
  end

  test "manual edits get a cooldown and rejected sizing spends no fleet budget", %{account: account, now: now} do
    fill_macos(account)
    queue(account, now)
    Concurrency.update_limits(account, %{runner_macos_vcpus_limit: 16, runner_macos_memory_gb_limit: 49})
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :macos, :queue, now)

    for n <- 1..5 do
      Repo.insert!(%ConcurrencyHistory{
        account_id: account.id,
        platform: :linux,
        vcpus: 32 + n,
        memory_gb: 64,
        source: "automatic",
        reason: "budget",
        recorded_at: DateTime.add(now, -120, :second)
      })
    end

    other = account_fixture()
    subscription_fixture(account_id: other.id, plan: :enterprise)
    fill_macos(other)
    queue(other, now)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(other, :macos, :queue, now)
    Repo.delete_all(from h in ConcurrencyHistory, where: h.account_id == ^account.id and h.reason == "budget")
    # 56/168 waiting plus 25% headroom, rounded to whole guests.
    assert {:ok, %{vcpus: 72, memory_gb: 216}} = ConcurrencySizing.grow(other, :macos, :queue, now)
  end

  # Fills the account's whole macOS limit with one claim, whatever its plan.
  defp fill_macos(account), do: fill(account, :macos)

  defp fill(account, platform) do
    limit = Concurrency.limits_for(account, platform)

    assert {:ok, _} =
             Claims.attempt(
               unique_id(),
               account.id,
               "#{platform}-pool",
               "full-#{account.id}-#{platform}",
               Map.put(limit, :platform, platform)
             )
  end

  defp claim_macos(account, count) do
    for _ <- 1..count do
      assert {:ok, _} =
               Claims.attempt(unique_id(), account.id, "macos-pool", "pod-#{unique_id()}", %{
                 platform: :macos,
                 vcpus: 8,
                 memory_gb: 24
               })
    end
  end

  defp queue(account, now, platform \\ :macos, vcpus \\ 8, memory_gb \\ 24) do
    id = unique_id()

    :ok =
      WorkflowJobs.upsert_queued(%{
        account_id: account.id,
        workflow_job_id: id,
        fleet_name: "#{platform}-pool",
        platform: Atom.to_string(platform),
        vcpus: vcpus,
        memory_gb: memory_gb,
        enqueued_at: DateTime.add(now, -120, :second)
      })

    id
  end

  # A finished 8 vCPU/32 GB Linux job; without `started_at` it never ran.
  defp ran(account, enqueued_at, started_at, completed_at) do
    id = queue(account, DateTime.add(enqueued_at, 120, :second), :linux, 8, 32)

    Repo.query!(
      "UPDATE runner_workflow_jobs SET status = 'completed', started_at = $1, completed_at = $2 WHERE workflow_job_id = $3",
      [started_at, completed_at, id]
    )

    id
  end

  defp session(account, now, days_ago, platform, vcpus, memory_gb, offset \\ 0) do
    started_at =
      now
      |> DateTime.to_date()
      |> Date.add(-days_ago)
      |> DateTime.new!(~T[12:00:00.000000], "Etc/UTC")
      |> DateTime.add(offset, :second)

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: unique_id(),
      fleet_name: "#{platform}-pool",
      platform: platform,
      vcpus: vcpus,
      memory_gb: memory_gb,
      started_at: started_at,
      ended_at: DateTime.add(started_at, 60, :second)
    })
  end

  defp configure_macos(account, cpu, memory, now) do
    limits = %{runner_macos_vcpus_limit: cpu, runner_macos_memory_gb_limit: memory}
    {:ok, _} = Concurrency.update_limits(account, limits)

    Repo.update_all(from(h in ConcurrencyHistory, where: h.account_id == ^account.id and h.platform == :macos),
      set: [recorded_at: DateTime.add(now, -8, :day)]
    )
  end

  defp unique_id, do: System.unique_integer([:positive])
end
