defmodule Tuist.Runners.LearnedWarmFloorsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.IngestRepo
  alias Tuist.Runners.Job
  alias Tuist.Runners.LearnedWarmFloors

  defp unique_fleet, do: "fleet-learned-#{System.unique_integer([:positive])}"

  defp job!(fleet, enqueued_at, opts \\ []) do
    row = %{
      workflow_job_id: Keyword.get(opts, :workflow_job_id, System.unique_integer([:positive])),
      account_id: Keyword.get(opts, :account_id, 1),
      fleet_name: fleet,
      repository: "acme/app",
      status: Keyword.get(opts, :status, "queued"),
      conclusion: Keyword.get(opts, :conclusion, ""),
      enqueued_at: enqueued_at,
      updated_at: Keyword.get(opts, :updated_at, enqueued_at)
    }

    {1, _} = IngestRepo.insert_all(Job, [row])
    row.workflow_job_id
  end

  # `count` jobs enqueued one second apart, starting at `start`.
  defp burst!(fleet, start, count, opts \\ []) do
    for i <- 0..(count - 1), do: job!(fleet, DateTime.add(start, i, :second), opts)
  end

  # `count` single jobs an hour apart, the newest `newest_ago` seconds ago,
  # inserted in one batch.
  defp singles!(fleet, newest_ago, count) do
    rows =
      for i <- 0..(count - 1) do
        enqueued_at = ago(newest_ago + i * 3600)

        %{
          workflow_job_id: System.unique_integer([:positive]),
          account_id: 1,
          fleet_name: fleet,
          repository: "acme/app",
          status: "queued",
          conclusion: "",
          enqueued_at: enqueued_at,
          updated_at: enqueued_at
        }
      end

    {^count, _} = IngestRepo.insert_all(Job, rows)
  end

  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds, :second)

  test "is the size of the bursts a pool's jobs arrive in" do
    fleet = unique_fleet()

    # Three fan-outs of three and one single job: nine of the ten jobs
    # arrive with at most two others in the 30 s before them.
    burst!(fleet, ago(3 * 3600), 3)
    burst!(fleet, ago(2 * 3600), 3)
    burst!(fleet, ago(3600), 3)
    job!(fleet, ago(600))

    assert LearnedWarmFloors.for_fleet(fleet) == 3
  end

  test "counts a candidate pool's jobs toward its line's pool, so the candidate learns nothing" do
    line = unique_fleet()
    candidate = line <> "-candidate"

    # The line's own jobs arrive one at a time; the candidate's in a fan-out
    # of four that, counted with the line's, makes most jobs part of a burst.
    job!(line, ago(3 * 3600))
    job!(line, ago(2 * 3600))
    burst!(candidate, ago(3600), 4)

    assert LearnedWarmFloors.for_fleet(line) == 4
    assert LearnedWarmFloors.for_fleet(candidate) == 0
  end

  test "is zero for a pool with no job in the last day" do
    fleet = unique_fleet()

    burst!(fleet, ago(2 * 86_400), 3)
    burst!(fleet, ago(3 * 86_400), 3)

    assert LearnedWarmFloors.for_fleet(fleet) == 0
  end

  test "counts older jobs within the two-week history once the pool is active" do
    fleet = unique_fleet()

    burst!(fleet, ago(5 * 86_400), 4)
    burst!(fleet, ago(4 * 86_400), 4)
    burst!(fleet, ago(3 * 86_400), 4)
    burst!(fleet, ago(2 * 86_400), 4)
    job!(fleet, ago(60))

    assert LearnedWarmFloors.for_fleet(fleet) == 4
  end

  test "ignores jobs older than two weeks" do
    fleet = unique_fleet()

    burst!(fleet, ago(20 * 86_400), 6)
    job!(fleet, ago(60))

    assert LearnedWarmFloors.for_fleet(fleet) == 1
  end

  test "counts a job once however many state transitions it has" do
    fleet = unique_fleet()
    enqueued_at = ago(120)

    workflow_job_id = job!(fleet, enqueued_at)
    job!(fleet, enqueued_at, workflow_job_id: workflow_job_id, status: "claimed", updated_at: ago(110))
    job!(fleet, enqueued_at, workflow_job_id: workflow_job_id, status: "completed", updated_at: ago(30))

    assert LearnedWarmFloors.for_fleet(fleet) == 1
  end

  test "leaves out skipped jobs, which never ask for a runner" do
    fleet = unique_fleet()
    start = ago(600)

    # One fan-out of six, three of them skipped by an `if:` condition.
    burst!(fleet, start, 3)

    for i <- 3..5 do
      job!(fleet, DateTime.add(start, i, :second), status: "completed", conclusion: "skipped")
    end

    assert LearnedWarmFloors.for_fleet(fleet) == 3
  end

  test "is zero for a pool without jobs" do
    fleet = unique_fleet()

    assert LearnedWarmFloors.for_fleet(fleet) == 0
    assert LearnedWarmFloors.hours_with_jobs(fleet) == 0
  end

  test "counts the hours a pool had jobs in, not its jobs" do
    used_all_day = unique_fleet()
    nightly = unique_fleet()

    # One job in each of five hours, against one 20-job nightly fan-out
    # (spread over a minute, so it stays within one clock hour) that also
    # ran last.
    for hour <- 2..6, do: job!(used_all_day, DateTime.add(ago(hour * 3600), -1800, :second))
    an_hour_ago = ago(3600)
    nightly_start = %{an_hour_ago | minute: 0, second: 0}
    for i <- 0..19, do: job!(nightly, DateTime.add(nightly_start, i * 3, :second))

    assert LearnedWarmFloors.hours_with_jobs(used_all_day) == 5
    assert LearnedWarmFloors.hours_with_jobs(nightly) == 1
  end

  test "leaves skipped jobs out of the hours with jobs" do
    fleet = unique_fleet()

    job!(fleet, ago(60))
    job!(fleet, ago(3 * 3600), status: "completed", conclusion: "skipped")

    assert LearnedWarmFloors.hours_with_jobs(fleet) == 1
  end

  test "counts the jobs that arrived with another of the pool's jobs in the 30 s before them" do
    fleet = unique_fleet()

    # A fan-out of four (three past its first job), and two jobs a minute
    # apart, each the first of its own burst.
    burst!(fleet, ago(3600), 4)
    job!(fleet, ago(600))
    job!(fleet, ago(540))
    job!(fleet, ago(500), status: "completed", conclusion: "skipped")

    assert LearnedWarmFloors.cold_jobs(fleet) == 3
  end

  test "reports no cold jobs for a pool with no job in the last day" do
    fleet = unique_fleet()

    burst!(fleet, ago(2 * 86_400), 5)

    assert LearnedWarmFloors.cold_jobs(fleet) == 0
  end

  test "leaves out accounts with no job on the pool in the last four days" do
    fleet = unique_fleet()

    # An account that fanned out in fives until six days ago, and one that
    # still sends one job at a time.
    for days <- 6..9, do: burst!(fleet, ago(days * 86_400), 5, account_id: 2)
    job!(fleet, ago(2 * 86_400))
    job!(fleet, ago(60))

    assert LearnedWarmFloors.for_fleet(fleet) == 1
    assert LearnedWarmFloors.account_ids(fleet) == [1]
    assert LearnedWarmFloors.cold_jobs(fleet) == 0
  end

  describe "fast growth" do
    # A pool with 300 single jobs over the last two weeks that started
    # fanning out in tens in the last few hours.
    defp new_fan_outs!(fleet, fan_outs) do
      singles!(fleet, 7 * 3600, 300)
      for hours <- fan_outs, do: burst!(fleet, ago(hours * 3600), 10)
    end

    test "learns the size of a new burst pattern once it repeats in the last six hours" do
      linux = "linux-learned-#{System.unique_integer([:positive])}"
      macos = "macos-learned-#{System.unique_integer([:positive])}"

      new_fan_outs!(linux, [5, 3, 1])
      new_fan_outs!(macos, [5, 3, 1])

      assert LearnedWarmFloors.for_fleet(linux) == 10
      # macOS is off by default: its floor still counts the jobs before each
      # one over two weeks, where the singles dominate.
      assert LearnedWarmFloors.for_fleet(macos) == 1
    end

    test "is not raised by one fan-out in the last six hours" do
      fleet = "linux-learned-#{System.unique_integer([:positive])}"

      new_fan_outs!(fleet, [3, 1])

      assert LearnedWarmFloors.for_fleet(fleet) == 1
    end

    test "sizes each job by its whole burst over the two weeks" do
      fleet = "linux-learned-#{System.unique_integer([:positive])}"

      # A fan-out of 20 days ago and nine singles: counting only the jobs
      # before each one gives the fan-out's jobs 1 to 20, which reads 18 at
      # the 90th percentile.
      burst!(fleet, ago(3 * 86_400), 20)
      for minutes <- 1..9, do: job!(fleet, ago(minutes * 600))

      assert LearnedWarmFloors.for_fleet(fleet) == 20
    end
  end
end
