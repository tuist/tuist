defmodule Tuist.Runners.ConcurrencyTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts.Account
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.ConcurrencyHistory
  alias Tuist.Runners.ConcurrencyLimit
  alias Tuist.Runners.ConcurrencySession
  alias Tuist.Runners.RunnerSession

  test "returns the default platform limits and empty usage" do
    account = account_fixture()

    assert Concurrency.summaries(account) == [
             %{
               platform: :linux,
               used_vcpus: 0,
               used_memory_gb: 0,
               limit_vcpus: 16,
               limit_memory_gb: 64
             },
             %{
               platform: :macos,
               used_vcpus: 0,
               used_memory_gb: 0,
               limit_vcpus: 16,
               limit_memory_gb: 48
             }
           ]
  end

  test "creates default platform limits for organization accounts" do
    organization = organization_fixture()

    assert Concurrency.limits_for(organization.account, :linux) == %{vcpus: 16, memory_gb: 64}
    assert Concurrency.limits_for(organization.account, :macos) == %{vcpus: 16, memory_gb: 48}
  end

  test "database creates default limits for accounts inserted by an old replica" do
    user = user_fixture()
    Repo.delete!(user.account)

    {:ok, account} =
      %Account{}
      |> Account.create_changeset(%{
        name: user.account.name,
        billing_email: user.email,
        user_id: user.id
      })
      |> Repo.insert()

    assert Concurrency.limits_for(account, :linux) == %{vcpus: 16, memory_gb: 64}
    assert Concurrency.limits_for(account, :macos) == %{vcpus: 16, memory_gb: 48}
  end

  test "updates each platform's limits independently" do
    account = account_fixture()

    assert {:ok, _account} =
             Concurrency.update_limits(account, %{
               "runner_linux_vcpus_limit" => "48",
               "runner_linux_memory_gb_limit" => "96",
               "runner_macos_vcpus_limit" => "18",
               "runner_macos_memory_gb_limit" => "42"
             })

    assert Concurrency.limits_for(account, :linux) == %{vcpus: 48, memory_gb: 96}
    assert Concurrency.limits_for(account, :macos) == %{vcpus: 18, memory_gb: 42}
  end

  test "summarizes active resource usage independently by platform" do
    account = account_fixture()

    assert {:ok, _} =
             Claims.attempt(10_001, account.id, "linux-pool", "linux-pod", %{
               platform: :linux,
               vcpus: 2,
               memory_gb: 8
             })

    assert {:ok, _} =
             Claims.attempt(10_002, account.id, "macos-pool", "macos-pod", %{
               platform: :macos,
               vcpus: 6,
               memory_gb: 14
             })

    summaries = Map.new(Concurrency.summaries(account), &{&1.platform, &1})

    assert summaries.linux.used_vcpus == 2
    assert summaries.linux.used_memory_gb == 8
    assert summaries.macos.used_vcpus == 6
    assert summaries.macos.used_memory_gb == 14
  end

  test "rejects non-positive limits" do
    account = account_fixture()

    assert {:error, changeset} =
             Concurrency.update_limits(account, %{"runner_macos_vcpus_limit" => "0"})

    assert "must be greater than 0" in errors_on(changeset).runner_macos_vcpus_limit
  end

  test "records every actual manual change atomically, without inventing older limits" do
    account = account_fixture()
    before_creation = DateTime.add(DateTime.utc_now(), -1, :hour)
    {:ok, _} = Concurrency.update_limits(account, %{runner_macos_vcpus_limit: 24, runner_macos_memory_gb_limit: 72})
    {:ok, _} = Concurrency.update_limits(account, %{runner_macos_vcpus_limit: 24})

    {:error, :test_rollback} =
      Repo.transaction(fn ->
        {:ok, _} = Concurrency.update_limits(account, %{runner_macos_vcpus_limit: 32})
        Repo.rollback(:test_rollback)
      end)

    history = ConcurrencyHistory.between(account.id, before_creation, DateTime.utc_now())
    macos = Enum.filter(history, &(&1.platform == :macos))
    assert [%{source: "initial", vcpus: 16}, %{source: "manual", vcpus: 24}] = macos
    refute ConcurrencyHistory.at(history, :macos, before_creation)
    assert Concurrency.limits_for(account, :macos) == %{vcpus: 24, memory_gb: 72}

    initial = hd(macos)
    change = List.last(macos)
    series = ConcurrencyHistory.series(history, [before_creation, initial.recorded_at, change.recorded_at])
    assert series.macos.vcpus == [nil, 16, 24]
    assert series.macos.memory_gb == [nil, 48, 72]
    assert series.linux.vcpus == [nil, 16, 16]
  end

  test "checks capacity using a pure resource comparison" do
    used = %{vcpus: 6, memory_gb: 14}
    limit = %{vcpus: 12, memory_gb: 28}

    assert Concurrency.fits?(used, limit, %{vcpus: 6, memory_gb: 14})
    refute Concurrency.fits?(used, limit, %{vcpus: 7, memory_gb: 14})
    refute Concurrency.fits?(used, limit, %{vcpus: 6, memory_gb: 15})
    refute Concurrency.fits?(used, limit, %{vcpus: -1, memory_gb: 14})
  end

  test "returns exact peak resource usage per platform and time bucket" do
    account = account_fixture()
    start_dt = datetime("2026-07-10T10:00:00Z")
    end_dt = datetime("2026-07-10T14:00:00Z")

    replica_fixture(account,
      platform: "linux",
      vcpus: 4,
      memory_gb: 8,
      started_at: datetime("2026-07-10T10:10:00Z"),
      released_at: datetime("2026-07-10T11:40:00Z")
    )

    replica_fixture(account,
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      started_at: datetime("2026-07-10T10:30:00Z"),
      released_at: datetime("2026-07-10T10:45:00Z")
    )

    replica_fixture(account,
      platform: "macos",
      vcpus: 6,
      memory_gb: 14,
      started_at: datetime("2026-07-10T12:10:00Z"),
      released_at: datetime("2026-07-10T12:50:00Z")
    )

    replica_fixture(account,
      platform: "macos",
      vcpus: 6,
      memory_gb: 14,
      started_at: datetime("2026-07-10T12:20:00Z"),
      released_at: datetime("2026-07-10T12:40:00Z")
    )

    usage = Concurrency.usage_over_time(account.id, start_dt, end_dt, :hour)

    assert length(usage.dates) == 5
    assert usage.linux.vcpus == [8, 4, 0, 0, 0]
    assert usage.linux.memory_gb == [24, 8, 0, 0, 0]
    assert usage.macos.vcpus == [0, 0, 12, 0, 0]
    assert usage.macos.memory_gb == [0, 0, 28, 0, 0]
  end

  test "buckets by day as well as by hour" do
    account = account_fixture()

    replica_fixture(account,
      platform: "linux",
      vcpus: 4,
      memory_gb: 8,
      started_at: datetime("2026-07-11T10:10:00Z"),
      released_at: datetime("2026-07-11T11:40:00Z")
    )

    usage =
      Concurrency.usage_over_time(
        account.id,
        datetime("2026-07-10T00:00:00Z"),
        datetime("2026-07-12T00:00:00Z"),
        :day
      )

    assert usage.linux.vcpus == [0, 4, 0]
  end

  test "keeps hourly resolution across a 30-day window" do
    account = account_fixture()
    end_dt = datetime("2026-07-10T14:37:00Z")
    start_dt = DateTime.add(end_dt, -30, :day)

    usage = Concurrency.usage_over_time(account.id, start_dt, end_dt, :hour)

    assert length(usage.dates) == 721
    assert Enum.all?(usage.dates, &(&1.minute == 0 and &1.second == 0))
    assert length(usage.linux.vcpus) == 721
    assert length(usage.macos.memory_gb) == 721
  end

  # The tailer is at-least-once, so one session can land more than
  # once. Counting both would double its resources.
  test "counts a session once when it has been ingested more than once" do
    account = account_fixture()
    session_id = System.unique_integer([:positive])

    for released_at <- [datetime("2026-07-10T10:40:00Z"), datetime("2026-07-10T10:50:00Z")] do
      replica_fixture(account,
        id: session_id,
        platform: "linux",
        vcpus: 4,
        memory_gb: 16,
        started_at: datetime("2026-07-10T10:10:00Z"),
        released_at: released_at
      )
    end

    usage =
      Concurrency.usage_over_time(
        account.id,
        datetime("2026-07-10T10:00:00Z"),
        datetime("2026-07-10T12:00:00Z"),
        :hour
      )

    assert usage.linux.vcpus == [4, 0, 0]
    assert usage.linux.memory_gb == [16, 0, 0]
  end

  test "counts a session claimed before the window that is still holding its slot inside it" do
    account = account_fixture()

    replica_fixture(account,
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      started_at: datetime("2026-07-10T10:00:00Z"),
      released_at: datetime("2026-07-10T16:00:00Z")
    )

    usage =
      Concurrency.usage_over_time(
        account.id,
        datetime("2026-07-10T12:00:00Z"),
        datetime("2026-07-10T16:00:00Z"),
        :hour
      )

    assert usage.linux.vcpus == [4, 4, 4, 4, 0]
  end

  test "ignores sessions belonging to another account" do
    account = account_fixture()
    other = account_fixture()

    replica_fixture(other,
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      started_at: datetime("2026-07-10T10:10:00Z"),
      released_at: datetime("2026-07-10T10:40:00Z")
    )

    usage =
      Concurrency.usage_over_time(
        account.id,
        datetime("2026-07-10T10:00:00Z"),
        datetime("2026-07-10T11:00:00Z"),
        :hour
      )

    assert usage.linux.vcpus == [0, 0]
  end

  defp replica_fixture(account, attrs) do
    attrs = Map.new(attrs)
    started_at = Map.fetch!(attrs, :started_at)

    defaults = %{
      id: System.unique_integer([:positive]),
      account_id: account.id,
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      started_at: started_at,
      released_at: started_at,
      source_updated_at: started_at,
      ingested_at: DateTime.utc_now()
    }

    {1, _} = IngestRepo.insert_all(ConcurrencySession, [Map.merge(defaults, attrs)])

    :ok
  end

  defp datetime(value) do
    {:ok, datetime, 0} = DateTime.from_iso8601(value)
    %{datetime | microsecond: {0, 6}}
  end

  describe "headroom_jobs/2" do
    test "returns how many more jobs of the shape fit under the limit" do
      account = pro_account_fixture()

      # Default macOS limit is 16 vCPU / 48 GB; an 8/24 shape fits twice.
      assert Concurrency.headroom_jobs(account.id, %{platform: :macos, vcpus: 8, memory_gb: 24}) ==
               2
    end

    test "shrinks as claims consume the limit and reaches 0 at the cap" do
      account = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} =
               Claims.attempt(11_001, account.id, "macos-pool", "macos-pod-1", shape)

      assert Concurrency.headroom_jobs(account.id, shape) == 1

      assert {:ok, _} =
               Claims.attempt(11_002, account.id, "macos-pool", "macos-pod-2", shape)

      assert Concurrency.headroom_jobs(account.id, shape) == 0
    end

    # The whole point of the function: it must admit exactly what
    # `fits?/3` would admit, or the autoscaler sizes for jobs dispatch
    # then refuses (or starves a pool that could have been served).
    test "agrees with fits?/3 at the boundary" do
      account = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} =
               Claims.attempt(11_101, account.id, "macos-pool", "macos-pod-1", shape)

      headroom = Concurrency.headroom_jobs(account.id, shape)
      limit = Concurrency.limits_for(account.id, :macos)
      used = Map.fetch!(Concurrency.usage_by_platform(account.id), :macos)

      # `headroom` more jobs fit...
      nth = %{vcpus: shape.vcpus * headroom, memory_gb: shape.memory_gb * headroom}
      assert Concurrency.fits?(used, limit, nth)

      # ...and one beyond that does not.
      beyond = %{
        vcpus: shape.vcpus * (headroom + 1),
        memory_gb: shape.memory_gb * (headroom + 1)
      }

      refute Concurrency.fits?(used, limit, beyond)
    end

    test "is bounded by whichever resource runs out first" do
      account = pro_account_fixture()

      # Default macOS limit 16 vCPU / 48 GB. This shape is cheap on CPU
      # (16 fit) but memory-heavy (2 fit), so memory decides.
      assert Concurrency.headroom_jobs(account.id, %{platform: :macos, vcpus: 1, memory_gb: 24}) ==
               2
    end

    test "never returns negative when usage already exceeds the limit" do
      account = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} = Claims.attempt(11_201, account.id, "macos-pool", "p1", shape)
      assert {:ok, _} = Claims.attempt(11_202, account.id, "macos-pool", "p2", shape)

      {:ok, _} = Concurrency.update_limits(account, %{"runner_macos_vcpus_limit" => "6"})

      assert Concurrency.headroom_jobs(account.id, shape) == 0
    end

    # Runs on the autoscaler poll path: one bad account must not raise
    # and take the whole fleet's demand signal down with it.
    test "returns 0 for unknown accounts and malformed shapes" do
      account = pro_account_fixture()

      assert Concurrency.headroom_jobs(-1, %{platform: :macos, vcpus: 8, memory_gb: 24}) == 0
      assert Concurrency.headroom_jobs(account.id, %{platform: :macos, vcpus: 0, memory_gb: 14}) == 0
      assert Concurrency.headroom_jobs(account.id, %{platform: :bsd, vcpus: 1, memory_gb: 1}) == 0
      assert Concurrency.headroom_jobs(account.id, %{}) == 0
    end
  end

  describe "usage_snapshot/2 and headroom_from_snapshot/3" do
    test "separates a missing limit row from a genuinely exhausted one" do
      capped = pro_account_fixture()
      unlimited = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} = Claims.attempt(11_401, capped.id, "macos-pool", "p1", shape)
      assert {:ok, _} = Claims.attempt(11_402, capped.id, "macos-pool", "p2", shape)
      Repo.delete_all(from(limit in ConcurrencyLimit, where: limit.account_id == ^unlimited.id))

      snapshot = Concurrency.usage_snapshot([capped.id, unlimited.id], :macos)

      assert Concurrency.headroom_from_snapshot(snapshot, capped.id, shape) == {:ok, 0}
      assert Concurrency.headroom_from_snapshot(snapshot, unlimited.id, shape) == {:error, :missing_limit}
    end

    test "one snapshot serves several shapes without re-reading" do
      account = pro_account_fixture()
      snapshot = Concurrency.usage_snapshot([account.id], :macos)

      assert Concurrency.headroom_from_snapshot(snapshot, account.id, %{platform: :macos, vcpus: 8, memory_gb: 24}) ==
               {:ok, 2}

      assert Concurrency.headroom_from_snapshot(snapshot, account.id, %{platform: :macos, vcpus: 1, memory_gb: 24}) ==
               {:ok, 2}

      assert Concurrency.headroom_from_snapshot(snapshot, account.id, %{platform: :macos, vcpus: 16, memory_gb: 48}) ==
               {:ok, 1}
    end
  end

  describe "headroom_jobs_by_account/2" do
    test "agrees with headroom_jobs/2 for every account" do
      first = pro_account_fixture()
      second = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert {:ok, _} = Claims.attempt(11_301, first.id, "macos-pool", "p1", shape)

      assert Concurrency.headroom_jobs_by_account([first.id, second.id], shape) == %{
               first.id => Concurrency.headroom_jobs(first.id, shape),
               second.id => Concurrency.headroom_jobs(second.id, shape)
             }
    end

    test "reports 0 for an account with no limit row rather than omitting it" do
      account = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}

      assert Concurrency.headroom_jobs_by_account([account.id, -1], shape) == %{
               account.id => 2,
               -1 => 0
             }
    end

    # `Claims.attempt/5` fails a missing limit row as
    # `:concurrency_limit_missing` — admission cannot proceed at all — so
    # callers that need to tell that apart from a real cap must not read
    # the 0 this returns as "at the limit".
    test "flattens a missing limit row to 0 so the autoscaler still fails closed" do
      account = pro_account_fixture()
      shape = %{platform: :macos, vcpus: 8, memory_gb: 24}
      Repo.delete_all(from(limit in ConcurrencyLimit, where: limit.account_id == ^account.id))

      assert Concurrency.headroom_jobs_by_account([account.id], shape) == %{account.id => 0}
    end

    test "returns an empty map for no accounts and 0s for a malformed shape" do
      account = pro_account_fixture()

      assert Concurrency.headroom_jobs_by_account([], %{platform: :macos, vcpus: 8, memory_gb: 24}) == %{}
      assert Concurrency.headroom_jobs_by_account([account.id], %{}) == %{account.id => 0}
    end
  end

  describe "limit_held?/5" do
    defp open_session!(account, attrs) do
      Repo.insert!(
        struct(
          RunnerSession,
          Map.merge(
            %{account_id: account.id, workflow_job_id: System.unique_integer([:positive]), fleet_name: "macos-pool"},
            attrs
          )
        )
      )
    end

    test "holds a job whose shape no longer fits next to the sessions open at an instant" do
      account = pro_account_fixture()
      at = DateTime.utc_now()
      shape = %{vcpus: 8, memory_gb: 24}

      open_session!(account, %{platform: :macos, vcpus: 8, memory_gb: 24, started_at: DateTime.add(at, -60, :second)})

      refute Concurrency.limit_held?(account.id, :macos, shape, at, at)

      open_session!(account, %{platform: :macos, vcpus: 8, memory_gb: 24, started_at: DateTime.add(at, -30, :second)})

      assert Concurrency.limit_held?(account.id, :macos, shape, at, at)
    end

    test "holding_back?/1 is true only for a queued job the limit leaves no room for" do
      account = pro_account_fixture()
      started_at = DateTime.add(DateTime.utc_now(), -60, :second)
      job = %{account_id: account.id, status: "queued", platform: "macos", vcpus: 8, memory_gb: 24}

      # The job fills the 16 vCPU / 48 GB limit exactly.
      open_session!(account, %{platform: :macos, vcpus: 8, memory_gb: 24, started_at: started_at})
      refute Concurrency.holding_back?(job)

      open_session!(account, %{platform: :macos, vcpus: 1, memory_gb: 1, started_at: started_at})
      assert Concurrency.holding_back?(job)
      refute Concurrency.holding_back?(%{job | platform: "linux"})
      refute Concurrency.holding_back?(%{job | status: "running"})
    end

    test "holds a job the limit blocked only between the ends of its wait" do
      account = pro_account_fixture()
      enqueued_at = DateTime.utc_now()
      shape = %{vcpus: 8, memory_gb: 24}

      open_session!(account, %{
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        started_at: DateTime.add(enqueued_at, -60, :second)
      })

      # Fills the limit from 60 s to 120 s into a 300 s wait; both ends
      # have room for the job.
      open_session!(account, %{
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        started_at: DateTime.add(enqueued_at, 60, :second),
        ended_at: DateTime.add(enqueued_at, 120, :second)
      })

      refute Concurrency.limit_held?(account.id, :macos, shape, enqueued_at, DateTime.add(enqueued_at, 50, :second))
      assert Concurrency.limit_held?(account.id, :macos, shape, enqueued_at, DateTime.add(enqueued_at, 300, :second))

      refute Concurrency.limit_held?(
               account.id,
               :macos,
               shape,
               DateTime.add(enqueued_at, 120, :second),
               DateTime.add(enqueued_at, 300, :second)
             )
    end

    test "counts only sessions open at the instant, on the job's platform" do
      account = pro_account_fixture()
      at = DateTime.utc_now()
      shape = %{vcpus: 8, memory_gb: 24}

      open_session!(account, %{
        platform: :macos,
        vcpus: 12,
        memory_gb: 28,
        started_at: DateTime.add(at, -600, :second),
        ended_at: DateTime.add(at, -60, :second)
      })

      open_session!(account, %{platform: :macos, vcpus: 16, memory_gb: 48, started_at: DateTime.add(at, 60, :second)})
      open_session!(account, %{platform: :linux, vcpus: 32, memory_gb: 64, started_at: DateTime.add(at, -60, :second)})

      refute Concurrency.limit_held?(account.id, :macos, shape, at, DateTime.add(at, 30, :second))
      assert Concurrency.limit_held?(account.id, :macos, shape, at, DateTime.add(at, 120, :second))
    end

    test "a later increase does not erase a historical limit hold" do
      account = pro_account_fixture()
      held_at = DateTime.utc_now()
      shape = %{vcpus: 8, memory_gb: 24}

      open_session!(account, %{
        platform: :macos,
        vcpus: 16,
        memory_gb: 48,
        started_at: DateTime.add(held_at, -30, :second)
      })

      {:ok, _} = Concurrency.update_limits(account, %{runner_macos_vcpus_limit: 32, runner_macos_memory_gb_limit: 96})
      assert Concurrency.limit_held?(account.id, :macos, shape, held_at, held_at)
      refute Concurrency.limit_held?(account.id, :macos, shape, DateTime.utc_now(), DateTime.utc_now())

      refute Concurrency.limit_held?(
               account.id,
               :macos,
               shape,
               DateTime.add(held_at, -1, :day),
               DateTime.add(held_at, -1, :day)
             )
    end

    test "never holds a job without a shape or an account without a limit" do
      account = pro_account_fixture()

      Repo.delete_all(
        from(limit in ConcurrencyLimit, where: limit.account_id == ^account.id and limit.platform == :macos)
      )

      now = DateTime.utc_now()

      refute Concurrency.limit_held?(account.id, :macos, %{vcpus: 8, memory_gb: 24}, now, now)
      refute Concurrency.limit_held?(account.id, :linux, %{vcpus: 0, memory_gb: 0}, now, now)
    end
  end

  # Two baseline macOS jobs and 32 Linux vCPUs, the paid plans' limits.
  # A paid account whose macOS limit is two baseline guests (16 vCPU / 48 GB),
  # small enough for the tests to fill.
  defp pro_account_fixture do
    account = account_fixture()
    Concurrency.raise_to_plan_defaults(account, :pro)

    ConcurrencyLimit
    |> where([l], l.account_id == ^account.id and l.platform == :macos)
    |> Repo.update_all(set: [vcpus: 16, memory_gb: 48])

    account
  end
end
