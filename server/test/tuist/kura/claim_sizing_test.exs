defmodule Tuist.Kura.ClaimSizingTest do
  use ExUnit.Case, async: true

  alias Tuist.Kura.ClaimSizing
  alias Tuist.Kura.Regions

  @gibibyte 1024 * 1024 * 1024
  @today ~D[2026-08-25]
  @day_seconds 86_400

  # The mechanisms below (windows, idle pass-over, regions, capped resizes,
  # shrink steps) are tested against a fixed 3-day floor, so recalibrating the
  # production floor does not rewrite their fixtures. Its middle rungs read
  # 0.34 of that floor, the same 24.5 hours the default's 0.68 of 1.5 days
  # reads. The production calibration has its own describe block. Fast growth
  # is off, so the step bounds these fixtures measure bind at every size; it
  # has its own test.
  @reference_policy ClaimSizing.default_policy()
                    |> Map.put(:retention_floor_days, 3)
                    |> Map.put(:fast_growth_until, "1Gi")
                    |> Map.update!(:grow_windows, fn rungs ->
                      Enum.map(rungs, fn
                        %{shed_age_under: {:floor_fraction, 0.68}} = rung ->
                          %{rung | shed_age_under: {:floor_fraction, 0.34}}

                        rung ->
                          rung
                      end)
                    end)

  defp evaluate(context), do: ClaimSizing.evaluate(context, @reference_policy)

  defp rollup(date, attrs) do
    Map.merge(
      %{
        region: "us-east",
        date: date,
        eviction_count: 0,
        evicted_bytes: 0,
        evicted_artifact_count: 0,
        min_shed_age_seconds: nil,
        median_shed_age_seconds: nil,
        median_ring_span_seconds: nil,
        snapshot_count: 0,
        max_occupancy_percent: nil,
        max_live_segment_bytes: nil,
        last_ring_budget_bytes: nil,
        min_ring_budget_bytes: nil
      },
      Map.new(attrs)
    )
  end

  # The budget is the ring a 16Gi claim funds once upload staging, a spare
  # segment and the index are reserved, matching the default context's claim.
  defp churn_days(count, end_day, attrs \\ []) do
    for offset <- (count - 1)..0//-1 do
      rollup(
        Date.add(end_day, -offset),
        Keyword.merge(
          [
            eviction_count: 40,
            evicted_bytes: 10 * @gibibyte,
            median_shed_age_seconds: 12 * 3_600,
            median_ring_span_seconds: div(3 * @day_seconds, 2),
            last_ring_budget_bytes: 13 * @gibibyte
          ],
          attrs
        )
      )
    end
  end

  # Churn at a given fraction of the plan's retention floor, which is what
  # picks the confirmation tier. The span stays coherent with the shed age:
  # content cannot be shed younger than the segment holding it is old.
  defp churn_at(count, end_day, shed_seconds, span_seconds) do
    churn_days(count, end_day,
      median_shed_age_seconds: shed_seconds,
      median_ring_span_seconds: span_seconds
    )
  end

  # Pro floor is 3 days. 2.7 days of shedding is just under it: a marginal
  # reading that only the longest tier accepts.
  defp marginal_churn(count, end_day), do: churn_at(count, end_day, 233_280, 3 * @day_seconds)

  # 12 hours against a 3-day floor: a sixth of the floor, the middle tier.
  defp moderate_churn(count, end_day), do: churn_at(count, end_day, 43_200, div(3 * @day_seconds, 2))

  # 30 minutes against a 3-day floor: the ring is churning artifacts it just
  # stored, which is the tier that must not wait.
  defp severe_churn(count, end_day), do: churn_at(count, end_day, 1_800, 3_600)

  defp fitting_days(count, end_day, attrs \\ []) do
    for offset <- (count - 1)..0//-1 do
      rollup(
        Date.add(end_day, -offset),
        Keyword.merge(
          [
            snapshot_count: 96,
            max_occupancy_percent: 25,
            max_live_segment_bytes: 6 * @gibibyte,
            last_ring_budget_bytes: 25 * @gibibyte
          ],
          attrs
        )
      )
    end
  end

  defp context(attrs) do
    context(
      %{
        plan: :pro,
        current_claim_size: "16Gi",
        rollups: [],
        last_resized_at: nil,
        capped_resize_from: nil,
        today: @today
      },
      attrs
    )
  end

  defp context(base, attrs), do: Map.merge(base, Map.new(attrs))

  # A full ring the account wrote nothing to.
  defp idle_days(count, end_day) do
    for offset <- (count - 1)..0//-1 do
      rollup(Date.add(end_day, -offset),
        snapshot_count: 96,
        max_occupancy_percent: 98,
        last_ring_budget_bytes: 13 * @gibibyte
      )
    end
  end

  # Five UTC days of an enterprise instance on a 26.5 GiB ring, ending at
  # `end_day`: an ordinary busy day, a day the account barely built, a day it
  # did not build at all, the first busy day after them, and a busy day still
  # in progress. The last four are readings production recorded.
  defp weekend_days(end_day) do
    ring_bytes = round(26.5 * @gibibyte)

    [
      {98, 1.65, 73_800, 82_800, 98},
      {13, 0.23, 128_160, 136_800, 98},
      {0, 0, nil, nil, 98},
      {111, 2.05, 253_440, 259_200, 98},
      {52, 0.95, 75_600, 90_000, 97}
    ]
    |> Enum.with_index(-4)
    |> Enum.map(fn {{evictions, rings, shed_seconds, span_seconds, occupancy}, offset} ->
      rollup(Date.add(end_day, offset),
        eviction_count: evictions,
        evicted_bytes: round(rings * ring_bytes),
        median_shed_age_seconds: shed_seconds,
        median_ring_span_seconds: span_seconds,
        snapshot_count: 96,
        max_occupancy_percent: occupancy,
        last_ring_budget_bytes: ring_bytes
      )
    end)
  end

  test "pressure days cannot justify growing or shrinking the configured claim" do
    for occupancy <- [10, 98], capacity_bytes <- [0, 100 * @gibibyte] do
      days =
        fitting_days(30, @today,
          eviction_count: 1,
          evicted_bytes: capacity_bytes,
          median_shed_age_seconds: nil,
          median_ring_span_seconds: nil,
          max_occupancy_percent: occupancy
        )

      assert evaluate(context(rollups: days)) == :none
    end
  end

  describe "evaluate/2 growth" do
    test "proposes growth after a sustained streak of churn under the retention floor" do
      # Pro floor is 3 days and the shedding sits just under it, so only the
      # longest tier accepts it. The ring holds 3 days, so the projection is
      # the floor plus headroom.
      context = context(rollups: marginal_churn(14, @today))

      assert {:grow, "20Gi", evidence} = evaluate(context)
      assert evidence["region"] == "us-east"
      assert evidence["window_days"] == 14
      assert evidence["median_shed_age_seconds"] == 233_280
      assert evidence["retention_floor_seconds"] == 3 * @day_seconds
      assert evidence["qualifying_threshold_seconds"] == 3 * @day_seconds
    end

    test "the streak may end yesterday, so a quiet partial day does not break it" do
      rollups =
        marginal_churn(14, Date.add(@today, -1)) ++ [rollup(@today, snapshot_count: 4, max_occupancy_percent: 95)]

      assert {:grow, "20Gi", _evidence} = evaluate(context(rollups: rollups))
    end

    test "a day without evictions breaks growth on a roomy ring and is passed over on a full one" do
      # Nothing evicted from a ring under the shrink line is the claim fitting:
      # evidence against growing and toward shrinking. Nothing evicted from a
      # full ring is an account that did not build, which is evidence of
      # neither.
      slot = Date.add(@today, -6)
      streak = marginal_churn(15, @today)
      [fitting] = fitting_days(1, slot)
      [idle] = idle_days(1, slot)

      assert {:grow, "20Gi", %{"window_days" => 14}} =
               evaluate(context(rollups: List.replace_at(streak, 8, idle)))

      assert evaluate(context(rollups: List.replace_at(streak, 8, fitting))) == :none
      assert {:shrink, "10Gi", _evidence} = evaluate(context(plan: :air, rollups: fitting_days(30, @today)))
    end

    test "ordinary days of a right-sized ring break the window rather than being passed over" do
      # A ring that already holds the retention floor evicts about one ring per
      # floor every ordinary day, which is the volume an idle day sheds. Those
      # days say the claim fits, so they break the window, and two spikes ten
      # days apart cannot confirm each other.
      healthy =
        11
        |> churn_at(@today, 80 * 3_600, 80 * 3_600)
        |> Enum.map(
          &Map.merge(&1, %{
            evicted_bytes: round(0.3 * 13 * @gibibyte),
            snapshot_count: 96,
            max_occupancy_percent: 98
          })
        )

      spike = fn rollup ->
        Map.merge(rollup, %{
          evicted_bytes: round(1.2 * 13 * @gibibyte),
          median_shed_age_seconds: 6 * 3_600,
          median_ring_span_seconds: 12 * 3_600
        })
      end

      rollups = healthy |> List.update_at(0, spike) |> List.update_at(10, spike)

      assert evaluate(context(rollups: rollups)) == :none

      # Two spike days in a row confirm each other, as they did before.
      assert {:grow, "64Gi", %{"window_days" => 2}} =
               evaluate(context(rollups: List.update_at(rollups, 9, spike)))
    end

    test "a weekend the account did not build through neither confirms nor breaks growth" do
      # The ring holds about 21 hours on a busy day. Saturday cycled under a
      # quarter of a ring, a rate at which the ring would hold four days, so
      # its evictions are the tail of Friday's builds rather than a reading of
      # the claim. Sunday evicted nothing from a full ring. Monday's 70 hours
      # is Friday's builds aged by the weekend. Friday and Tuesday are the
      # readings, and together they cycled more than two rings.
      rollups = weekend_days(~D[2026-09-15])

      context =
        context(plan: :enterprise, current_claim_size: "32Gi", today: ~D[2026-09-15], rollups: rollups)

      assert {:grow, "120Gi", evidence} = evaluate(context)
      assert evidence["window_days"] == 2
      assert evidence["median_shed_age_seconds"] == 74_700
      assert evidence["ring_turnover"] == 2.6
      assert evidence["qualifying_threshold_seconds"] == round(0.34 * 3 * @day_seconds)

      # Monday cannot stand in for Friday: drop Friday and Tuesday has nothing
      # to confirm it.
      assert evaluate(context(context, rollups: tl(rollups))) == :none
    end

    test "a Friday and Saturday weekend is passed over the same as a Saturday and Sunday one" do
      # Nothing reads a weekday: the same week a day earlier puts the idle days
      # on Friday and Saturday and the first busy day on Sunday.
      assert Enum.map([~D[2026-09-12], ~D[2026-09-13]], &Date.day_of_week/1) == [6, 7]
      assert Enum.map([~D[2026-09-11], ~D[2026-09-12]], &Date.day_of_week/1) == [5, 6]

      saturday_sunday =
        context(
          plan: :enterprise,
          current_claim_size: "32Gi",
          today: ~D[2026-09-15],
          rollups: weekend_days(~D[2026-09-15])
        )

      friday_saturday = context(saturday_sunday, today: ~D[2026-09-14], rollups: weekend_days(~D[2026-09-14]))

      assert {:grow, "120Gi", _evidence} = evaluate(friday_saturday)
      assert evaluate(friday_saturday) == evaluate(saturday_sunday)
    end

    test "the first busy day after idle days still counts when its reading clears the bar" do
      # An idle gap can only lengthen a shed age, so a day that sheds in half
      # an hour despite the gap is as honest as any other and pairs with the
      # busy day before it.
      rollups =
        severe_churn(1, Date.add(@today, -3)) ++ idle_days(2, Date.add(@today, -1)) ++ severe_churn(1, @today)

      assert {:grow, "64Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 2
      assert evidence["qualifying_threshold_seconds"] == 28_800
    end

    test "a qualifying reading counts however little the day evicted" do
      # Seven-hour shedding on a full ring confirms on two days. Today's row is
      # live and has only evicted a fifth of a ring so far, which is under the
      # idle line, but an idle gap can only lengthen a shed age: a short one on
      # a quiet day is still the ring running short.
      [earlier, later] =
        2
        |> churn_at(@today, 7 * 3_600, 12 * 3_600)
        |> Enum.map(&Map.merge(&1, %{snapshot_count: 96, max_occupancy_percent: 98}))

      ring_bytes = 13 * @gibibyte
      busy = fn rollup -> Map.put(rollup, :evicted_bytes, round(0.8 * ring_bytes)) end
      quiet = fn rollup -> Map.put(rollup, :evicted_bytes, round(0.2 * ring_bytes)) end

      assert {:grow, "64Gi", %{"window_days" => 2}} =
               evaluate(context(rollups: [busy.(earlier), quiet.(later)]))

      assert {:grow, "64Gi", %{"window_days" => 2}} =
               evaluate(context(rollups: [quiet.(earlier), busy.(later)]))
    end

    test "a day cycling two rings under 24.5 hours grows on its own when idle days hide its neighbours" do
      # An instance's first busy weekday: the day before it was idle, the
      # account had no telemetry before that, and today has evicted nothing
      # yet. No multi-day window can form, so the volume carries the reading.
      ring_bytes = 13 * @gibibyte

      busy = fn turnover ->
        1
        |> churn_at(Date.add(@today, -1), 17 * 3_600, 18 * 3_600)
        |> Enum.map(
          &Map.merge(&1, %{evicted_bytes: round(turnover * ring_bytes), snapshot_count: 96, max_occupancy_percent: 93})
        )
      end

      live = rollup(@today, snapshot_count: 30, max_occupancy_percent: 93, last_ring_budget_bytes: ring_bytes)
      rollups = fn turnover -> idle_days(1, Date.add(@today, -2)) ++ busy.(turnover) ++ [live] end

      assert {:grow, "32Gi", evidence} = evaluate(context(rollups: rollups.(2.2)))
      assert evidence["window_days"] == 1
      assert evidence["qualifying_threshold_seconds"] == 88_128

      assert evaluate(context(rollups: rollups.(1.5))) == :none
    end

    test "today's live row with nothing evicted yet does not make yesterday's quiet day idle" do
      # Just after midnight today has written nothing. Read as a blank day it
      # would pass over yesterday's light shedding as a weekend's edge and
      # leave the day before it without a partner.
      ring_bytes = 13 * @gibibyte
      full = %{snapshot_count: 96, max_occupancy_percent: 98}

      [busy] =
        1
        |> churn_at(Date.add(@today, -2), 17 * 3_600, 18 * 3_600)
        |> Enum.map(&Map.merge(&1, Map.put(full, :evicted_bytes, round(1.9 * ring_bytes))))

      [quiet] =
        1
        |> churn_at(Date.add(@today, -1), 30 * 3_600, 31 * 3_600)
        |> Enum.map(&Map.merge(&1, Map.merge(full, %{eviction_count: 5, evicted_bytes: round(0.2 * ring_bytes)})))

      live = rollup(@today, snapshot_count: 4, max_occupancy_percent: 98, last_ring_budget_bytes: ring_bytes)

      assert {:grow, _claim, %{"window_days" => 2}} = evaluate(context(rollups: [busy, quiet, live]))
    end

    test "an account that stops building keeps its streak only as long as the longest window" do
      # Idle days are passed over, but no more of them than the longest window
      # is long, so an account that stopped building does not keep growing
      # off its last busy days.
      busy =
        2
        |> churn_at(Date.add(@today, -15), 20 * 3_600, 30 * 3_600)
        |> Enum.map(&Map.put(&1, :evicted_bytes, 15 * @gibibyte))

      assert {:grow, "48Gi", _evidence} = evaluate(context(rollups: busy ++ idle_days(15, @today)))

      earlier = Enum.map(busy, &Map.update!(&1, :date, fn date -> Date.add(date, -1) end))

      assert evaluate(context(rollups: earlier ++ idle_days(16, @today))) == :none
    end

    test "a marginal streak shorter than the longest window withholds the proposal" do
      assert evaluate(context(rollups: marginal_churn(13, @today))) == :none
    end

    test "shed age at or above the floor is not churn" do
      rollups = churn_days(14, @today, median_shed_age_seconds: 4 * @day_seconds)

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "severe shedding acts on two days instead of serving out the long window" do
      # 30 minutes against a 3-day floor: the ring is churning artifacts it
      # just stored, and every further day of confirmation is a day the
      # account rebuilds what it already built. Turnover here is 0.8 rings a
      # day, short of the single-day rung.
      context = context(rollups: severe_churn(2, @today))

      assert {:grow, "64Gi", evidence} = evaluate(context)
      assert evidence["window_days"] == 2
      assert evidence["qualifying_threshold_seconds"] == 28_800
    end

    test "catastrophic shedding needs only one ring lost to confirm" do
      # Under an hour of retention already rules out ordinary operation, so
      # the volume half of the evidence relaxes: one full ring is enough
      # where eight-hour shedding would have to prove two. Because a ring
      # turns over about once per span it holds, that is also roughly an
      # hour of real time rather than two.
      rollups = 1 |> churn_at(@today, 20 * 60, 30 * 60) |> Enum.map(&Map.put(&1, :evicted_bytes, 14 * @gibibyte))

      assert {:grow, "32Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 1
      assert evidence["ring_budget_bytes"] == 13 * @gibibyte
      assert evidence["ring_turnover"] == 1.1
      assert evidence["qualifying_threshold_seconds"] == 3_600
    end

    test "catastrophic shedding still needs a whole ring lost" do
      # Half a ring under an hour old is a burst, not a verdict.
      rollups = 1 |> churn_at(@today, 20 * 60, 30 * 60) |> Enum.map(&Map.put(&1, :evicted_bytes, 6 * @gibibyte))

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "an hour-old ring does not get the relaxed volume once it is merely severe" do
      # Ninety minutes clears the catastrophic rung, so the account falls to
      # the eight-hour rung and owes the full two rings again.
      rollups = 1 |> churn_at(@today, 90 * 60, 2 * 3_600) |> Enum.map(&Map.put(&1, :evicted_bytes, 14 * @gibibyte))

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "a single severe day acts when the account cycled its whole ring twice over" do
      # Volume replaces elapsed time on the shortest rung: 33Gi evicted
      # against a 13Gi ring is two and a half rings lost in a day, while the
      # content going out is younger than a working day.
      rollups = 1 |> severe_churn(@today) |> Enum.map(&Map.put(&1, :evicted_bytes, 33 * @gibibyte))

      assert {:grow, "32Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 1
      assert evidence["ring_turnover"] == 2.5
    end

    test "turnover is measured against the ring the nodes ran, not the claim funding it" do
      # A claim also funds upload staging, a spare segment and the index, so
      # an 8Gi claim runs a 5Gi ring. 11Gi shed in a day is 2.2 rings of what
      # the account actually cycled and only 1.4 of the claim, so measuring
      # the claim would hold the eight-hour rung shut while the ring turned
      # over twice.
      rollups =
        1
        |> churn_at(@today, 6 * 3_600, 12 * 3_600)
        |> Enum.map(&Map.merge(&1, %{evicted_bytes: 11 * @gibibyte, last_ring_budget_bytes: 5 * @gibibyte}))

      context = context(plan: :air, current_claim_size: "8Gi", rollups: rollups)

      assert {:grow, "16Gi", evidence} = evaluate(context)
      assert evidence["window_days"] == 1
      assert evidence["ring_budget_bytes"] == 5 * @gibibyte
      assert evidence["ring_turnover"] == 2.2
    end

    test "a window with no measured ring withholds the rungs that gate on turnover" do
      # Nothing reported a ring budget, so there is no honest denominator and
      # the volume rungs stay shut rather than falling back to the claim. The
      # reading waits for the two-day rung, which buys its confirmation with
      # elapsed time instead.
      rollups =
        2
        |> churn_at(@today, 20 * 60, 30 * 60)
        |> Enum.map(&Map.merge(&1, %{evicted_bytes: 40 * @gibibyte, last_ring_budget_bytes: nil}))

      assert evaluate(context(rollups: Enum.take(rollups, -1))) == :none

      assert {:grow, "64Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 2
      assert evidence["ring_budget_bytes"] == nil
      assert evidence["ring_turnover"] == nil
    end

    test "a window whose days disagree is measured against the smallest ring it ran" do
      # Days normally agree, because a window never spans a resize. When they
      # do not, every byte in the sum went out against a ring at least this
      # small, so the smaller of the two is the denominator.
      [older, newer] = churn_at(2, @today, 20 * 60, 30 * 60)

      rollups = [
        Map.put(older, :last_ring_budget_bytes, 5 * @gibibyte),
        Map.put(newer, :last_ring_budget_bytes, 13 * @gibibyte)
      ]

      assert {:grow, "64Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 2
      assert evidence["ring_budget_bytes"] == 5 * @gibibyte
      assert evidence["ring_turnover"] == 4.0
    end

    test "a single severe day without the volume waits for a second day" do
      # One day of thin evidence can be an afternoon's import burst, so the
      # single-day rung declines it and the two-day rung has nothing yet.
      assert evaluate(context(rollups: severe_churn(1, @today))) == :none
    end

    test "every plan confirms on the same evidence and differs only in where it lands" do
      # Same churn, same rung, same window on every plan. Air and Pro land
      # apart here only because they start apart and each step is clamped,
      # not because Air is allowed less in the end.
      rollups = churn_at(2, @today, 7 * 3_600, 12 * 3_600)

      for {plan, current, expected} <- [{:air, "8Gi", "32Gi"}, {:pro, "16Gi", "64Gi"}, {:enterprise, "32Gi", "128Gi"}] do
        context = context(plan: plan, current_claim_size: current, rollups: rollups)

        assert {:grow, ^expected, evidence} = evaluate(context)
        assert evidence["window_days"] == 2
        assert evidence["qualifying_threshold_seconds"] == 28_800
      end
    end

    test "paid plans may grow past where air stops" do
      # The shared promise, funded further: at 64Gi air is done, while pro and
      # enterprise keep stepping, in bounded steps, to their own ceiling. This
      # is also what stops a paid plan being one that can only ever shrink
      # from its starting constant.
      rollups = severe_churn(2, @today)

      assert {:clamped, _wanted, _evidence} = evaluate(context(plan: :air, current_claim_size: "64Gi", rollups: rollups))

      for plan <- [:pro, :enterprise] do
        assert {:grow, "256Gi", _evidence} =
                 evaluate(context(plan: plan, current_claim_size: "64Gi", rollups: rollups))

        assert {:grow, "256Gi", _evidence} =
                 evaluate(context(plan: plan, current_claim_size: "128Gi", rollups: rollups))

        assert {:clamped, _wanted, _evidence} =
                 evaluate(context(plan: plan, current_claim_size: "256Gi", rollups: rollups))
      end
    end

    test "shedding exactly at a working day falls back to the fractional ladder" do
      # The absolute arm is a strict inequality, so 8 hours does not clear it
      # and the reading lands on the fractional ladder instead, where it is
      # under a third of the floor: five days rather than two.
      rollups = churn_at(2, @today, 8 * 3_600, 12 * 3_600)
      context = context(plan: :air, current_claim_size: "8Gi", rollups: rollups)

      assert evaluate(context) == :none

      longer = churn_at(5, @today, 8 * 3_600, 12 * 3_600)

      assert {:grow, "32Gi", evidence} = evaluate(context(context, rollups: longer))
      assert evidence["window_days"] == 5
      assert evidence["qualifying_threshold_seconds"] == round(0.34 * 3 * @day_seconds)
    end

    test "a tier under a third of the floor is bought down to two days by the ring it cycles" do
      # 20 hours of retention clears every absolute arm, so elapsed time on
      # its own owes five days. A ring that cycles once a day is not waiting
      # on further evidence: what it holds is already younger than the day
      # the account will next build against.
      rollups =
        2
        |> churn_at(@today, 20 * 3_600, 30 * 3_600)
        |> Enum.map(&Map.put(&1, :evicted_bytes, 15 * @gibibyte))

      assert {:grow, "48Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 2
      assert evidence["ring_turnover"] == 2.3
      assert evidence["qualifying_threshold_seconds"] == round(0.34 * 3 * @day_seconds)
    end

    test "the same tier without a cycled ring serves out its five days" do
      # Three quarters of a ring in a day is an account shedding at the
      # margin rather than one thrashing, so it waits for the longer window
      # like any other reading that cannot pay in volume.
      assert evaluate(context(rollups: churn_at(2, @today, 20 * 3_600, 30 * 3_600))) == :none

      assert {:grow, "48Gi", evidence} =
               evaluate(context(rollups: churn_at(5, @today, 20 * 3_600, 30 * 3_600)))

      assert evidence["window_days"] == 5
    end

    test "the step a reading may take scales with the confirmation behind it" do
      # The projection here runs far past either bound, so the bound is what
      # lands: a single day's reading doubles, and a tier confirmed across
      # days takes four times. Fewer and better-aimed steps is fewer rebuilds
      # for a badly undersized account, which is the only place it binds.
      one_day = 1 |> severe_churn(@today) |> Enum.map(&Map.put(&1, :evicted_bytes, 33 * @gibibyte))

      assert {:grow, "32Gi", %{"window_days" => 1}} = evaluate(context(rollups: one_day))
      assert {:grow, "64Gi", %{"window_days" => 2}} = evaluate(context(rollups: severe_churn(2, @today)))
    end

    test "a small claim reaches the fast-growth size in one step, and the step bound applies past it" do
      # A starting claim one heavy warm overruns must not climb 6, 12, 24, 48
      # one rebuild at a time: under 64Gi a step goes where its projection
      # lands, up to 64Gi. Past 64Gi the one-day doubling is back.
      policy = %{@reference_policy | fast_growth_until: ClaimSizing.default_policy().fast_growth_until}
      evaluate = &ClaimSizing.evaluate(&1, policy)
      one_day = 1 |> severe_churn(@today) |> Enum.map(&Map.put(&1, :evicted_bytes, 33 * @gibibyte))

      assert {:grow, "64Gi", %{"window_days" => 1}} =
               evaluate.(context(plan: :air, current_claim_size: "6Gi", rollups: one_day))

      assert {:grow, "128Gi", %{"window_days" => 1}} =
               evaluate.(context(plan: :pro, current_claim_size: "64Gi", rollups: one_day))

      # The allowance lifts the bound, not the target: 8Gi holding half the
      # floor projects 20Gi, which is where it lands.
      modest = Enum.map(one_day, &Map.put(&1, :median_ring_span_seconds, div(3 * @day_seconds, 2)))

      assert {:grow, "20Gi", %{"window_days" => 1}} =
               evaluate.(context(plan: :air, current_claim_size: "8Gi", rollups: modest))
    end

    test "moderate shedding waits out the middle tier" do
      # A sixth of the floor: past the severe tier's threshold, so two days
      # cannot carry it, but it does not serve the full fortnight either.
      assert evaluate(context(rollups: moderate_churn(4, @today))) == :none

      assert {:grow, "40Gi", evidence} = evaluate(context(rollups: moderate_churn(5, @today)))
      assert evidence["window_days"] == 5
      assert evidence["qualifying_threshold_seconds"] == round(0.34 * 3 * @day_seconds)
    end

    test "a marginal reading cannot borrow a shorter tier" do
      # Two and five days of shedding just under the floor stay unproven:
      # only severity buys a shorter window.
      assert evaluate(context(rollups: marginal_churn(2, @today))) == :none
      assert evaluate(context(rollups: marginal_churn(5, @today))) == :none
    end

    test "air climbs to the shared ceiling one clamped step at a time" do
      # A 12-hour ring against the 3-day floor projects far past the step
      # bound, so each pass takes the bound. Air is not capped
      # short of Pro any more; it just starts lower, so it takes more
      # separately confirmed steps to arrive.
      rollups =
        churn_days(14, @today,
          median_shed_age_seconds: 1_800,
          median_ring_span_seconds: div(@day_seconds, 2)
        )

      for {current, expected} <- [{"8Gi", "32Gi"}, {"16Gi", "64Gi"}, {"32Gi", "64Gi"}] do
        context = context(plan: :air, current_claim_size: current, rollups: rollups)

        assert {:grow, ^expected, _evidence} = evaluate(context)
      end

      assert {:clamped, _wanted, _evidence} = evaluate(context(plan: :air, current_claim_size: "64Gi", rollups: rollups))
    end

    test "an account already at its plan ceiling is reported clamped rather than fitting" do
      # No change can be recommended, but the ring is still short: the verdict
      # names what it asked for and the region that asked, so the sweep can
      # report the clamp instead of reading it as an account that fits.
      for {plan, ceiling} <- [{:air, "64Gi"}, {:pro, "256Gi"}, {:enterprise, "256Gi"}] do
        context = context(plan: plan, current_claim_size: ceiling, rollups: severe_churn(14, @today))

        assert {:clamped, wanted, %{"region" => region, "signal" => "shed_age_below_retention_floor"}} =
                 evaluate(context)

        assert {:ok, wanted_bytes} = Regions.parse_storage_quantity(wanted)
        assert {:ok, ceiling_bytes} = Regions.parse_storage_quantity(ceiling)
        assert wanted_bytes > ceiling_bytes
        assert region == "us-east"
      end
    end

    test "an account's own ceiling replaces its plan's, in both directions" do
      rollups = severe_churn(14, @today)

      assert {:grow, "512Gi", _evidence} =
               evaluate(context(plan: :enterprise, current_claim_size: "256Gi", ceiling: "512Gi", rollups: rollups))

      assert {:clamped, _wanted, _evidence} =
               evaluate(context(plan: :enterprise, current_claim_size: "512Gi", ceiling: "512Gi", rollups: rollups))

      # Below the plan's ceiling it holds the account under it, too.
      assert {:clamped, _wanted, _evidence} =
               evaluate(context(plan: :enterprise, current_claim_size: "128Gi", ceiling: "128Gi", rollups: rollups))
    end

    test "a ring that fits at the ceiling is not reported clamped" do
      context = context(plan: :pro, current_claim_size: "256Gi", rollups: fitting_days(30, @today))

      refute match?({:clamped, _wanted, _evidence}, evaluate(context))
    end

    test "days at or before the last resize cannot qualify a window" do
      # The resize sits mid-window: the churn before it measured the old
      # ring, so only 9 post-resize days remain and the marginal streak is
      # short of its tier.
      context =
        context(
          rollups: marginal_churn(14, @today),
          last_resized_at: DateTime.new!(Date.add(@today, -10), ~T[12:00:00], "Etc/UTC")
        )

      assert evaluate(context) == :none
    end

    test "a still-undersized ring grows again once a full window postdates the resize" do
      # 14 marginal churning days strictly after the resize day: the evidence
      # window itself is the pacing, not a flat cooldown.
      context =
        context(
          rollups: marginal_churn(14, @today),
          last_resized_at: DateTime.new!(Date.add(@today, -14), ~T[12:00:00], "Etc/UTC")
        )

      assert {:grow, "20Gi", _evidence} = evaluate(context)
    end

    test "a still-churning ring grows again two days after a resize" do
      # The severity ladder paces consecutive steps too: an account whose
      # claim is still far too small after a resize corrects in days.
      context =
        context(
          rollups: severe_churn(2, @today),
          last_resized_at: DateTime.new!(Date.add(@today, -2), ~T[12:00:00], "Etc/UTC")
        )

      assert {:grow, "64Gi", _evidence} = evaluate(context)
    end
  end

  describe "evaluate/2 after a capped resize" do
    # A 16Gi claim grown to 32Gi runs a 26Gi ring. 21 hours of shedding sits
    # under a third of the 3-day floor, and 20Gi a day is under one ring, so
    # only the five-day rung accepts it on its own and the fast track not at
    # all.
    defp resized_churn(count, end_day, attrs \\ []) do
      churn_days(
        count,
        end_day,
        Keyword.merge(
          [
            median_shed_age_seconds: 21 * 3_600,
            median_ring_span_seconds: 21 * 3_600,
            evicted_bytes: 20 * @gibibyte,
            last_ring_budget_bytes: 26 * @gibibyte,
            min_ring_budget_bytes: 26 * @gibibyte
          ],
          attrs
        )
      )
    end

    defp resized_context(attrs) do
      context(
        Keyword.merge(
          [
            plan: :enterprise,
            current_claim_size: "32Gi",
            last_resized_at: DateTime.new!(Date.add(@today, -1), ~T[14:00:00], "Etc/UTC"),
            capped_resize_from: "16Gi"
          ],
          attrs
        )
      )
    end

    test "grows on one qualifying day of the resized ring that shed a whole ring" do
      assert evaluate(resized_context(rollups: resized_churn(1, @today))) == :none

      rollups = resized_churn(1, @today, evicted_bytes: 30 * @gibibyte)

      assert {:grow, "64Gi", evidence} = evaluate(resized_context(rollups: rollups))
      assert evidence["window_days"] == 1
      assert evidence["ring_turnover"] == 1.2
      assert evidence["qualifying_threshold_seconds"] == round(0.34 * 3 * @day_seconds)
      assert evidence["after_capped_resize"] == true
    end

    test "a rebuilt ring shedding its first segments does not grow" do
      # A 16Gi claim capped at 64Gi rebuilds a 51 GiB ring that refills and
      # sheds two segments 118,552 seconds after the resize: as old as the
      # ring itself, which is still younger than the retention floor.
      ring_bytes = 51 * @gibibyte

      rollups = [
        rollup(@today,
          eviction_count: 2,
          evicted_bytes: 1_069_409_935,
          median_shed_age_seconds: 118_552,
          median_ring_span_seconds: 118_552,
          last_ring_budget_bytes: ring_bytes,
          min_ring_budget_bytes: ring_bytes
        )
      ]

      context =
        context(
          plan: :enterprise,
          current_claim_size: "64Gi",
          capped_resize_from: "16Gi",
          last_resized_at: DateTime.new!(Date.add(@today, -1), ~T[00:30:00], "Etc/UTC"),
          rollups: rollups
        )

      assert evaluate(context) == :none
    end

    test "a rebuilt ring that cycles within hours still grows on its first day" do
      ring_bytes = 51 * @gibibyte

      rollups = [
        rollup(@today,
          eviction_count: 120,
          evicted_bytes: 60 * @gibibyte,
          median_shed_age_seconds: 5 * 3_600,
          median_ring_span_seconds: 6 * 3_600,
          last_ring_budget_bytes: ring_bytes,
          min_ring_budget_bytes: ring_bytes
        )
      ]

      context =
        context(
          plan: :enterprise,
          current_claim_size: "64Gi",
          capped_resize_from: "16Gi",
          last_resized_at: DateTime.new!(Date.add(@today, -1), ~T[00:30:00], "Etc/UTC"),
          rollups: rollups
        )

      assert {:grow, "128Gi", evidence} = evaluate(context)
      assert evidence["window_days"] == 1
      assert evidence["ring_turnover"] == 1.2
      assert evidence["after_capped_resize"] == true
    end

    test "an uncapped previous resize serves out the normal window" do
      context =
        resized_context(
          capped_resize_from: nil,
          last_resized_at: DateTime.new!(Date.add(@today, -5), ~T[14:00:00], "Etc/UTC")
        )

      assert evaluate(context(context, rollups: resized_churn(1, @today))) == :none
      assert evaluate(context(context, rollups: resized_churn(4, @today))) == :none

      assert {:grow, "128Gi", evidence} = evaluate(context(context, rollups: resized_churn(5, @today)))
      assert evidence["window_days"] == 5
      refute Map.has_key?(evidence, "after_capped_resize")
    end

    test "a day no longer shedding under the floor does not grow" do
      rollups =
        resized_churn(1, @today, median_shed_age_seconds: 4 * @day_seconds, median_ring_span_seconds: 4 * @day_seconds)

      assert evaluate(resized_context(rollups: rollups)) == :none
    end

    test "a day without evictions does not qualify" do
      rollups = [
        rollup(@today,
          snapshot_count: 96,
          max_occupancy_percent: 70,
          max_live_segment_bytes: 18 * @gibibyte,
          last_ring_budget_bytes: 26 * @gibibyte,
          min_ring_budget_bytes: 26 * @gibibyte
        )
      ]

      assert evaluate(resized_context(rollups: rollups)) == :none
    end

    test "idle days after a qualifying day of the resized ring do not end the fast track" do
      # Days the account did not build are passed over here as in any window,
      # so the resized ring's one qualifying day still confirms two days later.
      idle =
        for offset <- [-1, 0] do
          rollup(Date.add(@today, offset),
            snapshot_count: 96,
            max_occupancy_percent: 98,
            last_ring_budget_bytes: 26 * @gibibyte,
            min_ring_budget_bytes: 26 * @gibibyte
          )
        end

      context = resized_context(last_resized_at: DateTime.new!(Date.add(@today, -3), ~T[14:00:00], "Etc/UTC"))
      rollups = resized_churn(1, Date.add(@today, -2), evicted_bytes: 30 * @gibibyte) ++ idle

      assert {:grow, "64Gi", %{"window_days" => 1, "after_capped_resize" => true}} =
               evaluate(context(context, rollups: rollups))
    end

    test "a day still reporting the ring the capped resize replaced does not qualify" do
      for ring_budget_bytes <- [13 * @gibibyte, nil] do
        rollups =
          resized_churn(1, @today, last_ring_budget_bytes: ring_budget_bytes, min_ring_budget_bytes: ring_budget_bytes)

        assert evaluate(resized_context(rollups: rollups)) == :none
      end
    end

    test "a day that also ran the replaced ring does not qualify, whichever ring reported last" do
      # Evictions cover the whole day, so a rollout finishing after midnight
      # sheds on the old ring before the resized one snapshots.
      rollups = resized_churn(1, @today, min_ring_budget_bytes: 13 * @gibibyte)

      assert evaluate(resized_context(rollups: rollups)) == :none
    end

    test "the resize day itself does not qualify" do
      context = resized_context(last_resized_at: DateTime.new!(@today, ~T[09:00:00], "Etc/UTC"))

      assert evaluate(context(context, rollups: resized_churn(1, @today))) == :none
    end

    test "a rung fast-tracks only until its own window could have run since the resize" do
      # 60 hours clears every rung but the fourteen-day one.
      rollups =
        resized_churn(1, @today,
          median_shed_age_seconds: 60 * 3_600,
          median_ring_span_seconds: 60 * 3_600,
          evicted_bytes: 30 * @gibibyte
        )

      within = resized_context(last_resized_at: DateTime.new!(Date.add(@today, -14), ~T[14:00:00], "Etc/UTC"))

      assert {:grow, "48Gi", %{"after_capped_resize" => true}} =
               evaluate(context(within, rollups: rollups))

      expired = resized_context(last_resized_at: DateTime.new!(Date.add(@today, -15), ~T[14:00:00], "Etc/UTC"))

      assert evaluate(context(expired, rollups: rollups)) == :none
    end

    # A 64Gi claim capped at 128Gi runs a 102 GiB ring for two weeks: under
    # the 3-day floor most days, past it for three, then one day under it
    # again on the last day the fourteen-day rung could fast-track. Thirteen
    # of those days cannot fill the plain rung, so only the fast-track could
    # grow them, and the days past the floor keep it from doing so.
    test "one day under the floor does not fast-track over resized days that shed past it" do
      ring_bytes = 102 * @gibibyte

      days = [
        {107, 53.4, 23.1, 16.3},
        {42, 21.0, 22.4, 22.5},
        {4, 1.9, 62.9, 62.7},
        {487, 242.5, 70.3, 12.3},
        {462, 230.3, 21.4, 21.4},
        {552, 275.6, 21.6, 21.7},
        {355, 177.0, 23.0, 23.1},
        {289, 143.6, 26.2, 26.3},
        {16, 7.9, 35.2, 35.2},
        {4, 2.0, 66.6, 66.7},
        {68, 33.9, 91.8, 91.9},
        {178, 88.3, 99.5, 99.6},
        {257, 127.9, 111.8, 111.9},
        {275, 136.6, 42.4, 42.7}
      ]

      rollups =
        days
        |> Enum.with_index()
        |> Enum.map(fn {{evictions, evicted_gib, shed_hours, span_hours}, index} ->
          rollup(Date.add(@today, index - 13),
            snapshot_count: 192,
            eviction_count: evictions,
            evicted_bytes: round(evicted_gib * @gibibyte),
            median_shed_age_seconds: round(shed_hours * 3_600),
            median_ring_span_seconds: round(span_hours * 3_600),
            max_occupancy_percent: 99,
            max_live_segment_bytes: ring_bytes,
            last_ring_budget_bytes: ring_bytes,
            min_ring_budget_bytes: ring_bytes
          )
        end)

      context =
        context(
          plan: :enterprise,
          current_claim_size: "128Gi",
          capped_resize_from: "64Gi",
          last_resized_at: DateTime.new!(Date.add(@today, -14), ~T[18:10:00], "Etc/UTC"),
          rollups: tl(rollups)
        )

      assert evaluate(context) == :none

      # The whole fourteen days, pooled, shed most of their evictions under the
      # floor: that grows on the plain rung, not the fast-track.
      assert {:grow, "256Gi", evidence} = evaluate(context(context, rollups: rollups))
      assert evidence["window_days"] == 14
      refute Map.has_key?(evidence, "after_capped_resize")
    end

    test "the fast-tracked step keeps the one-day bound and the plan ceiling" do
      # The projection is far past 4x, so only the bound decides where it lands.
      rollups =
        resized_churn(1, @today,
          median_shed_age_seconds: 2 * 3_600,
          median_ring_span_seconds: 3 * 3_600,
          evicted_bytes: 30 * @gibibyte
        )

      assert {:grow, "64Gi", %{"window_days" => 1, "after_capped_resize" => true}} =
               evaluate(resized_context(plan: :enterprise, rollups: rollups))

      assert {:grow, "256Gi", %{"window_days" => 1, "after_capped_resize" => true}} =
               evaluate(
                 resized_context(
                   plan: :enterprise,
                   current_claim_size: "200Gi",
                   capped_resize_from: "100Gi",
                   rollups:
                     Enum.map(
                       rollups,
                       &Map.merge(&1, %{
                         evicted_bytes: 200 * @gibibyte,
                         last_ring_budget_bytes: 190 * @gibibyte,
                         min_ring_budget_bytes: 190 * @gibibyte
                       })
                     )
                 )
               )
    end
  end

  describe "capped_growth?/2" do
    test "a growth clamped below the projection its evidence names was capped" do
      # 20,528 seconds of ring span against a 3-day floor projects about 15.8x.
      proposal = %{
        direction: :grow,
        current_claim_size: "16Gi",
        recommended_claim_size: "32Gi",
        evidence: %{"retention_floor_seconds" => 3 * @day_seconds, "median_ring_span_seconds" => 20_528}
      }

      assert ClaimSizing.capped_growth?(proposal)
      refute ClaimSizing.capped_growth?(%{proposal | recommended_claim_size: "253Gi"})
    end

    test "a growth that landed on its projection was not capped" do
      proposal = %{
        direction: :grow,
        current_claim_size: "16Gi",
        recommended_claim_size: "20Gi",
        evidence: %{"retention_floor_seconds" => 3 * @day_seconds, "median_ring_span_seconds" => 3 * @day_seconds}
      }

      refute ClaimSizing.capped_growth?(proposal)
    end

    test "a growth is measured against the ring of the region that projected it" do
      # A 16Gi region's ring projected 55Gi and the account got 55Gi. Read
      # against the account's 50Gi instead, the same evidence projects 172Gi
      # and would call the growth capped.
      proposal = %{
        direction: :grow,
        current_claim_size: "50Gi",
        recommended_claim_size: "55Gi",
        evidence: %{
          "retention_floor_seconds" => 3 * @day_seconds,
          "median_ring_span_seconds" => 94_300,
          "region_claim_size" => "16Gi"
        }
      }

      refute ClaimSizing.capped_growth?(proposal)
      assert ClaimSizing.capped_growth?(%{proposal | recommended_claim_size: "32Gi", current_claim_size: "16Gi"})

      # Raised to the account's claim from a ring that asked for 20Gi.
      raised = %{
        proposal
        | recommended_claim_size: "50Gi",
          evidence: Map.put(proposal.evidence, "median_ring_span_seconds", 3 * @day_seconds)
      }

      refute ClaimSizing.capped_growth?(raised)
    end

    test "a shrink, or evidence without a ring span, was not a capped growth" do
      refute ClaimSizing.capped_growth?(%{
               direction: :shrink,
               current_claim_size: "32Gi",
               recommended_claim_size: "16Gi",
               evidence: %{"max_occupancy_percent" => 20}
             })

      refute ClaimSizing.capped_growth?(%{
               direction: :grow,
               current_claim_size: "16Gi",
               recommended_claim_size: "32Gi",
               evidence: %{"retention_floor_seconds" => 3 * @day_seconds, "median_ring_span_seconds" => nil}
             })
    end
  end

  describe "evaluate/2 shrinking" do
    test "proposes shrinking after a long window of low occupancy" do
      # 6Gi peak at the 60% occupancy target asks for 10Gi.
      context = context(plan: :air, current_claim_size: "16Gi", rollups: fitting_days(30, @today))

      assert {:shrink, "10Gi", evidence} = evaluate(context)
      assert evidence["region"] == "us-east"
      assert evidence["window_days"] == 30
      assert evidence["max_occupancy_percent"] == 25
    end

    test "shrinks a ring that never evicts while filling past the occupancy line" do
      # 24Gi peak at the 60% occupancy target asks for 40Gi, a fifth off 50Gi.
      rollups =
        fitting_days(30, @today,
          max_occupancy_percent: 60,
          max_live_segment_bytes: 24 * @gibibyte,
          last_ring_budget_bytes: 40 * @gibibyte
        )

      context = context(plan: :enterprise, current_claim_size: "50Gi", rollups: rollups)

      assert {:shrink, "40Gi", evidence} = evaluate(context)
      assert evidence["max_occupancy_percent"] == 60
      assert evidence["min_reduction_percent"] == 10
    end

    test "leaves a ring that never evicts alone when the target saves less than a tenth" do
      # 28Gi peak at the 60% occupancy target asks for 46.7Gi, under a tenth off 50Gi.
      rollups =
        fitting_days(30, @today,
          max_occupancy_percent: 70,
          max_live_segment_bytes: 28 * @gibibyte,
          last_ring_budget_bytes: 40 * @gibibyte
        )

      context = context(plan: :enterprise, current_claim_size: "50Gi", rollups: rollups)

      assert evaluate(context) == :none
    end

    test "today's live row vetoes the shrink once its peak leaves no room" do
      rollups =
        fitting_days(30, Date.add(@today, -1),
          max_occupancy_percent: 60,
          max_live_segment_bytes: 24 * @gibibyte,
          last_ring_budget_bytes: 40 * @gibibyte
        ) ++
          [
            rollup(@today,
              snapshot_count: 12,
              max_occupancy_percent: 70,
              max_live_segment_bytes: 28 * @gibibyte,
              last_ring_budget_bytes: 40 * @gibibyte
            )
          ]

      context = context(plan: :enterprise, current_claim_size: "50Gi", rollups: rollups)

      assert evaluate(context) == :none
    end

    test "one step never less than halves the claim" do
      rollups = fitting_days(30, @today, max_live_segment_bytes: 2 * @gibibyte)

      assert {:shrink, "8Gi", _evidence} = evaluate(context(plan: :air, rollups: rollups))
    end

    test "never shrinks under the validated minimum claim" do
      rollups =
        fitting_days(30, @today,
          max_live_segment_bytes: div(@gibibyte, 2),
          last_ring_budget_bytes: 3 * @gibibyte
        )

      context = context(plan: :air, current_claim_size: "6Gi", rollups: rollups)

      assert evaluate(context) == :none
    end

    test "never shrinks an account under its plan's starting claim" do
      # A 2Gi peak asks for 4Gi, and halving 16Gi lands on 8Gi, but an
      # enterprise account starts at 16Gi.
      rollups = fitting_days(30, @today, max_live_segment_bytes: 2 * @gibibyte)

      assert evaluate(context(plan: :enterprise, current_claim_size: "16Gi", rollups: rollups)) == :none

      assert {:shrink, "16Gi", _evidence} =
               evaluate(context(plan: :enterprise, current_claim_size: "32Gi", rollups: rollups))
    end

    test "a day without snapshots breaks the idle streak" do
      rollups =
        30
        |> fitting_days(@today)
        |> List.replace_at(15, rollup(Date.add(@today, -14), eviction_count: 0))

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "an eviction inside the window breaks the idle streak" do
      rollups =
        30
        |> fitting_days(@today)
        |> List.replace_at(
          15,
          rollup(Date.add(@today, -14), snapshot_count: 96, max_occupancy_percent: 25, eviction_count: 1)
        )

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "a window shorter than the shrink window withholds the proposal" do
      assert evaluate(context(rollups: fitting_days(29, @today))) == :none
    end

    test "today's live row vetoes the shrink once the ring has evicted" do
      rollups =
        fitting_days(30, Date.add(@today, -1)) ++
          [rollup(@today, snapshot_count: 12, max_occupancy_percent: 100, eviction_count: 3)]

      assert evaluate(context(rollups: rollups)) == :none
    end

    test "a shrink needs its whole window after the last resize" do
      rollups = fitting_days(30, @today)

      recent =
        context(
          plan: :air,
          rollups: rollups,
          last_resized_at: DateTime.new!(Date.add(@today, -10), ~T[12:00:00], "Etc/UTC")
        )

      assert evaluate(recent) == :none

      settled =
        context(
          plan: :air,
          rollups: rollups,
          last_resized_at: DateTime.new!(Date.add(@today, -31), ~T[12:00:00], "Etc/UTC")
        )

      assert {:shrink, "10Gi", _evidence} = evaluate(settled)
    end
  end

  describe "evaluate/2 shrinking on retention" do
    # A full ring that rotates, shedding content ten days after it was
    # written: well past three retention floors, the line a day has to clear.
    defp long_retention_days(count, end_day, attrs \\ []) do
      churn_days(
        count,
        end_day,
        Keyword.merge(
          [
            eviction_count: 6,
            evicted_bytes: 4 * @gibibyte,
            median_shed_age_seconds: 10 * @day_seconds,
            median_ring_span_seconds: round(10.5 * @day_seconds),
            snapshot_count: 96,
            max_occupancy_percent: 99,
            last_ring_budget_bytes: round(44.5 * @gibibyte)
          ],
          attrs
        )
      )
    end

    defp retention_context(attrs) do
      context(Keyword.merge([plan: :enterprise, current_claim_size: "50Gi"], attrs))
    end

    test "a claim that keeps weeks of content shrinks, one step at most halving it" do
      # 50Gi keeping 10.5 days projects to about 18Gi at the floor plus
      # headroom, but one step only halves the ring.
      context = retention_context(rollups: long_retention_days(30, @today))

      assert {:shrink, "25Gi", evidence} = evaluate(context)
      assert evidence["signal"] == "retention_above_floor"
      assert evidence["region"] == "us-east"
      assert evidence["window_days"] == 30
      assert evidence["qualifying_threshold_seconds"] == 9 * @day_seconds
      assert evidence["shortest_shed_age_seconds"] == 10 * @day_seconds
      assert evidence["shortest_ring_span_seconds"] == round(10.5 * @day_seconds)
      assert evidence["region_claim_size"] == "50Gi"
    end

    test "the projection reads the shortest span the window saw" do
      # One day of the 100Gi region kept 12 days instead of 40: the claim has
      # to hold that day's floor too, so it is the day the target is projected
      # from. The 16Gi region lets the step go past halving, so the
      # projection is what lands: 100Gi x 3.75 days / 12 days, where the
      # median day would have asked for 10Gi.
      rollups =
        30
        |> long_retention_days(@today,
          median_shed_age_seconds: 40 * @day_seconds,
          median_ring_span_seconds: 40 * @day_seconds
        )
        |> List.replace_at(
          10,
          hd(
            long_retention_days(1, Date.add(@today, -19),
              median_shed_age_seconds: 12 * @day_seconds,
              median_ring_span_seconds: 12 * @day_seconds
            )
          )
        )

      small_region =
        30
        |> long_retention_days(@today, median_ring_span_seconds: 30 * @day_seconds)
        |> Enum.map(&Map.put(&1, :region, "eu-west"))

      context =
        retention_context(
          current_claim_size: "100Gi",
          region_claim_sizes: %{"us-east" => "100Gi", "eu-west" => "16Gi"},
          rollups: rollups ++ small_region
        )

      assert {:shrink, "32Gi", evidence} = evaluate(context)
      assert evidence["region"] == "us-east"
      assert evidence["shortest_ring_span_seconds"] == 12 * @day_seconds
    end

    test "never goes under the plan's starting claim" do
      rollups = long_retention_days(30, @today, median_ring_span_seconds: 40 * @day_seconds)

      assert {:shrink, "16Gi", _evidence} =
               evaluate(retention_context(current_claim_size: "20Gi", rollups: rollups))

      assert evaluate(retention_context(current_claim_size: "16Gi", rollups: rollups)) == :none

      assert {:shrink, "16Gi", _evidence} =
               evaluate(retention_context(plan: :pro, current_claim_size: "20Gi", rollups: rollups))

      assert {:shrink, "6Gi", _evidence} =
               evaluate(retention_context(plan: :air, current_claim_size: "10Gi", rollups: rollups))
    end

    test "a day under three floors of retention breaks the window" do
      rollups =
        30
        |> long_retention_days(@today)
        |> List.replace_at(
          15,
          hd(long_retention_days(1, Date.add(@today, -14), median_shed_age_seconds: 8 * @day_seconds))
        )

      assert evaluate(retention_context(rollups: rollups)) == :none
    end

    test "a day without snapshots breaks the window" do
      rollups =
        30
        |> long_retention_days(@today)
        |> List.replace_at(15, hd(long_retention_days(1, Date.add(@today, -14), snapshot_count: 0)))

      assert evaluate(retention_context(rollups: rollups)) == :none
    end

    test "a day that shed nothing keeps the window but gives no span to project from" do
      quiet = [eviction_count: 0, evicted_bytes: 0, median_shed_age_seconds: nil, median_ring_span_seconds: nil]

      rollups =
        30
        |> long_retention_days(@today)
        |> List.replace_at(15, hd(long_retention_days(1, Date.add(@today, -14), quiet)))

      assert {:shrink, "25Gi", _evidence} = evaluate(retention_context(rollups: rollups))

      assert evaluate(retention_context(rollups: long_retention_days(30, @today, quiet))) == :none
    end

    test "a window shorter than a month withholds the proposal" do
      assert evaluate(retention_context(rollups: long_retention_days(29, @today))) == :none
    end

    test "today's live row vetoes the shrink once it has shed content young" do
      # A month of ten days, then two days today: today is incomplete, but
      # what it has already shed is a measurement against shrinking.
      rollups =
        long_retention_days(30, Date.add(@today, -1)) ++
          long_retention_days(1, @today, median_shed_age_seconds: 2 * @day_seconds)

      assert evaluate(retention_context(rollups: rollups)) == :none
    end

    test "today's live row that has not reported yet neither counts nor vetoes" do
      window = long_retention_days(30, Date.add(@today, -1))

      assert {:shrink, "25Gi", _evidence} = evaluate(retention_context(rollups: window))

      # Evictions arrive before the day's first snapshot: long ones say
      # nothing against shrinking, and without a snapshot they do not count.
      unreported = long_retention_days(1, @today, snapshot_count: 0)

      assert {:shrink, "25Gi", evidence} = evaluate(retention_context(rollups: window ++ unreported))
      assert evidence["window_days"] == 30
    end

    test "days at or before the last resize measured the previous ring" do
      context =
        retention_context(
          rollups: long_retention_days(30, @today),
          last_resized_at: DateTime.new!(Date.add(@today, -10), ~T[12:00:00], "Etc/UTC")
        )

      assert evaluate(context) == :none
    end

    test "each region projects from its own pin, and the account needs the largest" do
      # The 16Gi region keeps 14 days, the 50Gi one 30: 4.3Gi and 6.25Gi at
      # the floor plus headroom, so both sit on the plan's starting claim.
      # The step bound would stop at 25Gi, but the account already runs a
      # 16Gi ring in eu-west that keeps three floors, so that is measured
      # rather than projected and the 50Gi region lands there in one step.
      rollups =
        long_retention_days(30, @today,
          median_shed_age_seconds: 30 * @day_seconds,
          median_ring_span_seconds: 30 * @day_seconds
        ) ++
          Enum.map(
            long_retention_days(30, @today,
              median_shed_age_seconds: 14 * @day_seconds,
              median_ring_span_seconds: 14 * @day_seconds,
              last_ring_budget_bytes: round(12.5 * @gibibyte)
            ),
            &Map.put(&1, :region, "eu-west")
          )

      context =
        retention_context(
          rollups: rollups,
          region_claim_sizes: %{"us-east" => "50Gi", "eu-west" => "16Gi"}
        )

      assert {:shrink, "16Gi", _evidence} = evaluate(context)
    end

    test "a smaller region that only never filled does not lower the step bound" do
      # An 8Gi runner cache that never filled says nothing about how much of
      # the account's rotating content a ring has to hold.
      rollups =
        long_retention_days(30, @today) ++
          Enum.map(fitting_days(30, @today, max_live_segment_bytes: @gibibyte), &Map.put(&1, :region, "eu-west"))

      context =
        retention_context(
          rollups: rollups,
          region_claim_sizes: %{"us-east" => "50Gi", "eu-west" => "8Gi"}
        )

      assert {:shrink, "25Gi", _evidence} = evaluate(context)
    end

    test "a region still short of three floors blocks the account's shrink" do
      rollups =
        long_retention_days(30, @today) ++
          Enum.map(
            long_retention_days(30, @today, median_shed_age_seconds: 5 * @day_seconds),
            &Map.put(&1, :region, "eu-west")
          )

      assert evaluate(retention_context(rollups: rollups)) == :none
    end
  end

  describe "evaluate/2 correcting moderate excess retention" do
    defp correction_days(attrs \\ []) do
      churn_days(
        14,
        Date.add(@today, -1),
        Keyword.merge(
          [
            eviction_count: 80,
            evicted_bytes: 40 * @gibibyte,
            median_shed_age_seconds: 5 * @day_seconds,
            median_ring_span_seconds: 5 * @day_seconds,
            snapshot_count: 96,
            max_occupancy_percent: 99,
            last_ring_budget_bytes: 102 * @gibibyte,
            min_ring_budget_bytes: 102 * @gibibyte
          ],
          attrs
        )
      )
    end

    defp correction_context(attrs \\ []) do
      context(Keyword.merge([plan: :enterprise, current_claim_size: "128Gi", rollups: correction_days()], attrs))
    end

    test "five days of retention corrects toward 3.75 days by at most a quarter" do
      assert {:shrink, "96Gi", evidence} = evaluate(correction_context())
      assert evidence["window_days"] == 14
      assert evidence["active_days"] == 14
      assert evidence["qualifying_threshold_seconds"] == round(4.5 * @day_seconds)
      assert evidence["shortest_ring_span_seconds"] == 5 * @day_seconds
      assert evidence["ring_turnover"] == 5.5
      assert evidence["idle_time_discounted"]
      assert evidence["max_reduction_percent"] == 25

      assert {:shrink, "96Gi", _} =
               evaluate(correction_context(rollups: correction_days(median_ring_span_seconds: 8 * @day_seconds)))
    end

    test "the shortest span controls the projection and rounds up to whole GiB" do
      days = List.update_at(correction_days(), 3, &Map.put(&1, :median_ring_span_seconds, round(4.6 * @day_seconds)))
      assert {:shrink, "105Gi", _} = evaluate(correction_context(rollups: days))
    end

    test "a live day cannot finish the window, and a missing completed day breaks it" do
      days = correction_days()
      live = %{hd(days) | date: @today}
      assert evaluate(correction_context(rollups: tl(days) ++ [live])) == :none
      assert evaluate(correction_context(rollups: List.delete_at(days, 6))) == :none

      missing = List.update_at(days, 6, &Map.put(&1, :snapshot_count, 0))
      assert evaluate(correction_context(rollups: missing)) == :none
    end

    test "today vetoes a correction as soon as retention falls below the margin" do
      for attrs <- [
            [median_shed_age_seconds: 4 * @day_seconds],
            [median_ring_span_seconds: 4 * @day_seconds],
            [median_ring_span_seconds: nil],
            [median_shed_age_seconds: nil]
          ] do
        live =
          rollup(
            @today,
            Keyword.merge(
              [
                eviction_count: 1,
                median_shed_age_seconds: 5 * @day_seconds,
                median_ring_span_seconds: 5 * @day_seconds
              ],
              attrs
            )
          )

        assert evaluate(correction_context(rollups: correction_days() ++ [live])) == :none
      end
    end

    test "requires seven active days and meaningful turnover rather than a few old evictions" do
      quiet = %{eviction_count: 0, evicted_bytes: 0, median_shed_age_seconds: nil, median_ring_span_seconds: nil}
      days = correction_days(median_shed_age_seconds: 20 * @day_seconds, median_ring_span_seconds: 20 * @day_seconds)
      seven_active = Enum.with_index(days, fn row, i -> if i < 7, do: Map.merge(row, quiet), else: row end)
      six_active = List.update_at(seven_active, 7, &Map.merge(&1, quiet))

      assert {:shrink, "96Gi", _} = evaluate(correction_context(rollups: seven_active))
      assert evaluate(correction_context(rollups: six_active)) == :none

      assert evaluate(correction_context(rollups: correction_days(evicted_bytes: @gibibyte))) == :none
      assert evaluate(correction_context(rollups: correction_days(last_ring_budget_bytes: nil))) == :none
    end

    test "a quiet weekend cannot manufacture five days of retention" do
      days = correction_days()
      quiet = %{eviction_count: 0, evicted_bytes: 0, median_shed_age_seconds: nil, median_ring_span_seconds: nil}
      days = days |> List.update_at(7, &Map.merge(&1, quiet)) |> List.update_at(8, &Map.merge(&1, quiet))

      assert evaluate(correction_context(rollups: days)) == :none
    end

    test "a completed day below the margin or without a measured span blocks correction" do
      for attrs <- [
            %{median_shed_age_seconds: 4 * @day_seconds},
            %{median_ring_span_seconds: round(4.3 * @day_seconds)},
            %{median_ring_span_seconds: nil}
          ] do
        days = List.update_at(correction_days(), 5, &Map.merge(&1, attrs))
        assert evaluate(correction_context(rollups: days)) == :none
      end
    end

    test "every resize requires a fresh complete window before another correction" do
      resized = DateTime.new!(Date.add(@today, -14), ~T[12:00:00], "Etc/UTC")
      assert evaluate(correction_context(last_resized_at: resized)) == :none

      settled = DateTime.add(resized, -@day_seconds)
      assert {:shrink, "96Gi", _} = evaluate(correction_context(last_resized_at: settled))

      at_target =
        correction_days(
          median_shed_age_seconds: round(3.75 * @day_seconds),
          median_ring_span_seconds: round(3.75 * @day_seconds)
        )

      assert evaluate(correction_context(current_claim_size: "96Gi", rollups: at_target)) == :none
    end

    test "plan floors and GiB rounding cannot cause a rebuild for less than ten percent" do
      assert evaluate(correction_context(current_claim_size: "16Gi")) == :none
      assert evaluate(correction_context(current_claim_size: "17Gi")) == :none
      assert {:shrink, "16Gi", _} = evaluate(correction_context(current_claim_size: "18Gi"))
    end

    test "a region with lower retention vetoes, and differing pins still respect the account step cap" do
      other = Enum.map(correction_days(), &%{&1 | region: "eu-west"})
      short = Enum.map(other, &%{&1 | median_shed_age_seconds: 4 * @day_seconds})

      assert evaluate(correction_context(rollups: correction_days() ++ short)) == :none

      assert {:shrink, "96Gi", _} =
               evaluate(
                 correction_context(
                   rollups: correction_days() ++ other,
                   region_claim_sizes: %{"us-east" => "128Gi", "eu-west" => "64Gi"}
                 )
               )
    end

    test "a known region without post-resize telemetry cannot consent to an account-wide correction" do
      assert evaluate(correction_context(region_claim_sizes: %{"us-east" => "128Gi", "eu-west" => "128Gi"})) ==
               :none
    end

    test "a short interval on a larger ring cannot inflate turnover from a smaller budget" do
      days = correction_days(evicted_bytes: 15 * @gibibyte, last_ring_budget_bytes: 50 * @gibibyte)
      days = List.update_at(days, 5, &Map.put(&1, :last_ring_budget_bytes, 128 * @gibibyte))
      assert evaluate(correction_context(rollups: days)) == :none
    end
  end

  describe "evaluate/2 with regions pinned apart" do
    # An enterprise account whose us-east instance kept the 50Gi claim the
    # pin migration grandfathered, and whose later expansion to ap-southeast
    # was built at 16Gi.
    defp mixed_context(attrs) do
      context(
        Keyword.merge(
          [
            plan: :enterprise,
            current_claim_size: "50Gi",
            region_claim_sizes: %{"us-east" => "50Gi", "ap-southeast" => "16Gi"}
          ],
          attrs
        )
      )
    end

    defp in_region(rollups, region), do: Enum.map(rollups, &Map.put(&1, :region, region))

    test "a small region's shortfall is scaled from its own ring, not the account's largest pin" do
      # The readings production recorded on a 16Gi instance: a 12.5 GiB ring
      # shedding at 20.9 hours and cycling 4.6 rings over two days. Scaled
      # from the 50Gi the account's other regions hold, that proposed 200Gi.
      ring_bytes = 13_421_772_800

      rollups =
        2
        |> churn_days(@today,
          median_shed_age_seconds: 75_068,
          median_ring_span_seconds: 94_300,
          evicted_bytes: round(2.3 * ring_bytes),
          last_ring_budget_bytes: ring_bytes
        )
        |> in_region("ap-southeast")

      assert {:grow, "55Gi", evidence} = evaluate(mixed_context(rollups: rollups))
      assert evidence["region"] == "ap-southeast"
      assert evidence["region_claim_size"] == "16Gi"
      assert evidence["ring_turnover"] == 4.6
    end

    test "a small region short of the floor is raised to the account's claim" do
      # 16Gi keeping 3 days projects 20Gi, under the 50Gi the rest of the
      # account holds. The answer is that claim, not a step clamped away.
      rollups = 14 |> marginal_churn(@today) |> in_region("ap-southeast")

      assert {:grow, "50Gi", evidence} = evaluate(mixed_context(rollups: rollups))
      assert evidence["region"] == "ap-southeast"
      assert evidence["region_claim_size"] == "16Gi"
    end

    test "a small region whose projection lands under its own pin is still raised" do
      # A span well past the floor with a shed age just under it projects
      # below the 16Gi the region holds; clamped against the account's claim
      # that read as no change and the region stayed short forever.
      rollups = 14 |> churn_at(@today, 250_000, 330_000) |> in_region("ap-southeast")

      assert {:grow, "50Gi", _evidence} = evaluate(mixed_context(rollups: rollups))
    end

    test "a region at the account's claim that projects no growth proposes nothing" do
      rollups = churn_at(14, @today, 250_000, 330_000)

      assert evaluate(mixed_context(rollups: rollups)) == :none
    end

    test "a small region's growth past the account's claim is bounded by its own step" do
      # Two confirmed days of severe shedding take four times the ring they
      # measured: 64Gi, not four times the account's 50Gi.
      rollups = 2 |> severe_churn(@today) |> in_region("ap-southeast")

      assert {:grow, "64Gi", _evidence} = evaluate(mixed_context(rollups: rollups))
    end

    test "raising a small region never passes the plan's ceiling" do
      rollups = 14 |> marginal_churn(@today) |> in_region("ap-southeast")

      context =
        mixed_context(
          plan: :pro,
          current_claim_size: "300Gi",
          region_claim_sizes: %{"us-east" => "300Gi", "ap-southeast" => "16Gi"},
          rollups: rollups
        )

      assert evaluate(context) == :none
    end
  end

  describe "evaluate/2 across regions" do
    test "a growing region wins over a shrinking one" do
      rollups =
        moderate_churn(14, @today) ++ Enum.map(fitting_days(30, @today), &Map.put(&1, :region, "eu-west"))

      assert {:grow, "40Gi", evidence} = evaluate(context(rollups: rollups))
      assert evidence["region"] == "us-east"
    end

    test "shrinking needs every region with data to agree" do
      rollups =
        fitting_days(30, @today) ++
          Enum.map(churn_days(5, @today, median_shed_age_seconds: 5 * @day_seconds), &Map.put(&1, :region, "eu-west"))

      assert evaluate(context(rollups: rollups)) == :none
    end
  end

  test "an unparsable current claim yields no proposal" do
    assert evaluate(context(current_claim_size: "whatever", rollups: churn_days(14, @today))) == :none
  end

  test "no rollups yield no proposal" do
    assert evaluate(context([])) == :none
  end

  describe "the default policy's calibration" do
    # 1.5 days: growth reads shed age against it and lands at it plus a
    # quarter. Each input sits where the previous 3-day calibration, or a
    # middle tier left at a third of the new floor, answers differently.
    test "two days of retention fits, thirty hours grows to the floor plus headroom" do
      fits = churn_at(14, @today, 2 * @day_seconds, 2 * @day_seconds)
      assert ClaimSizing.evaluate(context(rollups: fits)) == :none

      short = churn_at(14, @today, 30 * 3_600, round(1.5 * @day_seconds))
      assert {:grow, "20Gi", evidence} = ClaimSizing.evaluate(context(rollups: short))
      assert evidence["window_days"] == 14
      assert evidence["retention_floor_seconds"] == round(1.5 * @day_seconds)
    end

    # The one-day retention alert pages after three days, so a sub-day
    # reading has to confirm on the five-day rung, not wait for fourteen.
    test "twenty hours of retention confirms within five days" do
      rollups = churn_at(5, @today, 20 * 3_600, 20 * 3_600)

      assert {:grow, "36Gi", evidence} = ClaimSizing.evaluate(context(rollups: rollups))
      assert evidence["window_days"] == 5
      assert evidence["qualifying_threshold_seconds"] == 88_128
    end

    # An air account on 8Gi in eu-east, as production rolled it up.
    # Each day's median sits either side of the middle tier's 24.5 hours, and
    # 11-19's burst evicted content an overnight lull had aged past the floor
    # while also shedding content under an hour old. Read day by day, 11-19
    # broke every rung; pooled, 11-19 and 11-20 shed most of their evictions
    # inside 24.5 hours across 3.8 rings.
    test "a day aged past the threshold joins the window's pool instead of breaking it" do
      ring_bytes = 5_368_709_120

      days = [
        {~D[2026-11-17], 30, 16_102_396_713, 103_863, 315_434, 100, {0, 0, 0, 12, 16}},
        {~D[2026-11-18], 6, 3_220_400_332, 75_517, 76_067, 96, {0, 0, 0, 6, 6}},
        {~D[2026-11-19], 24, 12_877_145_838, 134_172, 135_060, 100, {4, 4, 6, 6, 12}},
        {~D[2026-11-20], 14, 7_511_651_250, 75_645, 75_932, 94, {0, 0, 0, 14, 14}}
      ]

      thresholds = ClaimSizing.shed_age_thresholds()
      assert thresholds == [3_600, 12_960, 28_800, 88_128, 129_600]

      rollups =
        Enum.map(days, fn {date, evictions, bytes, shed, span, occupancy, counts} ->
          rollup(date,
            region: "eu-east",
            eviction_count: evictions,
            evicted_bytes: bytes,
            median_shed_age_seconds: shed,
            median_ring_span_seconds: span,
            shed_age_counts: thresholds |> Enum.map(&Integer.to_string/1) |> Enum.zip(Tuple.to_list(counts)) |> Map.new(),
            snapshot_count: 192,
            max_occupancy_percent: occupancy,
            last_ring_budget_bytes: ring_bytes,
            min_ring_budget_bytes: ring_bytes
          )
        end) ++
          [
            rollup(~D[2026-11-21],
              region: "eu-east",
              snapshot_count: 66,
              max_occupancy_percent: 93,
              last_ring_budget_bytes: ring_bytes,
              min_ring_budget_bytes: ring_bytes
            )
          ]

      context =
        context(
          plan: :air,
          current_claim_size: "8Gi",
          region_claim_sizes: %{"eu-east" => "8Gi"},
          today: ~D[2026-11-21],
          rollups: rollups
        )

      assert {:grow, "13Gi", evidence} = ClaimSizing.evaluate(context)
      assert evidence["region"] == "eu-east"
      assert evidence["window_days"] == 2
      assert evidence["qualifying_threshold_seconds"] == 88_128
      assert evidence["eviction_count"] == 38
      assert evidence["evictions_under_threshold"] == 20
      assert evidence["ring_turnover"] == 3.8

      # Rolled up before the counts existed, 11-19 has only its median to go
      # on, which votes nothing under the threshold.
      uncounted = Enum.map(rollups, &Map.put(&1, :shed_age_counts, nil))
      assert ClaimSizing.evaluate(context(context, rollups: uncounted)) == :none
    end

    test "ordinary days of a right-sized ring outvote one short day" do
      ring_bytes = 5 * @gibibyte
      thresholds = ClaimSizing.shed_age_thresholds()

      day = fn date, shed_seconds, under ->
        rollup(date,
          eviction_count: 6,
          evicted_bytes: 3 * @gibibyte,
          median_shed_age_seconds: shed_seconds,
          median_ring_span_seconds: shed_seconds,
          shed_age_counts: Map.new(thresholds, &{Integer.to_string(&1), if(&1 > shed_seconds, do: under, else: 0)}),
          snapshot_count: 192,
          max_occupancy_percent: 98,
          last_ring_budget_bytes: ring_bytes
        )
      end

      healthy = for offset <- 13..0//-1, do: day.(Date.add(@today, -offset), 2 * @day_seconds, 0)
      short = List.replace_at(healthy, 12, day.(Date.add(@today, -1), 20 * 3_600, 6))

      assert ClaimSizing.evaluate(context(plan: :air, current_claim_size: "8Gi", rollups: short)) == :none
    end

    test "a ring shrinks on retention once a month keeps three floors, 4.5 days" do
      month = fn shed_days ->
        for offset <- 29..0//-1 do
          rollup(Date.add(@today, -offset),
            eviction_count: 10,
            evicted_bytes: 2 * @gibibyte,
            median_shed_age_seconds: round(shed_days * @day_seconds),
            median_ring_span_seconds: round(4.8 * @day_seconds),
            snapshot_count: 96,
            max_occupancy_percent: 98,
            last_ring_budget_bytes: 54 * @gibibyte
          )
        end
      end

      context = context(current_claim_size: "64Gi")

      assert {:shrink, "32Gi", evidence} = ClaimSizing.evaluate(context(context, rollups: month.(4.6)))
      assert evidence["qualifying_threshold_seconds"] == round(4.5 * @day_seconds)
      assert ClaimSizing.evaluate(context(context, rollups: month.(4.4))) == :none
    end
  end
end
