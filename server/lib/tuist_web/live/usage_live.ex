defmodule TuistWeb.UsageLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.EmptyCardSection
  import TuistWeb.Components.Skeleton
  import TuistWeb.Widget

  alias Phoenix.LiveView.AsyncResult
  alias Tuist.Authorization
  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Projects
  alias Tuist.RemoteExecution.Usage, as: RemoteExecutionUsage
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.CacheVolumeBilling
  alias Tuist.Runners.Prepaid
  alias Tuist.Sandboxes.Pricing, as: SandboxPricing
  alias Tuist.Utilities.ByteFormatter
  alias TuistWeb.CldrHelpers
  alias TuistWeb.Utilities.Query

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: current_user}} = socket) do
    if Authorization.authorize(:account_dashboard_read, current_user, account) != :ok do
      raise TuistWeb.Errors.NotFoundError,
            dgettext("dashboard_usage", "The page you are looking for doesn't exist or has been moved.")
    end

    runner_breakdown = Allowance.period_breakdown(account)
    runners_enabled = Environment.runners_available?()

    # Twelve is enough history to look back a year without listing
    # periods the account did not exist for; empty ones simply report
    # nothing.
    periods = Billing.recent_billing_periods(account, 12)

    # Read once and kept, because `handle_params/3` runs on every period
    # change and `Prepaid.balance/2` does not cache a nil: an account
    # with no credit would otherwise pay a Stripe round trip each time.
    prepaid_balance = Prepaid.balance(account)

    {:ok,
     socket
     |> assign(:head_title, "#{dgettext("dashboard_usage", "Usage")} · #{account.name} · Tuist")
     |> assign(:periods, periods)
     |> assign(:runner_breakdown, runner_breakdown)
     |> assign(:runners_enabled, runners_enabled)
     |> assign(
       :remote_execution_enabled,
       FeatureFlags.bazel_remote_execution_enabled?(account) and Projects.has_remote_execution_projects?(account)
     )
     |> assign(
       :sandboxes_enabled,
       FeatureFlags.sandboxes_enabled?(account) and
         Authorization.authorize(:sandboxes_read, current_user, account) == :ok
     )
     |> assign(
       :simulators_enabled,
       FeatureFlags.cloud_simulators_enabled?(account) and
         Authorization.authorize(:sandboxes_read, current_user, account) == :ok
     )
     |> assign(:cache_view, "charge")
     |> assign(:prepaid_balance, prepaid_balance)}
  end

  @cache_views ["charge", "egress", "requests"]

  @impl true
  def handle_params(
        params,
        uri,
        %{assigns: %{selected_account: account, periods: periods, prepaid_balance: prepaid_balance}} = socket
      ) do
    period = selected_period(periods, params["period"])

    runner_breakdown = Allowance.period_breakdown(account, period)

    {:noreply,
     socket
     |> assign(:uri, URI.parse(uri))
     |> assign(:selected_period, period)
     |> assign(:runner_breakdown, runner_breakdown)
     |> assign(:runner_group_by, runner_group_by_param(params["runner-group-by"]))
     |> assign_async(:usage_pricing, fn ->
       {:ok, %{usage_pricing: UsagePricing.period_breakdown(account, period)}}
     end)
     |> assign_async(:storage, fn ->
       {:ok, %{storage: CacheVolumeBilling.period_breakdown(account, period)}}
     end)
     |> assign_metered_usage(account, period, runner_breakdown, period_balance(prepaid_balance, period == hd(periods)))}
  end

  # A prepaid balance is what the account holds today, so it describes
  # only the period still being accrued. The grants that covered a closed
  # period were drawn down when it was invoiced, and today's balance says
  # nothing about what that invoice came to, so a closed period reports
  # its usage charge and no credit at all.
  defp period_balance(balance, true = _current?), do: balance
  defp period_balance(_balance, false), do: nil

  # Remote execution and sandboxes report on the runner meters, so the
  # runner grants draw down on them too, and the credit can only be split
  # once all three charges are known. One task loads both cards and the
  # coverage together rather than three that would have to wait on each
  # other.
  defp assign_metered_usage(socket, account, period, runner_breakdown, balance) do
    %{remote_execution_enabled: remote_execution?} = socket.assigns
    # Simulators bill on the sandbox meters, so one breakdown serves both cards.
    sandboxes? = socket.assigns.sandboxes_enabled or socket.assigns.simulators_enabled

    keys =
      Enum.filter(
        [
          remote_execution? && :remote_execution_usage,
          sandboxes? && :sandbox_usage,
          balance && :prepaid_coverage
        ],
        & &1
      )

    # Without a balance there is nothing to wait for, so the runner card
    # renders its charge straight away.
    socket = if balance, do: socket, else: assign(socket, :prepaid_coverage, AsyncResult.ok(nil))

    if keys == [] do
      socket
    else
      assign_async(socket, keys, fn ->
        remote_execution = if remote_execution?, do: RemoteExecutionUsage.period_breakdown(account, period)
        sandboxes = if sandboxes?, do: SandboxPricing.period_breakdown(account, period)

        coverage =
          prepaid_coverage(balance,
            runners: runner_breakdown.billed,
            remote_execution: billed_or_zero(remote_execution, runner_breakdown.billed),
            sandboxes: card_billed(sandboxes, :sandboxes, runner_breakdown.billed),
            simulators: card_billed(sandboxes, :simulators, runner_breakdown.billed)
          )

        {:ok,
         Map.take(
           %{remote_execution_usage: remote_execution, sandbox_usage: sandboxes, prepaid_coverage: coverage},
           keys
         )}
      end)
    end
  end

  defp billed_or_zero(nil, %Money{currency: currency}), do: Money.new(0, currency)
  defp billed_or_zero(%{billed: billed}, _), do: billed

  # What one of the sandbox breakdown's cards, sandboxes or simulators, billed.
  defp card_billed(nil, _card, money), do: billed_or_zero(nil, money)
  defp card_billed(breakdown, card, money), do: billed_or_zero(Map.fetch!(breakdown, card), money)

  @doc """
  The period whose start matches the `period` param, or the current one.
  """
  def selected_period(periods, nil), do: hd(periods)

  def selected_period(periods, param) do
    Enum.find(periods, hd(periods), fn {period_start, _} ->
      Date.to_iso8601(DateTime.to_date(period_start)) == param
    end)
  end

  def period_param({period_start, _}), do: Date.to_iso8601(DateTime.to_date(period_start))

  def period_patch(uri, period) do
    query =
      uri.query
      |> Kernel.||("")
      |> URI.decode_query()
      |> Map.put("period", period_param(period))
      |> URI.encode_query()

    "#{uri.path}?#{query}"
  end

  def period_label({period_start, period_end}) do
    "#{Timex.format!(period_start, "{Mshort} {D}")} – #{Timex.format!(period_end, "{Mshort} {D}, {YYYY}")}"
  end

  @impl true
  def handle_event("select_cache_view", %{"widget" => view}, socket) do
    {:noreply, assign(socket, :cache_view, cache_view_param(view))}
  end

  defp cache_view_param(view) when view in @cache_views, do: view
  defp cache_view_param(_view), do: "charge"

  @doc """
  Every date the runner chart draws, spend and projection alike.

  The axis labels only its first and last date, so it has to know about
  the days still ahead; derived from spend alone it stopped at today.
  """
  def runner_chart_dates(breakdown) do
    (breakdown.by_repository ++ breakdown.projected_days)
    |> Enum.map(& &1.date)
    |> Enum.uniq()
    |> Enum.sort(Date)
  end

  @doc """
  Chart options for the runner spend series. Dollars on the y axis, not
  bytes, and a date x axis spanning the billing month.
  """
  def runner_chart_options(dates) do
    %{
      # Repositories are named in the tooltip; a legend repeats them and
      # steals height from a chart that is only 280px tall.
      legend: %{show: false},
      # `containLabel` lets the grid reserve whatever the axis labels
      # need. Currency labels are wider than the byte labels the traffic
      # chart uses, and a fixed left inset clipped the leading symbol.
      # `containLabel` reserves room for the labels themselves; the
      # insets are the breathing space around them, without which the
      # leading currency symbol and the outermost dates sit flush
      # against the edge and get clipped.
      grid: %{left: 12, right: 16, top: 16, bottom: 12, containLabel: true},
      xAxis: %{
        boundaryGap: false,
        type: "category",
        axisLabel: %{
          color: "var:noora-surface-label-secondary",
          formatter: "fn:toLocaleDate",
          customValues: [List.first(dates), List.last(dates)],
          padding: [6, 0, 0, 0]
        }
      },
      yAxis: %{
        splitNumber: 4,
        splitLine: %{lineStyle: %{color: "var:noora-chart-lines"}},
        axisLabel: %{color: "var:noora-surface-label-secondary", formatter: "fn:formatCurrency"}
      },
      tooltip: %{valueFormat: "fn:formatCurrency"}
    }
  end

  # Stacked segments sit next to each other, so neighbors alternate hues:
  # the purple primary and blue secondary tokens share a lightness and are
  # only ~27° apart, which made the two largest series hard to tell apart.
  # Blue is left out for that reason, and p99 because it is the same green
  # as tertiary.
  @repository_colors ["primary", "p50", "tertiary", "p90", "quaternary"]

  @doc """
  One stacked bar series per repository, valued in dollars.

  Stacked rather than overlaid: the reader's question is where a
  period's spend went, so the bars have to sum to the period's total
  and each segment has to be comparable against the others in the same
  day.
  """
  def runner_chart_series(by_repository, projected_days \\ [], group_by \\ "repository") do
    dates =
      (by_repository ++ projected_days)
      |> Enum.map(& &1.date)
      |> Enum.uniq()
      |> Enum.sort(Date)

    by_repository
    |> Enum.group_by(&runner_group_key(&1, group_by))
    |> Enum.sort_by(fn {_key, rows} -> -(rows |> Enum.map(&row_dollars/1) |> Enum.sum()) end)
    |> Enum.with_index()
    |> Enum.map(fn {{key, rows}, index} ->
      per_day = dollars_per_day(rows)

      %{
        color: "var:noora-chart-#{Enum.at(@repository_colors, rem(index, length(@repository_colors)))}",
        data: Enum.map(dates, fn date -> [date, per_day |> Map.get(date, 0.0) |> Float.round(2)] end),
        name: runner_group_label(key, group_by),
        type: "bar",
        stack: "spend"
      }
    end)
    |> Kernel.++(projected_series(projected_days, dates))
  end

  # Days the period has not reached yet, at the rate it has run so far.
  # Its own muted series rather than another repository, because it is a
  # forecast and should not read as spend that happened.
  defp projected_series([], _dates), do: []

  defp projected_series(projected_days, dates) do
    per_day = dollars_per_day(projected_days)

    [
      %{
        color: "var:noora-chart-lines",
        data: Enum.map(dates, fn date -> [date, per_day |> Map.get(date, 0.0) |> Float.round(2)] end),
        name: dgettext("dashboard_usage", "Projected"),
        type: "bar",
        stack: "spend"
      }
    ]
  end

  @runner_group_by_values ["repository", "platform"]

  @doc """
  The dimensions the runner chart can split its spend by, in the order
  the Group by dropdown lists them.
  """
  def runner_group_by_options do
    [
      %{value: "repository", label: dgettext("dashboard_usage", "Repository")},
      %{value: "platform", label: dgettext("dashboard_usage", "Platform")}
    ]
  end

  def runner_group_by_param(value) when value in @runner_group_by_values, do: value
  def runner_group_by_param(_value), do: "repository"

  def runner_group_by_patch(uri, value), do: "#{uri.path}?#{Query.put(uri.query, "runner-group-by", value)}"

  defp runner_group_key(row, "platform"), do: row.platform
  defp runner_group_key(row, _repository), do: row.repository

  defp runner_group_label(platform, "platform"), do: platform_label(platform)
  defp runner_group_label(repository, _repository), do: repository_label(repository)

  def repository_label(nil), do: dgettext("dashboard_usage", "Unknown")
  def repository_label(""), do: dgettext("dashboard_usage", "Unknown")
  def repository_label(repository), do: repository

  # The chart has no currency formatter for its data, only its labels,
  # so values arrive already in dollars. Each row is valued at its own
  # platform's rate before a day's rows are summed, and rounded only
  # once summed.
  defp dollars_per_day(rows) do
    Enum.reduce(rows, %{}, fn row, acc -> Map.update(acc, row.date, row_dollars(row), &(&1 + row_dollars(row))) end)
  end

  defp row_dollars(%{platform: platform, total_ms: total_ms}), do: Prepaid.on_demand_dollars(platform, total_ms)

  @doc """
  How much of this period's charges on the runner meters the account's
  prepaid credit would absorb, and what is left to pay.

  `charges` lists what runners, remote execution and sandboxes billed,
  in the order the credit is spent on them. All three report on the
  runner meters, so Stripe draws one grant down across them and the
  order only decides which card shows the credit; `:shares` holds each
  one's part. Prepaid credit is held at account level rather than per
  platform, so this is a whole-period figure rather than a line on any
  one receipt. It is an estimate: Stripe draws the grant down when it
  invoices, so what is shown here is what the current balance would
  cover if the period closed now.
  """
  def prepaid_coverage(nil, _charges), do: nil

  def prepaid_coverage(%{available: available}, charges) do
    {shares, left} =
      Enum.map_reduce(charges, available, fn {key, billed}, left ->
        covered = if Money.compare(left, billed) == -1, do: left, else: billed
        {{key, covered}, Money.subtract(left, covered)}
      end)

    covered = Money.subtract(available, left)
    billed = charges |> Keyword.values() |> Enum.reduce(&Money.add(&2, &1))

    %{available: available, covered: covered, due: Money.subtract(billed, covered), shares: Map.new(shares)}
  end

  @doc "Whether the prepaid credit takes anything off this period."
  def covers_usage?(nil), do: false
  def covers_usage?(%{covered: covered}), do: covered.amount > 0

  attr :coverage, :map, required: true

  def prepaid_receipt(assigns) do
    ~H"""
    <div data-part="receipt" data-kind="prepaid">
      <div data-part="heading">
        <span data-part="platform">{dgettext("dashboard_usage", "Prepaid credit")}</span>
      </div>
      <dl data-part="lines">
        <div data-part="line">
          <dt>{dgettext("dashboard_usage", "Balance")}</dt>
          <dd>{money_label(@coverage.available)}</dd>
        </div>
        <div data-part="line" data-kind="credit">
          <dt>{dgettext("dashboard_usage", "Covers this period")}</dt>
          <dd>{credit_label(@coverage.covered)}</dd>
        </div>
        <div data-part="line" data-kind="total">
          <dt>{dgettext("dashboard_usage", "Left to pay")}</dt>
          <dd>{money_label(@coverage.due)}</dd>
        </div>
      </dl>
      <p data-part="footnote">
        {dgettext(
          "dashboard_usage",
          "Covers runner, remote execution, and sandbox usage. Drawn down when the period is invoiced, so this is what your balance would cover today."
        )}
      </p>
    </div>
    """
  end

  @doc """
  What the account owes for one card's charge: its usage charge less the
  part of the prepaid balance that would cover it today.

  This is the figure a customer reads first, so it has to be the money
  rather than the line item the money lands on. The prepaid receipt
  breaks the period's total down into balance, drawdown and remainder.
  """
  def amount_due(%{billed: billed}, nil, _key), do: billed
  def amount_due(%{billed: billed}, %{shares: shares}, key), do: Money.subtract(billed, Map.fetch!(shares, key))

  @doc """
  The money a runner trial took off this row, or `nil` when it took
  none. A zero credit is a line that explains nothing, and an account
  that was never on a trial has no business being told about one.
  """
  def trial_credit(%{trial_covered: nil}), do: nil
  def trial_credit(%{trial_covered: %Money{amount: 0}}), do: nil
  def trial_credit(%{trial_covered: covered}), do: covered

  @doc """
  A credit, signed only when there is something to subtract. A bare
  "−0.00" reads as a rounding artefact rather than as nothing owed.
  """
  def credit_label(%Money{amount: 0}), do: money_label(Money.new(0, :USD))
  def credit_label(money), do: "−" <> money_label(money)

  def platform_shape(:macos), do: "8 vCPU / 24 GB"
  def platform_shape(:linux), do: "2 vCPU / 8 GB"
  def platform_shape(_other), do: ""

  @doc """
  The allowance expressed as the money it takes off the bill, so the
  receipt reads as a subtraction rather than as a bare minute count.
  """
  def included_credit_label(%{included_minutes: nil}), do: "—"

  def included_credit_label(%{gross: gross, trial_covered: trial_covered, billed: billed}) when not is_nil(gross) do
    # What a trial covered has a credit line of its own, so the allowance
    # only ever takes money off what was left billable after it. Reading
    # this off gross would subtract the trial twice.
    gross
    |> Money.subtract(trial_covered)
    |> Money.subtract(billed)
    |> credit_label()
  end

  def included_credit_label(_row), do: "—"

  @doc """
  Where the month lands if it carries on at this rate. A sentence
  rather than a column, because it is an extrapolation and should read
  like one.
  """
  def pace_label(%{projected_minutes: nil, previous_minutes: previous}) when previous > 0,
    do: dgettext("dashboard_usage", "Last period came to %{count} minutes.", count: CldrHelpers.format_number(previous))

  def pace_label(%{projected_minutes: nil}), do: nil

  def pace_label(%{minutes: minutes, projected_minutes: projected, previous_minutes: previous}) do
    pace =
      dgettext("dashboard_usage", "On track for about %{count} minutes this period.",
        count: CldrHelpers.format_number(projected)
      )

    case previous do
      previous when previous == 0 and minutes > 0 ->
        pace <> " " <> dgettext("dashboard_usage", "Nothing ran last period.")

      previous when previous == 0 ->
        pace

      _ ->
        pace <>
          " " <>
          dgettext("dashboard_usage", "Last period came to %{count}.", count: CldrHelpers.format_number(previous))
    end
  end

  def platform_label(:macos), do: dgettext("dashboard_usage", "macOS")
  def platform_label(:linux), do: dgettext("dashboard_usage", "Linux")
  def platform_label(other), do: to_string(other)

  @doc """
  Column heading carrying the period it covers, so the figures beneath
  it are not read as all-time.
  """
  def current_period_label(%{period_start: from, period_end: to}) do
    dgettext("dashboard_usage", "Current period %{from} – %{to}",
      from: Timex.format!(from, "{Mshort} {D}"),
      to: Timex.format!(to, "{Mshort} {D}")
    )
  end

  @doc """
  Money, or a dash for a platform with no agreed rate yet.
  """
  def money_label(nil), do: "—"
  def money_label(money), do: CldrHelpers.format_money(money)

  @doc """
  Chart options for a usage pricing chart whose values are in `unit`:
  `:currency`, `:bytes`, or `:count`.
  """
  def usage_chart_options(dates, unit) do
    formatter =
      case unit do
        :currency -> "fn:formatCurrency"
        :bytes -> "fn:formatBytes"
        :count -> "fn:formatNumber"
      end

    dates
    |> runner_chart_options()
    |> Map.merge(%{
      legend: chart_legend(),
      grid: %{left: 12, right: 16, top: 16, bottom: 40, containLabel: true},
      tooltip: %{valueFormat: formatter}
    })
    |> put_in([:yAxis, :axisLabel, :formatter], formatter)
  end

  defp chart_legend do
    %{
      left: "left",
      top: "bottom",
      orient: "horizontal",
      textStyle: %{
        color: "var:noora-surface-label-secondary",
        fontFamily: "monospace",
        fontWeight: 400,
        fontSize: 10,
        lineHeight: 12
      },
      icon:
        "path://M0 6C0 4.89543 0.895431 4 2 4H6C7.10457 4 8 4.89543 8 6C8 7.10457 7.10457 8 6 8H2C0.895431 8 0 7.10457 0 6Z",
      itemWidth: 8,
      itemHeight: 4
    }
  end

  def cache_chart_unit("charge"), do: :currency
  def cache_chart_unit("egress"), do: :bytes
  def cache_chart_unit("requests"), do: :count

  @doc """
  Every date a usage pricing chart draws, spend and projection alike, from
  the first day of the billing period, so the axis starts where the runner
  chart's does even when nothing ran on the period's first days.
  """
  def usage_chart_dates(%{days: days, projected_days: projected_days} = usage) do
    dates = (days ++ projected_days) |> Enum.map(& &1.date) |> Enum.uniq() |> Enum.sort(Date)

    case {Map.get(usage, :period_start), dates} do
      {%Date{} = period_start, [_ | _]} -> period_start |> Date.range(List.last(dates)) |> Enum.to_list()
      _ -> dates
    end
  end

  @doc """
  The cache usage card's chart for the selected view, followed by the
  projection for the days the period has not reached yet. The charge is split
  by meter, and egress and requests by cache.
  """
  def cache_chart_series(%{charge_days: charge_days} = cache, "charge") do
    dates = usage_chart_dates(cache)

    [
      bar_series(
        dgettext("dashboard_usage", "Egress"),
        "primary",
        dates,
        Enum.filter(charge_days, &(&1.meter == :egress)),
        :dollars
      ),
      bar_series(
        dgettext("dashboard_usage", "Requests"),
        "secondary",
        dates,
        Enum.filter(charge_days, &(&1.meter == :requests)),
        :dollars
      )
    ] ++ projected_series(cache.projected_days, dates, :dollars)
  end

  def cache_chart_series(%{days: days} = cache, view) do
    field = if view == "egress", do: :bytes, else: :requests
    dates = usage_chart_dates(cache)

    project_series(days, dates, field) ++ projected_series(cache.projected_days, dates, field)
  end

  @doc """
  The daily value of billable passing test cases by project, followed by the
  projection for the days the period has not reached yet.
  """
  def tests_chart_series(%{days: days, projected_days: projected_days} = tests) do
    dates = usage_chart_dates(tests)

    project_series(days, dates, :dollars) ++ projected_series(projected_days, dates, :dollars)
  end

  defp project_series(days, dates, field) do
    days
    |> Enum.group_by(& &1.project)
    |> Enum.sort_by(fn {_project, rows} -> -Enum.sum(Enum.map(rows, &Map.fetch!(&1, field))) end)
    |> Enum.with_index()
    |> Enum.map(fn {{project, rows}, index} ->
      bar_series(
        project_label(project),
        Enum.at(@repository_colors, rem(index, length(@repository_colors))),
        dates,
        rows,
        field
      )
    end)
  end

  defp projected_series([], _dates, _field), do: []

  defp projected_series(projected_days, dates, field),
    do: [bar_series(dgettext("dashboard_usage", "Projected"), "lines", dates, projected_days, field)]

  defp bar_series(name, color, dates, rows, field) do
    %{
      color: "var:noora-chart-#{color}",
      data: bar_series_data(dates, rows, field),
      name: name,
      type: "bar",
      stack: "spend"
    }
  end

  defp bar_series_data(dates, rows, field) do
    per_day =
      rows
      |> Enum.group_by(& &1.date, &Map.fetch!(&1, field))
      |> Map.new(fn {date, values} -> {date, Enum.sum(values)} end)

    Enum.map(dates, fn date -> [date, chart_value(Map.get(per_day, date, 0), field)] end)
  end

  defp chart_value(value, field) when field in [:dollars, :ios, :android], do: Float.round(value / 1, 2)
  defp chart_value(value, _field), do: round(value)

  @doc """
  The average bytes each repository's cache volumes held each day, followed
  by the days the period has not reached at what is saved now.
  """
  def storage_chart_series(%{days: days, projected_days: projected_days} = storage) do
    dates = usage_chart_dates(storage)

    days
    |> Enum.group_by(& &1.repository)
    |> Enum.sort_by(fn {_repository, rows} -> -Enum.sum(Enum.map(rows, & &1.bytes)) end)
    |> Enum.with_index()
    |> Enum.map(fn {{repository, rows}, index} ->
      bar_series(
        repository_label(repository),
        Enum.at(@repository_colors, rem(index, length(@repository_colors))),
        dates,
        rows,
        :bytes
      )
    end)
    |> Kernel.++(projected_series(projected_days, dates, :bytes))
  end

  def storage_used?(%{byte_months: byte_months, stored_bytes: stored_bytes}), do: byte_months > 0 or stored_bytes > 0
  def storage_used?(_storage), do: false

  def storage_rate_label, do: "$0.10 " <> dgettext("dashboard_usage", "per GB-month")

  def gigabyte_months_label(byte_months),
    do:
      dgettext("dashboard_usage", "%{count} GB-months",
        count: CldrHelpers.format_number(byte_months / 1_000_000_000, fractional_digits: 1)
      )

  def storage_pace_label(%{projected: nil}), do: nil

  def storage_pace_label(%{projected: projected}),
    do:
      dgettext("dashboard_usage", "At what is saved now, this period comes to about %{amount}.",
        amount: gigabyte_months_label(projected)
      )

  def vcpu_hours(value) when value < 10, do: CldrHelpers.format_number(value, fractional_digits: 1)
  def vcpu_hours(value), do: CldrHelpers.format_number(value)

  @doc """
  The daily value of the period's sandbox usage, CPU and memory, followed by the
  projection for the days the period has not reached yet.
  """
  def sandbox_chart_series(%{days: days, projected_days: projected_days} = sandboxes) do
    dates = usage_chart_dates(sandboxes)

    [bar_series(dgettext("dashboard_usage", "Sandboxes"), "primary", dates, days, :dollars)] ++
      projected_series(projected_days, dates, :dollars)
  end

  @doc """
  The daily value of the period's iOS simulators and Android emulators,
  followed by the projection for the days the period has not reached yet.
  """
  def simulator_chart_series(%{days: days, projected_days: projected_days} = simulators) do
    dates = usage_chart_dates(simulators)

    [
      bar_series(simulator_label(:ios), "primary", dates, days, :ios),
      bar_series(simulator_label(:android), "p50", dates, days, :android)
    ] ++ projected_series(projected_days, dates, :dollars)
  end

  def simulator_label(:ios), do: dgettext("dashboard_usage", "iOS simulators")
  def simulator_label(:android), do: dgettext("dashboard_usage", "Android emulators")

  def simulator_minute_rate_label,
    do:
      "$#{:erlang.float_to_binary(SandboxPricing.cents_per_simulator_minute() / 100, decimals: 2)} " <>
        dgettext("dashboard_usage", "per minute")

  @doc """
  The daily value of the period's remote execution time by project, followed by the
  projection for the days the period has not reached yet.
  """
  def remote_execution_chart_series(%{days: days, projected_days: projected_days} = usage) do
    dates = usage_chart_dates(usage)

    project_series(days, dates, :dollars) ++ projected_series(projected_days, dates, :dollars)
  end

  def execution_minutes(value) when value < 10, do: CldrHelpers.format_number(value, fractional_digits: 1)
  def execution_minutes(value), do: CldrHelpers.format_number(round(value))

  def vcpu_hour_rate_label,
    do:
      "$#{:erlang.float_to_binary(SandboxPricing.cents_per_vcpu_hour() / 100, decimals: 3)} " <>
        dgettext("dashboard_usage", "per vCPU-hour")

  def gib_hour_rate_label,
    do:
      "$#{:erlang.float_to_binary(SandboxPricing.cents_per_gib_hour() / 100, decimals: 3)} " <>
        dgettext("dashboard_usage", "per GiB-hour")

  @doc "The period's receipt row for one sandbox platform."
  def sandbox_row(%{platforms: platforms}, platform), do: Enum.find(platforms, &(&1.platform == platform))

  @doc "The sandbox platforms that ran in the period, macOS first."
  def sandbox_rows(%{platforms: platforms}), do: Enum.filter(platforms, &(&1.gross.amount > 0))

  def sandbox_rate_label(:macos),
    do:
      "$#{:erlang.float_to_binary(SandboxPricing.cents_per_macos_minute() / 100, decimals: 2)} " <>
        dgettext("dashboard_usage", "per minute, any shape")

  def sandbox_rate_label(:linux), do: vcpu_hour_rate_label()

  def sandbox_pace_label(%{platform: :macos} = row), do: pace_label(row)

  def sandbox_pace_label(%{projected_vcpu_hours: nil, previous_vcpu_hours: previous}) when previous > 0,
    do: dgettext("dashboard_usage", "Last period came to %{count} vCPU-hours.", count: vcpu_hours(previous))

  def sandbox_pace_label(%{projected_vcpu_hours: nil}), do: nil

  def sandbox_pace_label(%{projected_vcpu_hours: projected, previous_vcpu_hours: previous}) do
    pace =
      dgettext("dashboard_usage", "On track for about %{count} vCPU-hours this period.",
        count: CldrHelpers.format_number(projected)
      )

    if previous > 0,
      do: pace <> " " <> dgettext("dashboard_usage", "Last period came to %{count}.", count: vcpu_hours(previous)),
      else: pace
  end

  def runner_usage?(%{minutes: minutes, by_repository: by_repository}), do: minutes > 0 or by_repository != []

  def cache_used?(%{egress: egress, requests: requests}), do: egress.quantity > 0 or requests.quantity > 0

  def tests_used?(tests), do: tests.passed + not_billed_test_cases(tests) > 0

  attr :title, :string, required: true
  attr :get_started_href, :string, required: true
  attr :rest, :global

  def usage_empty_state(assigns) do
    ~H"""
    <.empty_card_section
      title={@title}
      get_started_href={@get_started_href}
      data-chart-frame="standard"
      {@rest}
    >
      <:image>
        <img
          src={~p"/images/empty_bar_chart_light.png"}
          data-theme="light"
          loading="lazy"
          decoding="async"
        />
        <img
          src={~p"/images/empty_bar_chart_dark.png"}
          data-theme="dark"
          loading="lazy"
          decoding="async"
        />
      </:image>
    </.empty_card_section>
    """
  end

  def egress_rate_label, do: "$0.10 " <> dgettext("dashboard_usage", "per GB")

  def request_rate_label,
    do: "$0.01 " <> dgettext("dashboard_usage", "per %{count}", count: CldrHelpers.format_number(1_000))

  def passing_test_case_rate_label, do: "$2 " <> dgettext("dashboard_usage", "per million")

  def project_label(nil), do: dgettext("dashboard_usage", "Unknown project")
  def project_label(project), do: project

  def usage_charge_description(%{billed: nil}),
    do: dgettext("dashboard_usage", "What this period comes to. There is no subscription to bill it to.")

  def usage_charge_description(_section), do: dgettext("dashboard_usage", "What you'll owe for this period")

  def usage_total_label(%{billed: nil}), do: dgettext("dashboard_usage", "Estimated for this period")
  def usage_total_label(_section), do: dgettext("dashboard_usage", "Billed this period")

  def not_billed_test_cases(%{failed: failed, skipped: skipped, on_runners: on_runners}),
    do: failed + skipped + on_runners

  def egress_pace_label(%{projected: nil}), do: nil

  def egress_pace_label(%{projected: projected}),
    do: dgettext("dashboard_usage", "On track for about %{size} this period.", size: format_bytes(projected))

  def requests_pace_label(%{projected: nil}), do: nil

  def requests_pace_label(%{projected: projected}),
    do:
      dgettext("dashboard_usage", "On track for about %{count} requests this period.",
        count: CldrHelpers.format_number(projected)
      )

  def tests_pace_label(%{projected: nil}), do: nil

  def tests_pace_label(%{projected: projected}),
    do:
      dgettext("dashboard_usage", "On track for about %{count} passing test cases this period.",
        count: CldrHelpers.format_number(projected)
      )

  def format_bytes(value), do: ByteFormatter.format_bytes(value || 0)
end
