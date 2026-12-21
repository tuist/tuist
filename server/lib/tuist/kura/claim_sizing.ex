defmodule Tuist.Kura.ClaimSizing do
  @moduledoc """
  Decides one account's disk claim from its storage rollups. Pure: rollups in,
  at most one recommended change out.

  Growth is driven by shed age (how soon after being written content was
  evicted). Confirmation scales with severity: the worse the shedding, the
  shorter the window, and a tier's window can be bought down with the volume
  the ring cycled in place of elapsed time. The step a reading may take scales
  with the confirmation behind it. A step clamped below its own projection lets
  the next one confirm on a single day of the resized ring that cycled at least
  a ring, within each rung's own window of the resize. Below the fast-growth
  size no step bound applies short of that size, so a small claim reaches it in
  one rebuild.

  Shrinking has two signals. A ring that never evicts produces no shed age at
  all, so it shrinks on occupancy: every day of a month either stayed under
  the occupancy line or peaked where holding it at the target occupancy would
  take at least a tenth less claim. A ring that rotates shrinks on retention
  once every day of a month kept its content for three retention floors: it
  lands where the floor plus the growth headroom would be kept, at most halving
  the claim in one step. Neither goes under the plan's starting claim. Both are
  slower to confirm than any growth, because a shrink that overshoots costs a
  rebuild to undo and one that waits costs only disk.

  Moderate excess retention can correct sooner: fourteen complete days,
  seven active eviction days and two ring budgets of turnover permit at most
  a quarter off the claim. Known idle time is discounted from retention, and
  every resize restarts the evidence window. Corrections smaller than a tenth
  of the account claim are withheld to avoid rebuilding for rounding noise.

  Each region is measured against the claim its own instances hold, since that
  is the ring its telemetry describes. The account keeps one claim, the largest
  any region needs, so a region pinned under it that runs short is raised to it
  even when its own ring asks for less.

  Windows count rollup rows, one row being one UTC day per account-region.
  Today's row is live, so a one-row window can be satisfied in minutes. Rows
  are the mechanism; give any reader a duration.

  A growth window is judged on the evictions of all its days pooled: more
  than half of them must have shed content younger than the rung's threshold.
  A day whose own median misses the threshold joins the pool rather than
  ending the window, so one day aged by an overnight lull cannot hide a ring
  that sheds hours-old content around it, while ordinary days of a
  right-sized ring outvote a single short one.

  A day that misses a growth threshold because the account was idle is passed
  over instead: a day it wrote nothing to a full ring, one it barely wrote to
  next to such a day, or one with either inside its shed age. A day with no
  measured shed age and no idle explanation still ends the window. Shrinking
  still needs every day in its window.
  """

  alias Tuist.Kura.Regions

  @gibibyte 1024 * 1024 * 1024
  @seconds_per_day 86_400

  @default_policy %{
    # The retention growth aims at: shed age under it grows the claim, which
    # then lands at the floor plus the headroom (1.9 days). Promotion keeps
    # what is read alive past its segment, so shed age measures content left
    # unread through that much writing, not time since it was last used.
    retention_floor_days: 1.5,
    ceiling: %{air: "64Gi", pro: "256Gi", enterprise: "256Gi"},
    # Ordered shortest window first, but for the last rung; the first rung a
    # reading satisfies wins.
    # The absolute arm does not move when the floor is recalibrated, and the
    # middle tier sits at 0.68 of the 1.5-day floor (24.5 hours) so a sub-day
    # reading still confirms within five days, before the one-day retention
    # alert's three-day window runs out. A tier appears twice where volume can
    # stand in for elapsed time: the ring the account cycled is evidence the
    # same reading held all day. Turnover counts rings across the whole
    # window, so two over two days is one a day.
    grow_windows: [
      %{shed_age_under: {:seconds, 3_600}, window_days: 1, min_ring_turnover: 1.0},
      %{shed_age_under: {:seconds, 28_800}, window_days: 1, min_ring_turnover: 2.0},
      %{shed_age_under: {:seconds, 28_800}, window_days: 2},
      %{shed_age_under: {:floor_fraction, 0.1}, window_days: 2},
      %{shed_age_under: {:floor_fraction, 0.68}, window_days: 2, min_ring_turnover: 2.0},
      %{shed_age_under: {:floor_fraction, 0.68}, window_days: 5},
      %{shed_age_under: {:floor_fraction, 1.0}, window_days: 14},
      # The last resort for a sub-day reading the ladder cannot confirm across
      # days, as when the days around it sit next to an idle weekend: two rings
      # in one day are the same volume the two-day rung asks for. It comes last
      # so a reading any longer window confirms keeps that window's larger step.
      %{shed_age_under: {:floor_fraction, 0.68}, window_days: 1, min_ring_turnover: 2.0}
    ],
    grow_headroom_factor: 1.25,
    shrink_window_days: 30,
    shrink_occupancy_percent: 40,
    shrink_target_occupancy_percent: 60,
    shrink_min_reduction_percent: 10,
    # Three floors, so the halving one step may take still leaves a ring
    # holding 1.5 floors, clear of the 1.25 growth projects to and twice the
    # floor the longest growth rung reads.
    retention_shrink_window_days: 30,
    retention_shrink_floor_multiple: 3,
    retention_correction_window_days: 14,
    retention_correction_min_active_days: 7,
    retention_correction_min_ring_turnover: 2.0,
    retention_correction_floor_multiple: 1.5,
    retention_correction_max_reduction_percent: 25,
    retention_correction_min_reduction_percent: 10,
    max_step_factor: 2.0,
    max_confirmed_step_factor: 4.0,
    # Up to this size a growth step lands on its projection instead of the step
    # factor: a starting claim one warm overruns otherwise climbs it one rebuild
    # per doubling, each rebuild emptying the cache it is growing.
    fast_growth_until: "64Gi"
  }

  def default_policy, do: @default_policy

  @doc """
  The shed-age thresholds the growth rungs read, in seconds, ascending: what a
  storage rollup counts each day's evictions against.
  """
  def shed_age_thresholds(policy \\ @default_policy) do
    floor_seconds = round(policy.retention_floor_days * @seconds_per_day)

    policy.grow_windows
    |> Enum.map(&shed_age_threshold(&1.shed_age_under, floor_seconds))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  How many days before today a verdict can read: a growth window collects its
  days and may pass over as many again, and each shrink window reads its own.
  """
  def lookback_days(policy \\ @default_policy) do
    Enum.max([
      2 * passable_days(policy),
      policy.shrink_window_days,
      policy.retention_shrink_window_days,
      policy.retention_correction_window_days
    ])
  end

  @doc """
  Evaluates one account's rollups against the policy.

  Takes a context map with:

    * `:plan` - the account's sizing plan (`:air`, `:pro`, or `:enterprise`)
    * `:current_claim_size` - the claim the account's instances resolve today
    * `:region_claim_sizes` - optional, the claim pinned in each region, by
      region; a region missing from it is measured against
      `:current_claim_size`
    * `:rollups` - `Tuist.Kura.StorageRollup` rows (or maps with the same
      keys) covering the policy windows
    * `:last_resized_at` - when sizing last changed this account's claim, or
      `nil`; only rollups from days after it are evaluated
    * `:capped_resize_from` - the claim the last applied resize grew from when
      that growth was capped (see `capped_growth?/2`), or `nil`
    * `:today` - the evaluation date
    * `:ceiling` - optional, the claim staff let this account grow to in
      place of its plan's ceiling (`Tuist.Kura.ClaimCeiling`)

  Returns `{:grow | :shrink, recommended_claim_size, evidence}` or `:none`, or
  `{:clamped, wanted_claim_size, evidence}` when a region needs to grow but
  the claim already sits at the plan's ceiling, so no change can be
  recommended.
  Claims are account-scoped while telemetry is per region, so regions are
  evaluated independently and merged conservatively: any growing region grows
  the account to the largest target, and shrinking needs every region with
  data to agree. A growth whose target the account's claim already covers
  recommends that claim, to raise the region pinned under it.
  """
  def evaluate(context, policy \\ @default_policy) do
    case Regions.parse_storage_quantity(context.current_claim_size) do
      {:ok, current_bytes} ->
        context.rollups
        |> reject_pre_resize(context.last_resized_at)
        |> Enum.group_by(& &1.region)
        |> Enum.map(fn {region, rollups} ->
          evaluate_region(region, rollups, region_claim(context, region, current_bytes), context, policy)
        end)
        |> merge_verdicts(current_bytes, context, policy)

      :error ->
        :none
    end
  end

  @doc """
  Whether an applied growth landed below the claim its own evidence projected
  from the ring it measured, because the step bound or the plan ceiling
  clamped it.
  """
  def capped_growth?(proposal, policy \\ @default_policy)

  def capped_growth?(
        %{direction: :grow, current_claim_size: current, recommended_claim_size: recommended, evidence: evidence},
        policy
      ) do
    with {:ok, claim_bytes} <- Regions.parse_storage_quantity(Map.get(evidence, "region_claim_size", current)),
         {:ok, recommended_bytes} <- Regions.parse_storage_quantity(recommended),
         %{"retention_floor_seconds" => floor_seconds, "median_ring_span_seconds" => span_seconds}
         when is_number(floor_seconds) and is_number(span_seconds) <- evidence do
      recommended_bytes < round(projected_bytes(claim_bytes, floor_seconds, span_seconds, policy))
    else
      _ -> false
    end
  end

  def capped_growth?(_proposal, _policy), do: false

  # Days up to and including a resize measured the previous claim's ring.
  defp reject_pre_resize(rollups, nil), do: rollups

  defp reject_pre_resize(rollups, last_resized_at) do
    resize_date = DateTime.to_date(last_resized_at)
    Enum.reject(rollups, &(Date.compare(&1.date, resize_date) != :gt))
  end

  # The claim pinned on the region's instances funds the ring its telemetry
  # measured, so it is what that ring's reading scales: read against the
  # account's largest pin, a 16Gi region's shortfall is sized as if it ran
  # 50Gi. A region with no pin renders the account's claim.
  defp region_claim(context, region, current_bytes) do
    with claim when is_binary(claim) <- context |> Map.get(:region_claim_sizes, %{}) |> Map.get(region),
         {:ok, claim_bytes} <- Regions.parse_storage_quantity(claim) do
      {claim, claim_bytes}
    else
      _ -> {context.current_claim_size, current_bytes}
    end
  end

  defp evaluate_region(region, rollups, {claim, claim_bytes}, context, policy) do
    by_date = Map.new(rollups, &{&1.date, &1})
    floor_seconds = round(policy.retention_floor_days * @seconds_per_day)

    cond do
      grow = grow_verdict(by_date, floor_seconds, claim_bytes, context, policy) ->
        {target_bytes, evidence} = grow
        {:grow, region, target_bytes, claim_bytes, Map.put(evidence, "region_claim_size", claim)}

      window =
          qualifying_window(
            by_date,
            context.today,
            policy.shrink_window_days,
            0,
            &shrink_standing(&1, claim_bytes, policy)
          ) ->
        {:shrink, :occupancy, region, shrink_target_bytes(window, policy), claim_bytes, shrink_evidence(window, policy)}

      retention = retention_verdict(by_date, floor_seconds, claim_bytes, context, policy) ->
        {target_bytes, evidence} = retention
        {:shrink, :retention, region, target_bytes, claim_bytes, Map.put(evidence, "region_claim_size", claim)}

      correction = retention_correction_verdict(by_date, floor_seconds, claim_bytes, context, policy) ->
        {target_bytes, evidence} = correction

        {:shrink, :retention_correction, region, target_bytes, claim_bytes, Map.put(evidence, "region_claim_size", claim)}

      true ->
        {:none, region}
    end
  end

  defp grow_verdict(by_date, floor_seconds, claim_bytes, context, policy) do
    idle_dates = idle_dates(by_date, context.today, policy)

    rung_verdict(policy.grow_windows, by_date, idle_dates, floor_seconds, claim_bytes, context, policy) ||
      capped_resize_verdict(by_date, idle_dates, floor_seconds, claim_bytes, context, policy)
  end

  defp rung_verdict(rungs, by_date, idle_dates, floor_seconds, claim_bytes, context, policy) do
    Enum.find_value(rungs, fn rung ->
      threshold_seconds = shed_age_threshold(rung.shed_age_under, floor_seconds)
      standing = &grow_standing(&1, idle_dates, threshold_seconds)

      with window when not is_nil(window) <-
             qualifying_window(by_date, context.today, rung.window_days, passable_days(policy), standing),
           true <- mostly_under?(window, threshold_seconds),
           true <- turnover_cleared?(window, rung) do
        {grow_target_bytes(window, claim_bytes, floor_seconds, rung, policy),
         grow_evidence(window, floor_seconds, threshold_seconds)}
      else
        _ -> nil
      end
    end)
  end

  # The capped step's evidence already proved the ring short, so a rung
  # confirms on one day of the resized ring, at the one-day bound, until its
  # own window could have run since the resize, unless another day of the
  # resized ring shed past the rung's threshold. That day pays in volume, as
  # the ladder's own one-day rungs do: a rebuilt ring sheds nothing older than
  # itself, so shed age alone cannot tell a short ring from a young one.
  defp capped_resize_verdict(_by_date, _idle_dates, _floor_seconds, _claim_bytes, %{capped_resize_from: nil}, _policy),
    do: nil

  defp capped_resize_verdict(by_date, idle_dates, floor_seconds, claim_bytes, context, policy) do
    previous_bytes = quantity_bytes(context.capped_resize_from)
    resize_date = DateTime.to_date(context.last_resized_at)
    resized = Map.filter(by_date, fn {_date, rollup} -> resized_ring?(rollup, previous_bytes) end)
    one_day_turnover = one_day_ring_turnover(policy)

    Enum.find_value(policy.grow_windows, fn rung ->
      horizon = Date.add(resize_date, rung.window_days)
      days = Map.filter(resized, fn {date, _rollup} -> Date.compare(date, horizon) != :gt end)
      turnover = max(Map.get(rung, :min_ring_turnover, 0), one_day_turnover)
      one_day_rung = Map.merge(rung, %{window_days: 1, min_ring_turnover: turnover})

      with false <- shed_past_threshold?(days, idle_dates, shed_age_threshold(rung.shed_age_under, floor_seconds)),
           {target_bytes, evidence} <-
             rung_verdict([one_day_rung], days, idle_dates, floor_seconds, claim_bytes, context, policy) do
        {target_bytes, Map.put(evidence, "after_capped_resize", true)}
      else
        _ -> nil
      end
    end)
  end

  # One day stands in for a rung's window only while nothing the resized ring
  # measured says otherwise. A day it shed content that outlived the rung's
  # threshold, and was not idle, is the window's own answer, and one day under
  # it does not outweigh that. A day that shed nothing is not evidence either
  # way: a rebuilt ring refills before it sheds.
  defp shed_past_threshold?(days, idle_dates, threshold_seconds) do
    Enum.any?(days, fn {_date, rollup} ->
      rollup.eviction_count > 0 and grow_standing(rollup, idle_dates, threshold_seconds) in [:pooled, :breaks]
    end)
  end

  defp one_day_ring_turnover(policy) do
    policy.grow_windows
    |> Enum.filter(&(&1.window_days == 1))
    |> Enum.map(& &1.min_ring_turnover)
    |> Enum.min()
  end

  # A claim funds a ring smaller than itself, so the day's smallest ring clears
  # the replaced claim only when no instance ran the old ring that day.
  defp resized_ring?(%{min_ring_budget_bytes: ring_bytes}, previous_bytes) do
    is_integer(ring_bytes) and ring_bytes > previous_bytes
  end

  defp shed_age_threshold({:seconds, seconds}, _floor_seconds), do: seconds
  defp shed_age_threshold({:floor_fraction, fraction}, floor_seconds), do: round(floor_seconds * fraction)

  # An unmeasured ring is no denominator, so a rung that asks for turnover
  # goes unproven rather than falling back to the claim: the claim also funds
  # upload staging, a spare segment and the index, so it is materially larger
  # than the ring it pays for and would read turnover low on every account.
  defp turnover_cleared?(window, rung) do
    case {Map.get(rung, :min_ring_turnover), ring_turnover(window)} do
      {nil, _turnover} -> true
      {_minimum, nil} -> false
      {minimum, turnover} -> turnover >= minimum
    end
  end

  defp ring_turnover(window) do
    case ring_budget_bytes(window) do
      nil -> nil
      budget_bytes -> window |> Enum.map(& &1.evicted_bytes) |> Enum.sum() |> Kernel./(budget_bytes)
    end
  end

  # The ring the nodes reported running, taken at its smallest across the
  # window. A window never spans a resize, so the days normally agree; when
  # they do not, every byte in the sum went out against a ring at least this
  # small.
  defp ring_budget_bytes(window) do
    window
    |> Enum.map(& &1.last_ring_budget_bytes)
    |> Enum.reject(&(is_nil(&1) or &1 <= 0))
    |> Enum.min(fn -> nil end)
  end

  # Backfill cannot fake this: shed age is measured from the content's own
  # version, so a ring filled from a peer reports old ages, not young ones.
  defp grow_day?(rollup, threshold_seconds) do
    rollup.eviction_count > 0 and rollup.median_shed_age_seconds != nil and
      rollup.median_shed_age_seconds < threshold_seconds
  end

  # A day without snapshots breaks the streak: absence of evidence is not a
  # small working set.
  defp shrink_day?(rollup, claim_bytes, policy) do
    rollup.snapshot_count > 0 and rollup.eviction_count == 0 and
      rollup.max_occupancy_percent != nil and room_to_shrink?(rollup, claim_bytes, policy)
  end

  # A ring that never evicts but sits between the occupancy line and the
  # target still holds more than it needs. It qualifies when its peak, held
  # at the target occupancy, fits in a claim at least the minimum reduction
  # smaller, so a ring already near the target is not rebuilt for a sliver. A
  # day with no live reading measured no peak to hold.
  defp room_to_shrink?(rollup, claim_bytes, policy) do
    rollup.max_occupancy_percent < policy.shrink_occupancy_percent or
      (is_integer(rollup.max_live_segment_bytes) and
         rollup.max_live_segment_bytes * 100 * 100 <=
           claim_bytes * policy.shrink_target_occupancy_percent * (100 - policy.shrink_min_reduction_percent))
  end

  # A live day only adds evictions and raises its peak, so today's row that has
  # already evicted or filled past the line contradicts the shrink however
  # early in the day it is.
  defp shrink_standing(nil, _claim_bytes, _policy), do: :breaks

  defp shrink_standing(rollup, claim_bytes, policy) do
    cond do
      shrink_day?(rollup, claim_bytes, policy) -> :qualifies
      rollup.eviction_count > 0 -> :contradicts
      rollup.max_occupancy_percent != nil and not room_to_shrink?(rollup, claim_bytes, policy) -> :contradicts
      true -> :breaks
    end
  end

  # Every day of the window kept what it shed past the threshold, or shed
  # nothing at all. The claim is projected from the shortest span any of those
  # days measured, because it has to keep the floor on that day too. A window
  # that shed nothing measured no span, and a ring that fills without rotating
  # is not evidence of how much less it could hold.
  defp retention_verdict(by_date, floor_seconds, claim_bytes, context, policy) do
    threshold_seconds = floor_seconds * policy.retention_shrink_floor_multiple
    standing = &retention_standing(&1, threshold_seconds)

    with window when is_list(window) <-
           qualifying_window(by_date, context.today, policy.retention_shrink_window_days, 0, standing),
         span_seconds when is_integer(span_seconds) <- shortest(window, :median_ring_span_seconds) do
      {round(projected_bytes(claim_bytes, floor_seconds, span_seconds, policy)),
       retention_evidence(window, floor_seconds, threshold_seconds)}
    else
      _ -> nil
    end
  end

  # Today's row that has already shed content younger than the threshold
  # contradicts the shrink. Its median can still rise before the day ends, but
  # vetoing costs a shrink a day at most, while passing over it would discard
  # the only reading against it. One that has shed nothing young yet, or has
  # not sent its first snapshot, has measured nothing and is passed over.
  defp retention_standing(nil, _threshold_seconds), do: :breaks

  defp retention_standing(rollup, threshold_seconds) do
    cond do
      shed_young?(rollup, threshold_seconds) -> :contradicts
      retention_day?(rollup) -> :qualifies
      true -> :breaks
    end
  end

  defp shed_young?(rollup, threshold_seconds) do
    rollup.eviction_count > 0 and rollup.median_shed_age_seconds != nil and
      rollup.median_shed_age_seconds < threshold_seconds
  end

  # A day without snapshots breaks the window here too. Unlike growth, no
  # earlier day is passed over: one that shed content younger than the
  # threshold is the evidence against shrinking, however idle the days around
  # it were.
  defp retention_day?(rollup) do
    rollup.snapshot_count > 0 and (rollup.eviction_count == 0 or rollup.median_shed_age_seconds != nil)
  end

  defp retention_correction_verdict(by_date, floor_seconds, claim_bytes, context, policy) do
    threshold_seconds = round(floor_seconds * policy.retention_correction_floor_multiple)
    idle_dates = idle_dates(by_date, context.today, policy)
    adjusted = Map.new(by_date, fn {date, row} -> {date, discount_idle_time(row, idle_dates)} end)

    standing = fn row ->
      if correction_contradicted?(row, threshold_seconds),
        do: :contradicts,
        else: retention_standing(row, threshold_seconds)
    end

    with false <- correction_contradicted?(Map.get(adjusted, context.today), threshold_seconds),
         window when is_list(window) <-
           collect_window(
             adjusted,
             Date.add(context.today, -1),
             policy.retention_correction_window_days,
             0,
             standing,
             []
           ),
         active = Enum.filter(window, &(&1.eviction_count > 0 and not MapSet.member?(idle_dates, &1.date))),
         true <- length(active) >= policy.retention_correction_min_active_days,
         turnover when is_number(turnover) <- correction_turnover(active),
         true <- turnover >= policy.retention_correction_min_ring_turnover,
         true <- Enum.all?(active, &is_integer(&1.median_ring_span_seconds)),
         span_seconds when is_integer(span_seconds) <- shortest(active, :median_ring_span_seconds) do
      evidence =
        active
        |> retention_evidence(floor_seconds, threshold_seconds)
        |> Map.merge(%{
          "window_days" => length(window),
          "active_days" => length(active),
          "ring_turnover" => round_turnover(turnover),
          "ring_budget_bytes" => active |> Enum.map(& &1.last_ring_budget_bytes) |> Enum.max(),
          "idle_time_discounted" => true,
          "max_reduction_percent" => policy.retention_correction_max_reduction_percent
        })

      {round(projected_bytes(claim_bytes, floor_seconds, span_seconds, policy)), evidence}
    else
      _ -> nil
    end
  end

  defp correction_contradicted?(nil, _threshold_seconds), do: false

  defp correction_contradicted?(row, threshold_seconds) do
    row.eviction_count > 0 and
      (not is_integer(row.median_shed_age_seconds) or not is_integer(row.median_ring_span_seconds) or
         row.median_shed_age_seconds < threshold_seconds or row.median_ring_span_seconds < threshold_seconds)
  end

  # The first and last date of an eviction's age are partial. Only whole
  # intervening days known to be idle can be subtracted from the measurement.
  defp discount_idle_time(row, idle_dates) do
    Enum.reduce([:median_shed_age_seconds, :median_ring_span_seconds], row, fn key, adjusted ->
      case Map.fetch!(row, key) do
        seconds when is_integer(seconds) ->
          whole_days = max(div(seconds, @seconds_per_day) - 1, 0)
          idle_days = Enum.count(idle_dates, &(Date.diff(row.date, &1) in 1..whole_days//1))
          Map.put(adjusted, key, seconds - idle_days * @seconds_per_day)

        _ ->
          adjusted
      end
    end)
  end

  # A changing or missing budget must not make a quiet interval look like
  # representative turnover. Use the largest measured budget, unlike growth.
  defp correction_turnover(active) do
    budgets = Enum.map(active, & &1.last_ring_budget_bytes)

    if Enum.all?(budgets, &(is_integer(&1) and &1 > 0)) do
      Enum.sum(Enum.map(active, & &1.evicted_bytes)) / Enum.max(budgets)
    end
  end

  # Idle time can only lengthen a shed age, so a day under the threshold
  # qualifies however little it evicted, today's live row included. A day over
  # it is passed over when it was idle itself or an idle day sits inside its
  # shed age: the gap may be all it measured. Any other day that measured shed
  # ages joins the window's pool, where its evictions vote with the rest;
  # today's live row is passed over instead, since its day is not over.
  defp grow_standing(nil, _idle_dates, _threshold_seconds), do: :breaks

  defp grow_standing(rollup, idle_dates, threshold_seconds) do
    cond do
      grow_day?(rollup, threshold_seconds) -> :qualifies
      MapSet.member?(idle_dates, rollup.date) -> :passed_over
      idle_within_shed_age?(rollup, idle_dates) -> :passed_over
      rollup.eviction_count > 0 and rollup.median_shed_age_seconds != nil -> :pooled
      true -> :breaks
    end
  end

  # More than half of the window's evictions shed content younger than the
  # threshold. Days are weighted by how much they evicted, so a quiet day's
  # reading counts for as little as it measured.
  defp mostly_under?(window, threshold_seconds) do
    {under, total} =
      Enum.reduce(window, {0, 0}, fn rollup, {under, total} ->
        {under + evictions_under(rollup, threshold_seconds), total + rollup.eviction_count}
      end)

    under * 2 > total
  end

  # A row rolled up before the counts existed, or counted against another
  # policy's thresholds, falls back to its median: under it, at least half the
  # day was, and it counts whole; over it, it counts nothing.
  defp evictions_under(rollup, threshold_seconds) do
    case rollup |> Map.get(:shed_age_counts) |> Kernel.||(%{}) |> Map.get(Integer.to_string(threshold_seconds)) do
      count when is_integer(count) -> count
      _missing -> if grow_day?(rollup, threshold_seconds), do: rollup.eviction_count, else: 0
    end
  end

  # The whole days the median shed content outlived, and always the day
  # before, which it outlived at least in part.
  defp idle_within_shed_age?(%{median_shed_age_seconds: nil}, _idle_dates), do: false

  defp idle_within_shed_age?(rollup, idle_dates) do
    days = max(div(rollup.median_shed_age_seconds, @seconds_per_day), 1)
    Enum.any?(1..days, &MapSet.member?(idle_dates, Date.add(rollup.date, -&1)))
  end

  # Idle is read from the account's own telemetry, never a calendar: weekends
  # and holidays differ by country, one account can build from several, and a
  # local weekend straddles UTC dates. A day the account wrote nothing to a
  # full ring is idle. A day it barely wrote to one is idle only next to such
  # a day, which is the UTC day a local weekend's edge falls into: a ring that
  # already holds the retention floor sheds about one ring per floor on an
  # ordinary day, so without that anchor every day of a right-sized ring would
  # read as idle instead of saying the claim fits. A ring under the shrink
  # line that evicted nothing is the claim fitting. Today's live row is never
  # blank: just after midnight it has written nothing yet, and reading that as
  # idle would pass over yesterday's quiet day as a weekend's edge.
  defp idle_dates(by_date, today, policy) do
    blank_dates =
      for {date, rollup} <- by_date, date != today, blank_day?(rollup, policy), into: MapSet.new(), do: date

    for {date, rollup} <- by_date,
        quiet_day?(rollup, policy),
        next_to_blank_day?(date, blank_dates),
        into: blank_dates,
        do: date
  end

  defp blank_day?(rollup, policy), do: full_ring?(rollup, policy) and rollup.eviction_count == 0

  defp quiet_day?(rollup, policy) do
    full_ring?(rollup, policy) and negligible_evictions?(rollup, policy)
  end

  defp full_ring?(rollup, policy) do
    rollup.snapshot_count > 0 and rollup.max_occupancy_percent != nil and
      rollup.max_occupancy_percent >= policy.shrink_occupancy_percent
  end

  defp next_to_blank_day?(date, blank_dates) do
    MapSet.member?(blank_dates, Date.add(date, -1)) or MapSet.member?(blank_dates, Date.add(date, 1))
  end

  defp negligible_evictions?(%{last_ring_budget_bytes: budget_bytes} = rollup, policy)
       when is_integer(budget_bytes) and budget_bytes > 0,
       do: rollup.evicted_bytes * policy.retention_floor_days <= budget_bytes

  defp negligible_evictions?(_rollup, _policy), do: false

  # As many as the longest window is long: the longest any reading is asked to
  # hold. Past that, the days either side of the gap are no longer one reading.
  defp passable_days(policy) do
    policy.grow_windows
    |> Enum.map(& &1.window_days)
    |> Enum.max()
  end

  # Walks back from today. Today's row is live, so it counts when it qualifies
  # and is passed over when it has not measured enough to: the hour the sweep
  # runs never breaks a streak. One that already contradicts the verdict ends
  # it. Every earlier day passed over spends one of `passable_days`.
  defp qualifying_window(by_date, today, window_days, passable_days, standing) do
    rollup = Map.get(by_date, today)
    yesterday = Date.add(today, -1)

    case standing.(rollup) do
      :qualifies -> collect_window(by_date, yesterday, window_days - 1, passable_days, standing, [rollup])
      :contradicts -> nil
      _standing -> collect_window(by_date, yesterday, window_days, passable_days, standing, [])
    end
  end

  defp collect_window(_by_date, _day, 0, _passable_days, _standing, window), do: window

  defp collect_window(by_date, day, remaining_days, passable_days, standing, window) do
    rollup = Map.get(by_date, day)
    previous_day = Date.add(day, -1)

    case standing.(rollup) do
      counted when counted in [:qualifies, :pooled] ->
        collect_window(by_date, previous_day, remaining_days - 1, passable_days, standing, [rollup | window])

      :passed_over when passable_days > 0 ->
        collect_window(by_date, previous_day, remaining_days, passable_days - 1, standing, window)

      _standing ->
        nil
    end
  end

  defp grow_target_bytes(window, claim_bytes, floor_seconds, rung, policy) do
    span_seconds = window |> Enum.map(& &1.median_ring_span_seconds) |> median()

    claim_bytes
    |> projected_bytes(floor_seconds, span_seconds, policy)
    |> min(max(claim_bytes * max_step_factor(rung, policy), quantity_bytes(policy.fast_growth_until)))
    |> max(claim_bytes)
    |> round()
  end

  # Projected from the retention the measured claim buys, plus headroom so a
  # correct resize does not land on the boundary it is escaping. A shrink lands
  # on the same point from the other side.
  defp projected_bytes(claim_bytes, floor_seconds, span_seconds, policy) do
    claim_bytes * (floor_seconds / max(span_seconds, 1)) * policy.grow_headroom_factor
  end

  # The bound scales with the confirmation behind the reading: one day buys a
  # doubling, a tier proven across days buys the projection's own answer. It
  # binds only under 22.5 hours of retention at 2x and 11.25 hours at 4x, so an
  # account near the floor is sized by the projection either way and the one
  # furthest under it arrives in a single rebuild rather than three. Neither
  # binds under `fast_growth_until`.
  defp max_step_factor(%{window_days: 1}, policy), do: policy.max_step_factor
  defp max_step_factor(_rung, policy), do: policy.max_confirmed_step_factor

  defp shrink_target_bytes(window, policy) do
    peak_bytes =
      window
      |> Enum.map(&(&1.max_live_segment_bytes || 0))
      |> Enum.max()

    round(peak_bytes * 100 / policy.shrink_target_occupancy_percent)
  end

  defp merge_verdicts(verdicts, current_bytes, context, policy) do
    grows = for {:grow, region, target, claim, evidence} <- verdicts, do: {region, target, claim, evidence}

    shrinks =
      for {:shrink, signal, region, target, claim, evidence} <- verdicts, do: {signal, region, target, claim, evidence}

    cond do
      grows != [] -> finalize_grow(grows, current_bytes, context, policy)
      shrinks != [] and length(shrinks) == length(verdicts) -> finalize_shrink(shrinks, current_bytes, context, policy)
      true -> :none
    end
  end

  defp finalize_grow(grows, current_bytes, context, policy) do
    {region, target_bytes, _claim_bytes, evidence} = Enum.max_by(grows, &elem(&1, 1))
    bytes = target_bytes |> min(quantity_bytes(ceiling(context, policy))) |> max(current_bytes)

    cond do
      bytes > current_bytes -> {:grow, to_gibibyte_quantity(bytes), Map.put(evidence, "region", region)}
      raised = raise_to_account_claim(grows, current_bytes, context, policy) -> raised
      # A ring that needs more than the claim it holds, and nothing to do about
      # it because the claim already sits at the plan's ceiling. Said apart from
      # `:none` so the sweep can report it: otherwise it writes no proposal and
      # reads exactly like an account that fits.
      target_bytes > current_bytes -> {:clamped, to_gibibyte_quantity(target_bytes), Map.put(evidence, "region", region)}
      true -> :none
    end
  end

  # A region pinned under the account's claim that runs short is raised to
  # that claim even when its own ring asks for less: the account's content is
  # replicated into every region, so a smaller ring sheds it sooner than the
  # rest. Never past the plan's ceiling, which a claim pinned above it
  # already is.
  defp raise_to_account_claim(grows, current_bytes, context, policy) do
    short = Enum.filter(grows, fn {_region, _target, claim_bytes, _evidence} -> claim_bytes < current_bytes end)

    if short != [] and current_bytes <= quantity_bytes(ceiling(context, policy)) do
      {region, _target_bytes, _claim_bytes, evidence} = Enum.max_by(short, &elem(&1, 1))
      {:grow, context.current_claim_size, Map.put(evidence, "region", region)}
    end
  end

  # One step at most halves the claim, unless a region already runs the
  # account's rotating content on a smaller claim and keeps three floors
  # there: that claim is measured rather than projected, so the step may go to
  # it. A ring that never filled measures nothing about rotating content and
  # does not count. No shrink goes under the claim the plan starts an account
  # at.
  defp finalize_shrink(shrinks, current_bytes, context, policy) do
    {_signal, region, target_bytes, _claim_bytes, evidence} = Enum.max_by(shrinks, &elem(&1, 2))

    measured =
      for {signal, _region, _target_bytes, claim_bytes, _evidence} <- shrinks,
          signal in [:retention, :retention_correction],
          do: claim_bytes

    correction? = Enum.any?(shrinks, &(elem(&1, 0) == :retention_correction))

    step_bytes =
      if correction? do
        ceil(current_bytes * (100 - policy.retention_correction_max_reduction_percent) / 100)
      else
        Enum.min([round(current_bytes / policy.max_step_factor) | measured])
      end

    bytes =
      target_bytes
      |> max(step_bytes)
      |> max(quantity_bytes(Regions.storage_profile(context.plan).claim_size))
      |> min(current_bytes)

    recommended = to_gibibyte_quantity(bytes)

    saving = current_bytes - quantity_bytes(recommended)
    significant? = not correction? or saving * 100 >= current_bytes * policy.retention_correction_min_reduction_percent
    measured_regions = Enum.map(shrinks, &elem(&1, 1))
    missing_regions = Map.keys(Map.get(context, :region_claim_sizes, %{})) -- measured_regions

    if saving > 0 and significant? and (not correction? or missing_regions == []) do
      evidence = Map.put(evidence, "region", region)

      evidence =
        if correction?,
          do: Map.put(evidence, "max_reduction_percent", policy.retention_correction_max_reduction_percent),
          else: evidence

      {:shrink, recommended, evidence}
    else
      :none
    end
  end

  defp grow_evidence(window, floor_seconds, threshold_seconds) do
    %{
      "signal" => "shed_age_below_retention_floor",
      "window_days" => length(window),
      "retention_floor_seconds" => floor_seconds,
      "qualifying_threshold_seconds" => threshold_seconds,
      "median_shed_age_seconds" => window |> Enum.map(& &1.median_shed_age_seconds) |> median(),
      "median_ring_span_seconds" => window |> Enum.map(& &1.median_ring_span_seconds) |> median(),
      "evicted_bytes" => window |> Enum.map(& &1.evicted_bytes) |> Enum.sum(),
      "ring_budget_bytes" => ring_budget_bytes(window),
      "ring_turnover" => window |> ring_turnover() |> round_turnover(),
      "eviction_count" => window |> Enum.map(& &1.eviction_count) |> Enum.sum(),
      "evictions_under_threshold" => window |> Enum.map(&evictions_under(&1, threshold_seconds)) |> Enum.sum()
    }
  end

  defp round_turnover(nil), do: nil
  defp round_turnover(turnover), do: Float.round(turnover, 1)

  defp shrink_evidence(window, policy) do
    %{
      "signal" => "occupancy_below_threshold",
      "window_days" => length(window),
      "occupancy_threshold_percent" => policy.shrink_occupancy_percent,
      "min_reduction_percent" => policy.shrink_min_reduction_percent,
      "max_occupancy_percent" => window |> Enum.map(& &1.max_occupancy_percent) |> Enum.max(),
      "peak_live_segment_bytes" => window |> Enum.map(&(&1.max_live_segment_bytes || 0)) |> Enum.max()
    }
  end

  defp retention_evidence(window, floor_seconds, threshold_seconds) do
    %{
      "signal" => "retention_above_floor",
      "window_days" => length(window),
      "retention_floor_seconds" => floor_seconds,
      "qualifying_threshold_seconds" => threshold_seconds,
      "shortest_shed_age_seconds" => shortest(window, :median_shed_age_seconds),
      "shortest_ring_span_seconds" => shortest(window, :median_ring_span_seconds),
      "evicted_bytes" => window |> Enum.map(& &1.evicted_bytes) |> Enum.sum()
    }
  end

  defp shortest(window, key) do
    window
    |> Enum.map(&Map.fetch!(&1, key))
    |> Enum.reject(&is_nil/1)
    |> Enum.min(fn -> nil end)
  end

  # How far a claim may grow: the account's own ceiling when staff set one,
  # otherwise its plan's. The plan's starting claim, which bounds every shrink,
  # is the other place a plan changes the outcome.
  defp ceiling(%{ceiling: ceiling}, _policy) when is_binary(ceiling), do: ceiling
  defp ceiling(context, policy), do: Map.get(policy.ceiling, context.plan, policy.ceiling.air)

  defp quantity_bytes(quantity) do
    {:ok, bytes} = Regions.parse_storage_quantity(quantity)
    bytes
  end

  # Rounded up so a target is never under-provisioned by the rounding.
  defp to_gibibyte_quantity(bytes) do
    "#{max(div(bytes + @gibibyte - 1, @gibibyte), 1)}Gi"
  end

  defp median([]), do: nil

  defp median(values) do
    sorted = values |> Enum.reject(&is_nil/1) |> Enum.sort()

    case length(sorted) do
      0 -> nil
      count when rem(count, 2) == 1 -> Enum.at(sorted, div(count, 2))
      count -> div(Enum.at(sorted, div(count, 2) - 1) + Enum.at(sorted, div(count, 2)), 2)
    end
  end
end
