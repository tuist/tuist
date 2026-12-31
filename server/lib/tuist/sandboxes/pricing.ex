defmodule Tuist.Sandboxes.Pricing do
  @moduledoc """
  What an account's sandbox usage is worth, and what of it is billed.

  Each platform is priced like its runners. A Mac costs what a macOS runner
  minute does, $0.05 for every minute it runs, whatever its shape: a host
  runs two VMs at most, so a smaller Mac takes the same share of it. A Linux
  sandbox is priced on the Linux runner rate card, $0.048 per vCPU-hour and
  $0.006 per GiB-hour of memory, the two parts every Linux runner shape's
  price adds up to (2 vCPU / 8 GB at $0.0024 a minute), disk included.

  Memory is billed max(request, use): every running Linux sandbox its
  shape's memory, which the host keeps for it, and also what its VM held
  past that at each report (its process's Pss, less the VMM's 64 MiB). A
  Linux sandbox bursts: it is billed CPU, every 30 seconds while it runs,
  for the larger of what it used and its guarantee
  (`Tuist.Sandboxes.Sandbox.guaranteed_cpu_milli/1`), at least a quarter
  vCPU per GiB of memory, which is the hosts' own ratio (32 vCPUs to 128
  GB). Paused or archived sandboxes use no CPU or memory.

  A persistent sandbox's archive is billed as storage while it sleeps in
  object storage (`Tuist.Sandboxes.meter_storage/0`), at $0.03 per
  GiB-month (730 hours) beyond the first 10 GiB the account holds at any
  moment, which are free. The rate passes on what keeping archives costs
  us, so persistent sandboxes earn on their compute, not their storage. A
  paused one still on its node's disk is not billed: the node holds it for
  a few hours before the archive tier moves it.

  Sandbox usage is billed on the runner meters, as remote execution is
  (`metered_units/3`): a Mac's milliseconds are macOS compute units, and a
  Linux sandbox's value is converted to Linux compute units, milliseconds of
  the 2 vCPU / 8 GB baseline. It therefore shares the runners' free monthly
  minutes (100 macOS, 2,500 Linux), their trials and their prepaid credit,
  and appears on the invoice as runner compute. Runners and remote execution
  are taken to spend the free minutes first and sandboxes what is left
  (`Tuist.Runners.Allowance.sandbox_charges/3`).

  Cloud simulators and emulators (`Tuist.Sandboxes.Simulators`) cost $0.02
  for every minute each of them runs, not their host's time: a simulator
  minute is 0.4 macOS minutes and an emulator minute 25/3 Linux baseline
  minutes, which is what $0.02 buys of each. An account running four
  simulators on one Mac pays $0.08 a minute for it.

  Usage before `Tuist.Environment.sandboxes_billing_starts_at/0`, and all of
  it while that is unset, is covered as early access. So are simulators and
  emulators before `Tuist.Environment.simulators_billing_starts_at/0`,
  which is set when they are generally available.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Billing.UsagePricing
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Prepaid
  alias Tuist.Sandboxes.Analytics

  @cents_per_vcpu_hour 4.8
  @cents_per_gib_hour 0.6
  @cents_per_macos_minute 5
  @cents_per_simulator_minute 2
  @cents_per_gib_month 3
  @free_storage_gib 10
  @hours_per_month 730

  def cents_per_vcpu_hour, do: @cents_per_vcpu_hour
  def cents_per_gib_hour, do: @cents_per_gib_hour
  def cents_per_macos_minute, do: @cents_per_macos_minute
  def cents_per_simulator_minute, do: @cents_per_simulator_minute
  def cents_per_gib_month, do: @cents_per_gib_month
  def free_storage_gib, do: @free_storage_gib
  def hours_per_month, do: @hours_per_month

  @doc "Whether sandbox usage is billed now."
  def billing_started?, do: started?(Tuist.Environment.sandboxes_billing_starts_at())

  defp started?(nil), do: false
  defp started?(starts_at), do: not DateTime.after?(starts_at, DateTime.utc_now())

  @doc "Whether cloud simulators and emulators are billed now."
  def simulators_billing_started? do
    billing_started?() and started?(Tuist.Environment.simulators_billing_starts_at())
  end

  @doc """
  The runner compute-unit milliseconds the account's billable sandbox usage
  in `[from, to)` adds to each runner meter, `%{macos: ms, linux: ms}`,
  without platforms that ran nothing. Usage before billing started adds
  nothing, and a simulator's or emulator's before they are billed.

  A Mac's milliseconds are macOS compute units as they are, and a
  simulator's are 2/5 of one, $0.02 of the $0.05 a macOS minute costs. A Linux
  sandbox's vCPU- and GiB-milliseconds are worth what that many Linux
  baseline milliseconds are: the baseline's 2 vCPUs and 8 GiB cost
  2 × $0.048 + 8 × $0.006 = $0.144 an hour, so a vCPU-millisecond is a third
  of a baseline millisecond and a GiB-millisecond a twenty-fourth. A stored
  GiB-millisecond beyond the free storage is worth $0.03 / 730 hours, a
  3,504th of a baseline millisecond, and an emulator millisecond, $1.20 an
  hour, 25/3 of one.
  """
  def metered_units(account_id, %DateTime{} = from, %DateTime{} = to) when is_integer(account_id),
    do: account_id |> billable_days(from, to) |> units()

  defp billable_days(account_id, from, to) do
    case billable_from(from) do
      %DateTime{} = billable_from ->
        if DateTime.before?(billable_from, to),
          do:
            Analytics.billable_usage(account_id, billable_from, to,
              simulators_from: Tuist.Environment.simulators_billing_starts_at()
            ),
          else: []

      nil ->
        []
    end
  end

  @doc """
  The period's sandbox usage per runner meter: what it is worth, what early
  access, a runner trial and the free runner minutes cover, and what is
  billed, with its value per day and where the period lands at its rate so
  far.

  Simulators and emulators are billed on the same meters, so the meter rows
  (`platforms`, `gross`, `billed`, `days`) include them. `sandboxes` and
  `simulators` split the period between the dashboard's two cards: each
  meter's trial, free minutes and bill go to its sandboxes and its
  simulators in proportion to what each of them adds to the billable units,
  so the two cards add up to the meters. The simulators' card counts from
  their billing start only.
  """
  def period_breakdown(%Account{id: account_id} = account, {%DateTime{} = period_start, %DateTime{} = period_end}) do
    now = DateTime.utc_now()
    usage_end = if DateTime.before?(now, period_end), do: now, else: period_end
    usage = Analytics.billable_usage(account_id, period_start, usage_end)
    previous = Analytics.billable_usage(account_id, Timex.shift(period_start, months: -1), period_start)
    billable_days = billable_days(account_id, period_start, usage_end)
    billable = units(billable_days)
    charges = Allowance.sandbox_charges(account, {period_start, usage_end}, billable)

    totals = totals(usage)
    previous_totals = totals(previous)
    billable_totals = totals(billable_days)
    project = &UsagePricing.project(&1, period_start, period_end, usage_end)

    platforms = [
      platform_row(:macos, totals, billable, charges, %{
        minutes: totals.macos_ms / 60_000,
        previous_minutes: div(previous_totals.macos_ms, 60_000),
        projected_minutes: project.(div(totals.macos_ms, 60_000))
      }),
      platform_row(:linux, totals, billable, charges, %{
        vcpu_hours: totals.linux_vcpu_ms / 3_600_000,
        memory_gib_hours: totals.linux_gib_ms / 3_600_000,
        cpu: linux_cpu(totals),
        # The rest of the sandboxes' value, so the receipt's lines add up to it.
        storage_gib_months: totals.linux_storage_gib_ms / (@hours_per_month * 3_600_000),
        storage: linux_storage(totals),
        memory:
          :linux
          |> value(totals)
          |> Money.subtract(linux_cpu(totals))
          |> Money.subtract(linux_storage(totals))
          |> Money.subtract(device_value(totals.emulator_ms))
          |> positive(),
        previous_vcpu_hours: previous_totals.linux_vcpu_ms / 3_600_000,
        projected_vcpu_hours: project.(div(totals.linux_vcpu_ms, 3_600_000))
      })
    ]

    previous_billable = account_id |> billable_days(Timex.shift(period_start, months: -1), period_start) |> totals()

    # The simulators' card starts when their billing does: earlier minutes
    # stay in the meter rows' early access credit and nowhere else.
    devices =
      for {meter, platform, key} <- [{hd(platforms), :ios, :simulator_ms}, {List.last(platforms), :android, :emulator_ms}] do
        ms = Map.fetch!(billable_totals, key)

        device_row(meter, platform, %{
          minutes: ms / 60_000,
          gross: device_value(ms),
          previous_minutes: div(Map.fetch!(previous_billable, key), 60_000),
          projected_minutes: project.(div(ms, 60_000))
        })
      end

    sandbox_rows =
      [platforms, devices, [totals.simulator_ms, totals.emulator_ms]]
      |> Enum.zip()
      |> Enum.map(fn {meter, device, ms} -> subtract_row(meter, device, device_value(ms)) end)

    days =
      Enum.map(usage, fn day ->
        devices = device_ms_dollars(Map.get(day, :simulator_ms, 0) + Map.get(day, :emulator_ms, 0))
        dollars = day_dollars(day)
        %{date: day.date, dollars: dollars, sandboxes: dollars - devices}
      end)

    device_days =
      Enum.map(billable_days, fn day ->
        %{
          date: day.date,
          ios: device_ms_dollars(Map.get(day, :simulator_ms, 0)),
          android: device_ms_dollars(Map.get(day, :emulator_ms, 0))
        }
      end)

    %{
      period_start: DateTime.to_date(period_start),
      period_end: DateTime.to_date(period_end),
      used?: usage != [],
      platforms: platforms,
      gross: sum(platforms, :gross),
      billed: sum(platforms, :billed),
      days: card_days(days, :dollars, []),
      projected_days: projected_days(days, :dollars, period_start, period_end, usage_end),
      sandboxes: %{
        period_start: DateTime.to_date(period_start),
        period_end: DateTime.to_date(period_end),
        used?: totals.macos_ms > 0 or totals.linux_vcpu_ms > 0 or totals.linux_storage_gib_ms > 0,
        platforms: sandbox_rows,
        gross: sum(sandbox_rows, :gross),
        billed: sum(sandbox_rows, :billed),
        days: card_days(days, :sandboxes, []),
        projected_days: projected_days(days, :sandboxes, period_start, period_end, usage_end)
      },
      simulators: %{
        period_start: DateTime.to_date(period_start),
        period_end: DateTime.to_date(period_end),
        used?: billable_totals.simulator_ms > 0 or billable_totals.emulator_ms > 0,
        platforms: devices,
        gross: sum(devices, :gross),
        billed: sum(devices, :billed),
        days: card_days(device_days, :devices, [:ios, :android]),
        projected_days: projected_days(device_days, :devices, period_start, period_end, usage_end)
      }
    }
  end

  # A card's days, valued in `dollars`, with the parts it splits them into.
  defp card_days(days, field, parts) do
    days
    |> Enum.map(&Map.put(Map.take(&1, [:date | parts]), :dollars, card_dollars(&1, field)))
    |> Enum.reject(&(&1.dollars == 0))
  end

  defp card_dollars(day, :devices), do: day.ios + day.android
  defp card_dollars(day, field), do: Map.fetch!(day, field)

  defp projected_days(days, field, period_start, period_end, usage_end) do
    UsagePricing.projected_days(
      %{dollars: days |> Enum.map(&card_dollars(&1, field)) |> Enum.sum()},
      period_start,
      period_end,
      usage_end
    )
  end

  # The share of a meter row that its simulators or emulators make up from
  # their billing start: the meter's trial, free minutes and bill in
  # proportion to their value.
  defp device_row(meter, platform, %{gross: gross} = figures) do
    meter_billable = Money.subtract(meter.gross, meter.early_access_credit)
    share = &share(&1, gross, meter_billable)
    trial_covered = share.(meter.trial_covered)
    billed = share.(meter.billed)

    Map.merge(figures, %{
      id: to_string(platform),
      platform: platform,
      trial_covered: trial_covered,
      included_credit: gross |> Money.subtract(trial_covered) |> Money.subtract(billed) |> positive(),
      billed: billed
    })
  end

  defp share(%Money{} = money, %Money{amount: part}, %Money{amount: whole}) when whole > 0,
    do: Money.new(round(money.amount * min(part, whole) / whole), money.currency)

  defp share(%Money{currency: currency}, _part, _whole), do: Money.new(0, currency)

  # A meter row without its simulators or emulators, `value` all of
  # theirs and the device row the part billed: its sandboxes.
  defp subtract_row(meter, device, value) do
    early_access = Money.subtract(value, device.gross)

    [:trial_covered, :included_credit, :billed]
    |> Enum.reduce(meter, fn key, row ->
      Map.put(row, key, positive(Money.subtract(Map.fetch!(meter, key), Map.fetch!(device, key))))
    end)
    |> Map.merge(%{
      gross: positive(Money.subtract(meter.gross, value)),
      early_access_credit: positive(Money.subtract(meter.early_access_credit, early_access))
    })
  end

  defp platform_row(platform, totals, billable, charges, figures) do
    gross = value(platform, totals)
    compute_unit_ms = Map.get(billable, platform, 0)
    billable_value = Prepaid.on_demand_cost_for_milliseconds(platform, compute_unit_ms)
    %{trial_covered: trial_covered, billed: billed} = Map.fetch!(charges, platform)

    Map.merge(figures, %{
      id: to_string(platform),
      platform: platform,
      compute_unit_ms: compute_unit_ms,
      gross: gross,
      early_access_credit: positive(Money.subtract(gross, billable_value)),
      trial_covered: trial_covered,
      included_credit: billable_value |> Money.subtract(trial_covered) |> Money.subtract(billed) |> positive(),
      billed: billed
    })
  end

  defp value(:macos, totals), do: Prepaid.on_demand_cost_for_milliseconds(:macos, macos_units(totals))

  # Valued as the compute units it is billed as, so a fully billed period
  # shows no early access credit from rounding.
  defp value(:linux, totals), do: Prepaid.on_demand_cost_for_milliseconds(:linux, linux_units(totals))

  defp linux_cpu(totals), do: Money.new(round(totals.linux_vcpu_ms * @cents_per_vcpu_hour / 3_600_000), :USD)

  defp device_value(ms), do: Money.new(round(ms * @cents_per_simulator_minute / 60_000), :USD)

  defp device_ms_dollars(ms), do: ms * @cents_per_simulator_minute / 60_000 / 100

  defp macos_units(totals),
    do: round(totals.macos_ms + totals.simulator_ms * @cents_per_simulator_minute / @cents_per_macos_minute)

  defp linux_storage(totals),
    do: Money.new(round(totals.linux_storage_gib_ms * @cents_per_gib_month / (@hours_per_month * 3_600_000)), :USD)

  # A baseline millisecond is worth $0.144 an hour, so a stored GiB-millisecond,
  # $0.03 a 730-hour month, is 3 / (730 × 14.4) of one, and an emulator
  # millisecond, 120 cents an hour, 120 / 14.4 = 25/3.
  defp linux_units(totals),
    do:
      round(
        totals.linux_vcpu_ms / 3 + totals.linux_gib_ms / 24 +
          totals.linux_storage_gib_ms * @cents_per_gib_month / (@hours_per_month * 14.4) +
          totals.emulator_ms * @cents_per_simulator_minute * 60 / 14.4
      )

  defp day_dollars(day) do
    (day.macos_ms * @cents_per_macos_minute / 60_000 +
       (day.linux_vcpu_ms * @cents_per_vcpu_hour + day.linux_gib_ms * @cents_per_gib_hour) / 3_600_000 +
       Map.get(day, :linux_storage_gib_ms, 0) * @cents_per_gib_month / (@hours_per_month * 3_600_000) +
       (Map.get(day, :simulator_ms, 0) + Map.get(day, :emulator_ms, 0)) * @cents_per_simulator_minute / 60_000) / 100
  end

  @doc "Convert metered or hypothetical usage in milliseconds to runner units by platform."
  def units(days) do
    totals = totals(days)

    Map.reject(%{macos: macos_units(totals), linux: linux_units(totals)}, fn {_platform, ms} -> ms == 0 end)
  end

  defp totals(days) do
    zero = %{macos_ms: 0, linux_vcpu_ms: 0, linux_gib_ms: 0, linux_storage_gib_ms: 0, simulator_ms: 0, emulator_ms: 0}

    Enum.reduce(days, zero, fn day, acc -> Map.new(acc, fn {key, ms} -> {key, ms + Map.get(day, key, 0)} end) end)
  end

  defp billable_from(from) do
    case Tuist.Environment.sandboxes_billing_starts_at() do
      nil -> nil
      starts_at -> Enum.max([from, starts_at], DateTime)
    end
  end

  defp sum(rows, key), do: Enum.reduce(rows, Money.new(0, :USD), &Money.add(&2, Map.fetch!(&1, key)))

  defp positive(%Money{amount: amount} = money) when amount > 0, do: money
  defp positive(_money), do: Money.new(0, :USD)
end
