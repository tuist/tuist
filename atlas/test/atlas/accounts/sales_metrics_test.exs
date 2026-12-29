defmodule Atlas.Accounts.SalesMetricsTest do
  use ExUnit.Case, async: true

  alias Atlas.Accounts.SalesMetrics

  @start ~D[2026-01-01]

  test "clips stage visits, preserves regressions and same-day transitions, and ages the last real entry" do
    report =
      report(
        [
          [
            event(4, "stage", "discovery"),
            event(-9, "stage", "discovery"),
            event(2, "stage", "qualified"),
            event(4, "stage", "selected"),
            event(5, "stage", "selected"),
            event(7, "stage", "lost")
          ]
        ],
        10,
        6
      )

    assert report.through == "2026-01-07"
    assert report.stage_days == %{"discovery" => 2, "qualified" => 2, "selected" => 3}
    assert report.qualified_age_days == %{count: 1, mean: 4.0, missing: 0, median: 4.0, p90: 4}
    assert %{count: 2, median: 5.5, p90: 11} = report.completed_days_by_stage["discovery"]
    assert report.open_age_days_by_stage["selected"].median == 2
    refute Map.has_key?(report.completed_days_by_stage, "selected")
    assert [%{stage: "selected", stage_age_days: 2, outcome: nil} = row] = report.deals
    assert Enum.map(row.transitions, & &1.to) == ~w(qualified discovery selected)
    assert %{from: "discovery", to: "selected", count: 1} in report.transitions
    assert report.win_rate == nil
  end

  test "counts concurrent work and blockers once even with triple overlap and unmatched ends" do
    a = %{"party" => "buyer", "milestone" => "approval"}
    b = %{a | "party" => "seller"}
    c = %{a | "milestone" => "review"}

    report =
      report([
        [
          event(-2, "start", "poc"),
          event(1, "start", "legal"),
          event(1, "start", "legal"),
          event(2, "start", "security"),
          event(3, "finish", "legal"),
          event(4, "finish", "poc"),
          event(-1, "blocked", "legal", a),
          event(1, "blocked", "legal", b),
          event(2, "blocked", "legal", c),
          event(3, "unblocked", "legal", a),
          event(4, "unblocked", "legal", b),
          event(4, "unblocked", "security", c),
          event(6, "stage", "won"),
          event(7, "finish", "security")
        ]
      ])

    assert report.workstream_days == %{"poc" => 4, "legal" => 2, "security" => 4}
    assert report.overlap_days == 3
    assert report.blocked_days == 6
    assert report.blocked_days_by_party == %{"buyer" => 6, "seller" => 3}
    assert report.blocked_overlap_days == 3
    assert report.coverage.unmatched_ends == 1
    assert report.poc_90d.entrants == 0
    assert Jason.encode!(report)
  end

  test "observes day 90 beyond the window, excludes day 91, immature entrants and repeat starts" do
    report =
      report(
        [
          [event(0, "stage", "qualified"), event(0, "start", "poc"), event(90, "stage", "won")],
          [event(0, "start", "poc"), event(1, "finish", "poc"), event(2, "start", "poc"), event(91, "stage", "won")],
          [event(2, "stage", "qualified"), event(2, "stage", "won"), event(2, "start", "poc")],
          [event(-2, "stage", "qualified"), event(0, "stage", "discovery"), event(1, "stage", "qualified")],
          [event(1, "booking", "signed"), event(2, "start", "poc")]
        ],
        2,
        91
      )

    assert report.qualification_90d == %{entrants: 2, mature: 1, immature: 1, converted: 1, rate: 1.0}
    assert report.poc_90d == %{entrants: 2, mature: 2, immature: 0, converted: 1, rate: 0.5}
    assert report.won == 1
    assert report.sales_cycle_days.mean == 0.0
    assert hd(report.deals).stage == "qualified"
  end

  test "counts decisions, not accounts, bookings, open deals, or later terminal assertions" do
    report =
      report([
        [event(-5, "stage", "qualified"), event(0, "stage", "won"), event(1, "stage", "lost")],
        [event(10, "stage", "won")],
        [event(5, "stage", "lost")],
        [event(-1, "stage", "won")],
        [event(2, "stage", "evaluating")],
        [event(3, "booking", "signed")]
      ])

    assert {report.won, report.lost, report.win_rate} == {2, 1, 2 / 3}
    assert report.sales_cycle_days == %{count: 1, missing: 1, mean: 5.0, median: 5.0, p90: 5}
    assert report.coverage.wins_without_booking == 2
    assert report.stage_days == %{"evaluating" => 9}
  end

  test "keeps decimal amounts by currency and deduplicates only identified retries per deal" do
    signed = event(0, "booking", "signed", %{"currency" => "usd", "amount" => "0.10", "event_id" => "b"})
    eur = event(10, "booking", "signed", %{"currency" => "EUR", "amount" => "0.25"})

    report =
      report([
        [signed, signed, eur, eur, event(1, "booking", "signed", %{"currency" => "EUR", "amount" => "NaN"})],
        [signed, event(2, "booking", "signed", %{"amount" => "12"}), event(11, "booking", "signed")]
      ])

    assert report.booked_by_currency == %{"USD" => "0.20", "EUR" => "0.50"}
    assert report.coverage.incomplete_bookings == 2
    assert report.win_rate == nil
  end

  test "compares wins against the original forecast and never backfills missing fields" do
    initial =
      event(-1, "forecast", "pipeline", %{"currency" => "EUR", "amount" => "120", "expected_close" => "2026-01-03"})

    revised = event(1, "forecast", "commit", %{"currency" => "USD", "amount" => "95", "expected_close" => "2026-01-06"})

    report =
      report([
        [initial, revised, event(7, "stage", "won")],
        [event(2, "stage", "won"), event(3, "forecast", "commit")],
        [event(0, "stage", "qualified"), initial, revised],
        [event(0, "stage", "qualified"), initial, event(5, "forecast", "best_case")],
        [event(0, "stage", "qualified")]
      ])

    assert hd(report.deals).forecast_push_days == 3
    assert report.forecast_slippage_days == %{count: 1, missing: 1, mean: 5.0, median: 5.0, p90: 5}
    assert report.forecast_overdue_days == %{count: 1, missing: 2, mean: 5.0, median: 5.0, p90: 5}
    assert report.open_forecast_by_currency == %{"USD" => "95"}
    assert report.coverage.missing_open_forecast == 1
    assert report.coverage.missing_open_expected_close == 2
    assert report.coverage.missing_open_amount == 2
  end

  test "uses qualification-day values and qualified decisions in the same currency, not source counts" do
    usd = %{"source_id" => "shared", "currency" => "USD", "amount" => "120"}
    eur = %{usd | "currency" => "EUR"}
    qualified = event(0, "stage", "qualified", %{"source_id" => "shared"})
    forecast = event(-1, "forecast", "pipeline", usd)
    signed = event(4, "booking", "signed", usd)

    report =
      report([
        [forecast, qualified, event(4, "stage", "won"), signed, signed],
        [qualified, event(8, "stage", "won"), event(8, "booking", "signed", usd)],
        [forecast, qualified, event(7, "stage", "lost")],
        [forecast, qualified, event(1, "forecast", "commit", %{usd | "amount" => "900"})],
        [event(-2, "stage", "qualified"), forecast],
        [event(0, "stage", "qualified", eur)],
        [event(0, "stage", "won"), signed]
      ])

    assert report.pipeline_created == 5
    assert report.pipeline_created_by_currency == %{"USD" => "360", "EUR" => "120"}
    assert report.coverage.missing_pipeline_created_amount == 1
    assert report.acv_by_currency == %{"USD" => "180"}
    assert report.estimated_daily_velocity_by_currency == %{"USD" => "40"}
  end

  test "does not estimate velocity from zero-day cycles or incomplete bookings" do
    usd = %{"currency" => "USD", "amount" => "100"}
    qualified = event(0, "stage", "qualified", usd)
    won = event(0, "stage", "won")
    signed = event(0, "booking", "signed", usd)
    result = report([[qualified], [qualified, won, signed], [qualified, won, signed, event(0, "booking", "signed")]])
    assert result.acv_by_currency == %{"USD" => "100"}
    assert result.estimated_daily_velocity_by_currency == %{}
    assert result.coverage.missing_qualified_decision_currency == 1
  end

  test "distinguishes absent history from same-day observations" do
    report = report([[], [event(0, "finish", "legal"), event(0, "blocked", "legal"), event(0, "unblocked", "legal")]])
    assert [%{blocked_days: nil}, %{blocked_days: 0}] = report.deals
    assert report.overlap_days == nil
    assert report.qualification_90d.rate == nil
    assert %{median: nil, p90: nil} = report.sales_cycle_days
    assert report.coverage.missing_stage == 2
    assert report.coverage.missing_block_history == 1
    assert report([]).blocked_days == nil
  end

  defp report(histories, until_day \\ 10, known_day \\ 100) do
    deals =
      Enum.with_index(histories, fn events, id ->
        %{"id" => id, "account_id" => 1, "kind" => "new_business", "product" => "cache", "events" => events}
      end)

    SalesMetrics.report(deals, @start, Date.add(@start, until_day), Date.add(@start, known_day))
  end

  defp event(offset, type, value, attrs \\ %{}) do
    Map.merge(attrs, %{"date" => Date.to_iso8601(Date.add(@start, offset)), "type" => type, "value" => value})
  end
end
