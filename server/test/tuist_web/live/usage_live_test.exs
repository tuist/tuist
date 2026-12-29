defmodule TuistWeb.UsageLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Billing.UsagePricing
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.IngestRepo
  alias Tuist.Kura.UsageEvent
  alias Tuist.RemoteExecution.UsageEvent, as: RemoteExecutionUsageEvent
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.CacheVolumes.SavedSize
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.Prepaid
  alias Tuist.Runners.Trials
  alias Tuist.Sandboxes.Pricing, as: SandboxPricing
  alias Tuist.Sandboxes.SandboxEvent
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.UsageLive

  @render_async_timeout 5_000

  setup :set_mimic_from_context

  setup do
    # Keeps the page off the network: the balance comes from Stripe and
    # the period from the subscription, neither of which a render test
    # should depend on.
    stub(Prepaid, :balance, fn _account -> nil end)
    stub(Tuist.Billing, :current_billing_period, fn _account -> nil end)
    :ok
  end

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "usage-org-#{System.unique_integer([:positive])}",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, account: account}
  end

  defp trial_breakdown do
    %{
      period_start: ~D[2026-08-24],
      period_end: ~D[2026-09-24],
      usage_through: ~D[2026-08-25],
      minutes: 1_000,
      free_minutes: %{macos: 100, linux: 2_500},
      gross: Money.new(7_500, :USD),
      trial_covered: Money.new(7_500, :USD),
      billed: Money.new(0, :USD),
      days: [],
      by_repository: [],
      projected_days: [],
      platforms: [
        %{
          id: "macos",
          platform: :macos,
          minutes: 1_000,
          projected_minutes: 1_000,
          # Nothing is billable while the trial runs, so the allowance
          # has no line of its own.
          included_minutes: nil,
          previous_minutes: 0,
          gross: Money.new(7_500, :USD),
          trial_covered: Money.new(7_500, :USD),
          billed: Money.new(0, :USD)
        }
      ]
    }
  end

  defp stub_sandbox_billed(cents) do
    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> true end)

    stub(SandboxPricing, :period_breakdown, fn _account, _period ->
      sandboxes = %{
        period_start: ~D[2026-08-24],
        period_end: ~D[2026-09-24],
        used?: false,
        platforms: [%{platform: :macos, minutes: 80, gross: Money.new(cents, :USD), billed: Money.new(cents, :USD)}],
        gross: Money.new(cents, :USD),
        billed: Money.new(cents, :USD),
        days: [],
        projected_days: []
      }

      simulators = %{sandboxes | platforms: [], gross: Money.new(0, :USD), billed: Money.new(0, :USD)}
      Map.merge(sandboxes, %{sandboxes: sandboxes, simulators: simulators})
    end)
  end

  defp billed_breakdown do
    %{
      period_start: ~D[2026-08-24],
      period_end: ~D[2026-09-24],
      usage_through: ~D[2026-08-25],
      minutes: 1_000,
      free_minutes: %{macos: 100, linux: 2_500},
      gross: Money.new(7_500, :USD),
      trial_covered: Money.new(0, :USD),
      billed: Money.new(6_750, :USD),
      days: [],
      by_repository: [],
      projected_days: [],
      platforms: [
        %{
          id: "macos",
          platform: :macos,
          minutes: 1_000,
          projected_minutes: 1_000,
          included_minutes: 100,
          previous_minutes: 0,
          gross: Money.new(7_500, :USD),
          trial_covered: Money.new(0, :USD),
          billed: Money.new(6_750, :USD)
        }
      ]
    }
  end

  defp previous_period_path(account) do
    now = DateTime.utc_now()
    previous = Timex.shift(%{now | day: 1, hour: 0, minute: 0, second: 0, microsecond: {0, 6}}, months: -1)

    "/#{account.name}/usage?period=#{Date.to_iso8601(DateTime.to_date(previous))}"
  end

  defp insert_event(attrs) do
    base = %{
      event_id: "evt-#{System.unique_integer([:positive])}",
      project_id: 0,
      node_id: "kura-test",
      region: "us-east-1",
      traffic_plane: "public",
      direction: "egress",
      operation: "download",
      protocol: "http",
      artifact_kind: "xcframework",
      bytes: 0,
      request_count: 0,
      window_start: NaiveDateTime.utc_now(:second),
      window_seconds: 3_600,
      inserted_at: NaiveDateTime.utc_now(:second)
    }

    IngestRepo.insert_all(UsageEvent, [Map.merge(base, attrs)])
  end

  defp usage_pricing_breakdown(billed?) do
    cache_charge = Money.new(450, :USD)
    tests_charge = Money.new(200, :USD)

    %{
      period_start: ~D[2026-08-01],
      period_end: ~D[2026-09-01],
      usage_through: ~D[2026-08-21],
      cache: %{
        egress: %{
          quantity: 140_000_000_000,
          runner_quantity: 60_000_000_000,
          metered: 110_000_000_000,
          included: 100_000_000_000,
          billable: 10_000_000_000,
          gross: Money.new(4_900, :USD),
          runner_credit: Money.new(1_050, :USD),
          included_credit: Money.new(3_500, :USD),
          charge: Money.new(350, :USD),
          projected: 210_000_000_000
        },
        requests: %{
          quantity: 1_300_000,
          runner_quantity: 400_000,
          metered: 1_100_000,
          included: 1_000_000,
          billable: 100_000,
          gross: Money.new(1_300, :USD),
          runner_credit: Money.new(200, :USD),
          included_credit: Money.new(1_000, :USD),
          charge: Money.new(100, :USD),
          projected: nil
        },
        gross: Money.new(6_200, :USD),
        charge: cache_charge,
        billed: if(billed?, do: cache_charge),
        days: [%{date: ~D[2026-08-20], project: "ios", bytes: 4_000_000_000, requests: 50_000}],
        charge_days: [
          %{date: ~D[2026-08-20], meter: :egress, dollars: 1.4},
          %{date: ~D[2026-08-20], meter: :requests, dollars: 0.5}
        ],
        projected_days: [%{date: ~D[2026-08-22], bytes: 4_000_000_000, requests: 50_000, dollars: 1.9}]
      },
      tests: %{
        passed: 6_000_000,
        failed: 20_000,
        skipped: 3_000,
        on_runners: 4_000_000,
        included: 5_000_000,
        billable: 1_000_000,
        projected: nil,
        gross: Money.new(1_200, :USD),
        included_credit: Money.new(1_000, :USD),
        charge: tests_charge,
        billed: if(billed?, do: tests_charge),
        days: [%{date: ~D[2026-08-20], project: "ios", dollars: 0.4}],
        projected_days: []
      }
    }
  end

  describe "remote execution usage" do
    test "prices execution time at the Linux rate of each VM size, independently of CI runners", %{
      conn: conn,
      account: account
    } do
      project = ProjectsFixtures.project_fixture(account: account, build_system: :bazel)
      once_project = ProjectsFixtures.project_fixture(account: account, build_system: :once)
      other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
      stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _account -> true end)
      stub(Environment, :runners_available?, fn -> false end)
      stub(DateTime, :utc_now, fn -> ~U[2026-01-17 12:00:00.000000Z] end)

      event = fn account_id, vcpus, memory_mb, minutes, at ->
        %{
          id: UUIDv7.generate(),
          account_id: account_id,
          project_id: project.id,
          sandbox_id: UUIDv7.generate(),
          mode: "scheduled",
          vcpus: vcpus,
          memory_mb: memory_mb,
          duration_ms: minutes * 60_000,
          inserted_at: at
        }
      end

      IngestRepo.insert_all(RemoteExecutionUsageEvent, [
        # 30 minutes on 2 vCPU / 4 GB at $0.002 and 10 on 8 vCPU / 16 GB at $0.008.
        event.(account.id, 2, 4096, 20, ~N[2026-01-16 10:00:00.000000]),
        event.(account.id, 2, 4096, 10, ~N[2026-01-17 09:00:00.000000]),
        Map.put(event.(account.id, 8, 16_384, 10, ~N[2026-01-17 09:30:00.000000]), :project_id, once_project.id),
        # The previous period and another account count for nothing here.
        event.(account.id, 2, 4096, 500, ~N[2025-12-31 23:00:00.000000]),
        event.(other_account.id, 8, 16_384, 500, ~N[2026-01-17 09:00:00.000000])
      ])

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-re-execution-minutes", "40")
      assert has_element?(lv, "#widget-re-execution-minutes", "3 actions")
      assert has_element?(lv, "#widget-re-gross", "0.14")
      assert has_element?(lv, "#widget-re-billed", "0.00")
      receipt = ~s([data-kind="remote-execution"])
      assert has_element?(lv, receipt, "30 minutes on 2 vCPU / 4 GB")
      assert has_element?(lv, receipt, "0.06")
      assert has_element?(lv, receipt, "10 minutes on 8 vCPU / 16 GB")
      assert has_element?(lv, receipt, "0.08")
      refute has_element?(lv, ~s(#{receipt} [data-kind="credit"]))
      refute has_element?(lv, "[data-part=remote-execution-usage-card] a[href='/pricing#compute']")
      refute has_element?(lv, "[data-part=remote-execution-usage-card]", "early access")

      assert has_element?(
               lv,
               "[data-part=remote-execution-usage-card]",
               "Minutes include input fetch, execution, and output upload"
             )

      assert has_element?(lv, receipt, "On track for about 75 minutes this period.")
      assert has_element?(lv, "#remote-execution-spend-chart")

      chart =
        lv
        |> element("#remote-execution-spend-chart [data-part=data]")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> JSON.decode!()

      refute chart["legend"]["show"] == false
      assert chart["legend"]["top"] == "bottom"
      assert [once_series, bazel_series, projected] = chart["series"]
      assert once_series["name"] == once_project.name
      assert bazel_series["name"] == project.name
      assert projected["name"] == "Projected"
      # The axis starts on the period's first day, as the runner chart's does,
      # not on the first day anything ran.
      assert [["2026-01-01", +0.0] | _] = bazel_series["data"]

      assert Enum.filter(once_series["data"], &(hd(&1) in ["2026-01-16", "2026-01-17"])) ==
               [["2026-01-16", 0.0], ["2026-01-17", 0.08]]

      assert Enum.filter(bazel_series["data"], &(hd(&1) in ["2026-01-16", "2026-01-17"])) ==
               [["2026-01-16", 0.04], ["2026-01-17", 0.02]]

      assert once_series["stack"] == bazel_series["stack"]
      refute once_series["color"] == bazel_series["color"]
      refute has_element?(lv, "[data-part=runner-usage-card]")
    end

    test "shows an empty state when no actions ran", %{conn: conn, account: account} do
      ProjectsFixtures.project_fixture(account: account, build_system: :once)
      stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _account -> true end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "[data-part=remote-execution-usage-empty]")
      assert has_element?(lv, "#widget-re-gross", "0.00")
    end

    test "does not advertise enabled RE to accounts without access", %{conn: conn, account: account} do
      ProjectsFixtures.project_fixture(account: account, build_system: :once)
      stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _account -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      refute has_element?(lv, "[data-part=remote-execution-usage-card]")
      assert has_element?(lv, "[data-part=runner-usage-card]")
    end

    for build_system <- [:bazel, :once] do
      @build_system build_system
      test "shows #{@build_system} remote execution below runner usage", %{conn: conn, account: account} do
        ProjectsFixtures.project_fixture(account: account, build_system: @build_system)
        stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _account -> true end)

        {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

        assert has_element?(lv, "[data-part=runner-usage-card] + [data-part=remote-execution-usage-card]")
      end
    end

    test "hides RE without an eligible project in the selected account", %{conn: conn, account: account} do
      ProjectsFixtures.project_fixture(build_system: :bazel)
      stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _account -> true end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      refute has_element?(lv, "[data-part=remote-execution-usage-card]")

      ProjectsFixtures.project_fixture(account: account, build_system: :xcode)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      refute has_element?(lv, "[data-part=remote-execution-usage-card]")
    end
  end

  describe "cache and test insights usage" do
    test "walks cache and test usage down to an estimate for an account with no subscription", %{
      conn: conn,
      account: account
    } do
      stub(UsagePricing, :period_breakdown, fn _account, _period -> usage_pricing_breakdown(false) end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-cache-egress", "140.0 GB")
      assert has_element?(lv, "#widget-cache-charge", "Usage")
      assert has_element?(lv, "#widget-cache-charge", "4.50")

      usage = "[data-part='cache-usage-card'] [data-kind='cache-usage']"
      assert has_element?(lv, usage, "Egress")
      assert has_element?(lv, usage, "3.50")
      assert has_element?(lv, usage, "1.00")
      assert has_element?(lv, usage, "Estimated for this period")
      refute has_element?(lv, usage, "Tuist Runners discount")
      refute has_element?(lv, "[data-part='cache-usage-card']", "Billed this period")

      lv |> element(~s|[phx-value-widget="egress"]|) |> render_click()

      egress = "[data-part='cache-usage-card'] [data-kind='egress']"
      refute has_element?(lv, egress, "Module cache")
      assert has_element?(lv, egress, "140.0 GB of egress")
      assert has_element?(lv, egress, "Tuist Runners discount")
      assert has_element?(lv, egress, "−10.50")
      assert has_element?(lv, egress, "100.0 GB included")
      assert has_element?(lv, egress, "Estimated for this period")
      assert has_element?(lv, egress, "On track for about 210.0 GB this period.")

      assert has_element?(lv, "#widget-passing-test-cases", "6M")
      refute has_element?(lv, "#widget-not-billed-test-cases")
      assert has_element?(lv, "[data-kind='not-billed-test-cases']", "20K failed")
      assert has_element?(lv, "[data-kind='not-billed-test-cases']", "3,000 skipped")
      assert has_element?(lv, "[data-kind='not-billed-test-cases']", "4M run on Tuist Runners")
      assert has_element?(lv, "[data-kind='passing-test-cases']", "5M included")
      refute has_element?(lv, "[data-part='test-insights-usage-card']", "Billed this period")
    end

    test "shows an empty state for a feature the account has not used", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "[data-part='runner-usage-empty']", "No runner usage in this period")
      assert has_element?(lv, "[data-part='cache-usage-empty']", "No cache usage in this period")
      assert has_element?(lv, "[data-part='test-insights-usage-empty']", "No test runs in this period")
      refute has_element?(lv, "[data-kind='egress']")
      refute has_element?(lv, "[data-kind='passing-test-cases']")
      assert has_element?(lv, "#widget-cache-egress", "0 B")
    end

    test "switches the cache chart between the charge, egress, and requests", %{conn: conn, account: account} do
      stub(UsagePricing, :period_breakdown, fn _account, _period -> usage_pricing_breakdown(false) end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, ~s|[phx-value-widget="charge"][data-selected]|)
      assert has_element?(lv, "[data-kind='cache-usage']")
      refute has_element?(lv, "[data-kind='egress']")
      refute has_element?(lv, "[data-kind='requests']")
      assert render(lv) =~ "fn:formatCurrency"

      lv |> element(~s|[phx-value-widget="egress"]|) |> render_click()

      assert has_element?(lv, ~s|[phx-value-widget="egress"][data-selected]|)
      refute has_element?(lv, ~s|[phx-value-widget="charge"][data-selected]|)
      assert has_element?(lv, "[data-kind='egress']")
      refute has_element?(lv, "[data-kind='cache-usage']")
      refute has_element?(lv, "[data-kind='requests']")
      assert render(lv) =~ "fn:formatBytes"

      lv |> element(~s|[phx-value-widget="requests"]|) |> render_click()

      assert has_element?(lv, "[data-kind='requests']", "1.3M requests")
      refute has_element?(lv, "[data-kind='egress']")
    end

    test "shows what is billed for an account with a subscription", %{conn: conn, account: account} do
      stub(UsagePricing, :period_breakdown, fn _account, _period -> usage_pricing_breakdown(true) end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-tests-charge", "Usage")
      assert has_element?(lv, "#widget-tests-charge", "2.00")
      assert has_element?(lv, "[data-kind='cache-usage']", "Billed this period")
      assert has_element?(lv, "[data-kind='passing-test-cases']", "Billed this period")
    end

    test "reads the period's cache egress", %{conn: conn, account: account} do
      insert_event(%{
        account_id: account.id,
        artifact_kind: "module",
        bytes: 2_000_000_000,
        request_count: 12,
        window_start: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -60)
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-cache-egress", "2.0 GB")
      assert has_element?(lv, "#widget-cache-requests", "12")

      lv |> element(~s|[phx-value-widget="egress"]|) |> render_click()

      assert has_element?(lv, "[data-kind='egress']", "2.0 GB of egress")
    end
  end

  describe "runner usage on a trial" do
    test "is shown even though nothing is billed", %{conn: conn, account: account} do
      # A trial account is metered and reported like any other, and the
      # page is where it looks to see what it has used. Hiding the
      # section until the first minute lands leaves it with nothing to
      # look at during the trial the section exists to support.
      stub(Trials, :on_trial?, fn _account -> true end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      assert has_element?(lv, "[data-part='runner-usage-card']")
    end

    test "shows what the trial covered rather than a receipt that does not add up", %{conn: conn, account: account} do
      # Without this the receipt reads "1,000 minutes run, 75.00$" and
      # then "Billed 0.00$", with nothing saying where the money went.

      stub(Allowance, :period_breakdown, fn _account -> trial_breakdown() end)
      stub(Allowance, :period_breakdown, fn _account, _period -> trial_breakdown() end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      html = render(lv)

      assert html =~ "Covered by your trial"
      # The full value in, the same value out, nothing left to pay.
      assert html =~ "75.00"
      assert html =~ "−75.00"
    end

    test "shows a Linux receipt billed past its own free minutes", %{conn: conn, account: account} do
      # 2,590 minutes are 90 past the 2,500 free Linux ones: $6.22 of
      # usage, $6.00 of it included and 22 cents billed.

      breakdown = %{
        trial_breakdown()
        | platforms: [
            %{
              id: "linux",
              platform: :linux,
              minutes: 2_590,
              projected_minutes: 2_590,
              included_minutes: 2_500,
              previous_minutes: 0,
              gross: Money.new(622, :USD),
              trial_covered: Money.new(0, :USD),
              billed: Money.new(22, :USD)
            }
          ]
      }

      stub(Allowance, :period_breakdown, fn _account -> breakdown end)
      stub(Allowance, :period_breakdown, fn _account, _period -> breakdown end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      html = render(lv)

      assert html =~ "2,590 minutes run"
      assert html =~ "2,500 minutes included"
      assert html =~ "−6.00"
      assert html =~ "0.22"
      refute html =~ "Covered by your trial"
    end

    test "is hidden for an account with neither runners nor usage", %{conn: conn, account: account} do
      stub(Environment, :runners_available?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      refute has_element?(lv, "[data-part='runner-usage-card']")
    end
  end

  describe "cache volume storage" do
    test "walks the period's GB-months down to what the allowance leaves", %{conn: conn, account: account} do
      volume =
        Repo.insert!(%Volume{
          account_id: account.id,
          repository_id: 1,
          repository: "org/app",
          key: "deps",
          architecture: "arm64",
          uid: 501
        })

      Repo.insert!(%SavedSize{
        volume_id: volume.id,
        size_bytes: 42_000_000_000,
        observed_at: DateTime.add(DateTime.utc_now(), -60, :day)
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-storage-stored", "42.0 GB")
      assert has_element?(lv, "[data-kind='storage']", "100.0 GB-months included")
      assert has_element?(lv, "[data-kind='storage']", "$0.10 per GB-month")
      assert has_element?(lv, "#storage-chart")
    end

    test "shows an empty state for an account that saved nothing", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "[data-part='storage-usage-empty']")
    end

    test "is hidden for an account with neither runners nor usage", %{conn: conn, account: account} do
      stub(Environment, :runners_available?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      refute has_element?(lv, "[data-part='storage-usage-card']")
    end
  end

  describe "runner usage with prepaid credit" do
    setup do
      stub(Allowance, :period_breakdown, fn _account -> billed_breakdown() end)
      stub(Allowance, :period_breakdown, fn _account, _period -> billed_breakdown() end)
      :ok
    end

    test "shows what is left to pay once the credit is drawn down", %{conn: conn, account: account} do
      # The widget read "what lands on your invoice" and gave the usage
      # charge, while the receipt an inch below said nothing was left to
      # pay. Both figures were on screen and they disagreed.
      stub(Prepaid, :balance, fn _account -> %{available: Money.new(22_500, :USD)} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-runner-billed", "0.00")
      refute has_element?(lv, "#widget-runner-billed", "67.50")
    end

    test "shows the shortfall when the balance does not cover the period", %{conn: conn, account: account} do
      # 67.50$ of usage against a 20.00$ balance.
      stub(Prepaid, :balance, fn _account -> %{available: Money.new(2_000, :USD)} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-runner-billed", "47.50")
    end

    test "spends what runners leave of the credit on sandbox usage", %{conn: conn, account: account} do
      # Sandboxes report on the runner meters, so a grant draws down on
      # them as well. The receipt used to net the balance against runner
      # charges alone and promised a credit for sandbox minutes it never
      # mentioned.
      stub_sandbox_billed(400)

      # 67.50$ of runner usage and 4.00$ of sandbox usage against 70.00$.
      stub(Prepaid, :balance, fn _account -> %{available: Money.new(7_000, :USD)} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-runner-billed", "0.00")
      assert has_element?(lv, "#widget-sandbox-billed", "1.50")
      assert has_element?(lv, "[data-kind='prepaid'] [data-kind=credit]", "70.00")
      assert has_element?(lv, "[data-kind='prepaid'] [data-kind=total]", "1.50")
    end

    test "shows the usage charge itself for an account with no credit", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      assert has_element?(lv, "#widget-runner-billed", "67.50")
    end
  end

  describe "runner usage after a trial ends mid-period" do
    test "credits the trial and the allowance separately", %{conn: conn, account: account} do
      # The allowance line was rendered as gross minus billed, which is
      # the trial's credit and the allowance's added together. A period
      # part-covered by a trial therefore subtracted the trial twice and
      # the receipt stopped adding up.

      breakdown = %{
        billed_breakdown()
        | trial_covered: Money.new(3_000, :USD),
          billed: Money.new(3_750, :USD),
          platforms: [
            %{
              id: "macos",
              platform: :macos,
              minutes: 1_000,
              projected_minutes: 1_000,
              included_minutes: 100,
              previous_minutes: 0,
              gross: Money.new(7_500, :USD),
              trial_covered: Money.new(3_000, :USD),
              billed: Money.new(3_750, :USD)
            }
          ]
      }

      stub(Allowance, :period_breakdown, fn _account -> breakdown end)
      stub(Allowance, :period_breakdown, fn _account, _period -> breakdown end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      html = render(lv)

      # 75.00$ run, 30.00$ of it covered by the trial, 7.50$ of the rest
      # covered by the allowance, 37.50$ billed.
      assert html =~ "−30.00"
      assert html =~ "−7.50"
      assert html =~ "37.50"
    end
  end

  describe "runner usage across billing periods" do
    setup do
      stub(Allowance, :period_breakdown, fn _account -> billed_breakdown() end)
      stub(Allowance, :period_breakdown, fn _account, _period -> billed_breakdown() end)
      :ok
    end

    test "does not put today's credit against a period that has closed", %{conn: conn, account: account} do
      # A balance is what the account holds now. The grants that covered a
      # closed period were drawn down when it was invoiced, so applying
      # today's balance to it reports an amount owed that has nothing to
      # do with the invoice that period actually produced.
      stub(Prepaid, :balance, fn _account -> %{available: Money.new(22_500, :USD)} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-runner-billed", "0.00")
      assert has_element?(lv, "[data-kind='prepaid']")

      render_patch(lv, previous_period_path(account))

      assert has_element?(lv, "#widget-runner-billed", "67.50")
      refute has_element?(lv, "[data-kind='prepaid']")
    end

    test "does not read the prepaid balance again when the period changes", %{conn: conn, account: account} do
      # `Prepaid.balance/2` does not cache a nil, so an account with no
      # credit pays a Stripe round trip for every read.
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      test_pid = self()

      stub(Prepaid, :balance, fn _account ->
        send(test_pid, :balance_read)
        nil
      end)

      render_patch(lv, previous_period_path(account))

      refute_received :balance_read
    end
  end

  describe "access" do
    test "renders the cache and test insights usage for an account with neither cache nor runner usage", %{
      conn: conn,
      account: account
    } do
      stub(Environment, :runners_available?, fn -> false end)

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/usage")

      assert html =~ "Usage"
      assert html =~ "Cache usage"
      assert html =~ "Test insights usage"
    end

    test "renders on a hosted deployment without a feature flag", %{conn: conn, account: account} do
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :tuist_hosted?, fn -> true end)

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/usage")

      assert html =~ "Usage"
      assert html =~ "Cache usage"
    end

    test "raises 404 when the user cannot read the account dashboard", %{conn: conn} do
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      user = AccountsFixtures.user_fixture()
      conn = log_in_user(conn, user)

      assert_raise TuistWeb.Errors.NotFoundError, fn ->
        live(conn, ~p"/#{organization.account.name}/usage")
      end
    end
  end

  describe "sandbox usage" do
    test "keeps the prepaid receipt when only sandboxes ran", %{conn: conn, account: account} do
      # The receipt sat beside the runner chart, which an account with no
      # runner usage does not get, so a credit paying for its sandboxes
      # was nowhere on the page.
      stub_sandbox_billed(400)
      stub(Prepaid, :balance, fn _account -> %{available: Money.new(1_000, :USD)} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "[data-part='runner-usage-empty']")
      assert has_element?(lv, "#widget-sandbox-billed", "0.00")
      assert has_element?(lv, "[data-kind='prepaid'] [data-kind=credit]", "4.00")
    end

    test "prices Macs by the minute and Linux sandboxes by CPU and memory", %{conn: conn, account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-01-17 12:00:00.000000Z] end)
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-01-10 00:00:00Z] end)

      event = fn sandbox_id, platform, {vcpus, memory_mb}, event, at ->
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          sandbox_id: sandbox_id,
          event: event,
          source: "amp",
          vcpus: vcpus,
          memory_mb: memory_mb,
          workspace_gb: 10,
          boot_source: "",
          duration_ms: 0,
          wait_ms: 0,
          guaranteed_cpu_milli: vcpus * 1000,
          error_message: "",
          node_name: "",
          template: "",
          platform: platform,
          repository: "",
          inserted_at: at
        }
      end

      mac = Ecto.UUID.generate()
      linux = Ecto.UUID.generate()

      SandboxEvent.Buffer.insert_all([
        # Two hours of a Mac before billing started, three after: 180 minutes
        # spend the 100 free ones and bill 80 at $0.05.
        event.(mac, "darwin", {8, 8192}, "started", ~N[2026-01-05 08:00:00.000000]),
        event.(mac, "darwin", {8, 8192}, "paused", ~N[2026-01-05 10:00:00.000000]),
        event.(mac, "darwin", {8, 8192}, "started", ~N[2026-01-12 08:00:00.000000]),
        event.(mac, "darwin", {8, 8192}, "paused", ~N[2026-01-12 11:00:00.000000]),
        # Two hours on 4 vCPUs and 8 GiB: 8 vCPU-hours ($0.38) and 16
        # GiB-hours ($0.10), well inside the free Linux minutes.
        event.(linux, "linux", {4, 8192}, "started", ~N[2026-01-17 08:00:00.000000]),
        event.(linux, "linux", {4, 8192}, "paused", ~N[2026-01-17 10:00:00.000000])
      ])

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "#widget-sandbox-macos-minutes", "300")
      assert has_element?(lv, "#widget-sandbox-gross", "15.48")
      assert has_element?(lv, "#widget-sandbox-billed", "4.00")
      assert has_element?(lv, "#sandbox-spend-chart")

      macos = ~s([data-kind="sandboxes-macos"])
      assert has_element?(lv, macos, "$0.05 per minute, any shape")
      assert has_element?(lv, "#{macos} [data-part=line]", "300 minutes run")
      assert has_element?(lv, "#{macos} [data-kind=credit]", "Covered during early access")
      assert has_element?(lv, "#{macos} [data-kind=credit]", "6.00")
      assert has_element?(lv, "#{macos} [data-kind=credit]", "Free runner minutes")
      assert has_element?(lv, "#{macos} [data-kind=credit]", "5.00")
      assert has_element?(lv, "#{macos} [data-kind=total]", "4.00")

      linux = ~s([data-kind="sandboxes-linux"])

      assert has_element?(
               lv,
               "#{linux} [data-kind=memory]",
               "16 GiB-hours of memory at $0.006 per GiB-hour"
             )

      assert has_element?(lv, "#{linux} [data-kind=memory]", "0.10")
      refute has_element?(lv, "#{linux} [data-kind=credit]", "Covered during early access")
      assert has_element?(lv, "#{linux} [data-kind=total]", "0.00")
    end

    test "is hidden while the account has no sandboxes", %{conn: conn, account: account} do
      stub(FeatureFlags, :sandboxes_enabled?, fn _account -> false end)
      stub(FeatureFlags, :cloud_simulators_enabled?, fn _account -> false end)

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/usage")

      refute html =~ "Sandbox usage"
      refute html =~ "Simulator usage"
    end

    test "shows simulators on their own card, not the sandboxes'", %{conn: conn, account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-01-17 12:00:00.000000Z] end)
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-01-01 00:00:00Z] end)
      stub(Environment, :simulators_billing_starts_at, fn -> ~U[2026-01-12 08:10:00Z] end)
      stub(FeatureFlags, :cloud_simulators_enabled?, fn _account -> true end)
      host = Ecto.UUID.generate()

      # A simulator Mac running one simulator for 30 minutes, 20 of them once
      # simulators are billed: $0.40, which the free macOS minutes cover. The
      # first 10 are not on the card, and the Mac's own hour bills nothing.
      SandboxEvent.Buffer.insert_all(
        for {event, at} <- [
              {"started", ~N[2026-01-12 08:00:00.000000]},
              {"simulator_started", ~N[2026-01-12 08:00:00.000000]},
              {"simulator_stopped", ~N[2026-01-12 08:30:00.000000]},
              {"paused", ~N[2026-01-12 09:00:00.000000]}
            ] do
          %{
            id: UUIDv7.generate(),
            account_id: account.id,
            sandbox_id: host,
            event: event,
            source: "simulator",
            vcpus: 8,
            memory_mb: 24_576,
            workspace_gb: 10,
            boot_source: "",
            duration_ms: 0,
            wait_ms: 0,
            guaranteed_cpu_milli: 8000,
            error_message: "",
            node_name: "",
            template: "",
            platform: "darwin",
            repository: "",
            inserted_at: at
          }
        end
      )

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")
      render_async(lv, @render_async_timeout)

      assert has_element?(lv, "[data-part='sandbox-usage-empty']")
      assert has_element?(lv, "#widget-simulator-minutes", "20")
      assert has_element?(lv, "#widget-simulator-gross", "0.40")
      assert has_element?(lv, "#widget-simulator-billed", "0.00")
      assert has_element?(lv, "#simulator-spend-chart")

      ios = ~s([data-kind="simulators-ios"])
      assert has_element?(lv, ios, "iOS simulators")
      assert has_element?(lv, "#{ios} [data-part=line]", "20 minutes run")
      assert has_element?(lv, "#{ios} [data-kind=credit]", "Free runner minutes")
      assert has_element?(lv, "#{ios} [data-kind=credit]", "0.40")
      refute has_element?(lv, "#{ios} [data-kind=credit]", "Covered during early access")
      refute has_element?(lv, ~s([data-kind="simulators-android"]))
    end
  end

  describe "rendering" do
    test "scopes the page to a billing period rather than a free range", %{conn: conn, account: account} do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/usage")

      assert html =~ "Compute, cache, and test usage for this account"
      assert html =~ "Billing period:"
      # Both the free-range and project controls are gone: the page
      # reports one period, and everything on it follows that period.
      refute html =~ "Last 30 days"
      refute html =~ "Project:"
      assert has_element?(lv, "#usage-period-dropdown")
    end
  end

  describe "runner usage receipt" do
    test "walks from minutes to money, showing the allowance as a credit", %{conn: conn, user: user} do
      now = ~U[2026-01-17 12:00:00.000000Z]
      stub(DateTime, :utc_now, fn -> now end)

      account = user.account
      started = DateTime.add(now, -2, :hour)

      Repo.insert!(%Tuist.Runners.RunnerSession{
        account_id: account.id,
        workflow_job_id: System.unique_integer([:positive]),
        fleet_name: "tuist-macos",
        pod_name: "pod-#{System.unique_integer([:positive])}",
        runner_name: "",
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        billing_multiplier: 10_000,
        started_at: started,
        job_started_at: started,
        job_ended_at: DateTime.add(started, 120 * 60, :second),
        inserted_at: DateTime.truncate(now, :second),
        updated_at: DateTime.truncate(now, :second)
      })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/usage")

      html = render(lv)
      assert html =~ "120 minutes run"
      assert html =~ "100 minutes included"
      assert html =~ "Billed this period"
      # The credit reads as money off the bill, not as a bare minute count.
      assert html =~ "−5.00"
      # 20 minutes past the allowance at the standard rate.
      assert html =~ "1.00"
    end

    test "renders the same pace for runner and remote execution receipts" do
      for previous <- [0, 0.0] do
        pace =
          UsageLive.pace_label(%{
            minutes: 120,
            projected_minutes: 1_800,
            previous_minutes: previous
          })

        assert pace == "On track for about 1,800 minutes this period. Nothing ran last period."
      end
    end
  end

  describe "cache_chart_series/2" do
    setup do
      %{
        cache: %{
          days: [
            %{date: ~D[2026-08-20], project: "android", bytes: 1_000, requests: 900},
            %{date: ~D[2026-08-20], project: "ios", bytes: 3_000, requests: 100},
            %{date: ~D[2026-08-21], project: nil, bytes: 500, requests: 50}
          ],
          charge_days: [
            %{date: ~D[2026-08-20], meter: :egress, dollars: 2.0},
            %{date: ~D[2026-08-20], meter: :requests, dollars: 0.25}
          ],
          projected_days: [%{date: ~D[2026-08-22], bytes: 2_250.4, requests: 525.2, dollars: 1.125}]
        }
      }
    end

    test "splits the charge by meter", %{cache: cache} do
      assert [egress, requests, projected] = UsageLive.cache_chart_series(cache, "charge")

      assert {egress.name, requests.name, projected.name} == {"Egress", "Requests", "Projected"}
      assert Enum.all?([egress, requests, projected], &(&1.stack == "spend"))
      assert [[~D[2026-08-20], 2.0], [~D[2026-08-21], +0.0], [~D[2026-08-22], +0.0]] = egress.data
      assert [_, _, [~D[2026-08-22], 1.13]] = projected.data
    end

    test "splits egress and requests by project, largest first", %{cache: cache} do
      assert Enum.map(UsageLive.cache_chart_series(cache, "egress"), & &1.name) ==
               ["ios", "android", "Unknown project", "Projected"]

      assert [android | _] = UsageLive.cache_chart_series(cache, "requests")
      assert android.name == "android"
      assert [[~D[2026-08-20], 900], [~D[2026-08-21], 0], [~D[2026-08-22], 0]] = android.data
    end

    test "formats the axis for the selected view", %{cache: cache} do
      dates = UsageLive.usage_chart_dates(cache)

      for {view, formatter} <- [
            {"charge", "fn:formatCurrency"},
            {"egress", "fn:formatBytes"},
            {"requests", "fn:formatNumber"}
          ] do
        options = UsageLive.usage_chart_options(dates, UsageLive.cache_chart_unit(view))

        assert options.yAxis.axisLabel.formatter == formatter
        assert options.tooltip.valueFormat == formatter
        assert options.legend.top == "bottom"
      end
    end
  end

  describe "tests_chart_series/1" do
    test "stacks the value of passing test cases by project, then the projection" do
      tests = %{
        days: [
          %{date: ~D[2026-08-20], project: "ios", dollars: 0.2},
          %{date: ~D[2026-08-20], project: "android", dollars: 0.6}
        ],
        projected_days: [%{date: ~D[2026-08-21], dollars: 0.8}]
      }

      assert [android, ios, projected] = UsageLive.tests_chart_series(tests)
      assert {android.name, ios.name, projected.name} == {"android", "ios", "Projected"}
      assert [[~D[2026-08-20], 0.6], [~D[2026-08-21], +0.0]] = android.data
    end
  end

  describe "runner_chart_series/2" do
    test "stacks the projected days onto the same bars as the spend" do
      # The projection has to share the axis and the stack with the
      # repositories, otherwise the days ahead land on their own bars
      # and the period reads as though it restarted.
      by_repository = [%{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :macos, total_ms: 600_000}]

      projected = [
        %{date: ~D[2026-08-22], platform: :macos, total_ms: 600_000},
        %{date: ~D[2026-08-23], platform: :macos, total_ms: 600_000}
      ]

      assert [spent, projection] = UsageLive.runner_chart_series(by_repository, projected)

      assert projection.name == "Projected"
      assert projection.stack == spent.stack

      dates = [~D[2026-08-21], ~D[2026-08-22], ~D[2026-08-23]]
      assert Enum.map(spent.data, &hd/1) == dates
      assert Enum.map(projection.data, &hd/1) == dates

      # Spend only on the day that happened, projection only on the days
      # that have not.
      assert [[_, spend], [_, +0.0], [_, +0.0]] = spent.data
      assert [[_, +0.0], [_, ahead], [_, ahead]] = projection.data
      assert spend > 0
      assert ahead > 0
    end

    test "labels the axis out to the end of the projection" do
      # The axis only labels its first and last date. Derived from spend
      # alone it stopped at today, so a period with days still ahead was
      # labelled as though it ended this morning.
      breakdown = %{
        by_repository: [%{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :macos, total_ms: 600_000}],
        projected_days: [
          %{date: ~D[2026-08-22], platform: :macos, total_ms: 600_000},
          %{date: ~D[2026-08-23], platform: :macos, total_ms: 600_000}
        ]
      }

      options = breakdown |> UsageLive.runner_chart_dates() |> UsageLive.runner_chart_options()

      assert options.xAxis.axisLabel.customValues == [~D[2026-08-21], ~D[2026-08-23]]
    end

    test "has no projected series for a period that is over" do
      by_repository = [%{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :macos, total_ms: 600_000}]

      assert [only] = UsageLive.runner_chart_series(by_repository, [])
      refute only.name == "Projected"
    end

    test "values each platform's rows at its own rate" do
      # Ten macOS minutes are $0.50 and a thousand Linux baseline minutes
      # $2.40, so a day running both comes to $2.90 rather than either
      # rate applied to the sum.
      by_repository = [
        %{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :macos, total_ms: 600_000},
        %{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :linux, total_ms: 60_000_000}
      ]

      assert [only] = UsageLive.runner_chart_series(by_repository, [])
      assert only.data == [[~D[2026-08-21], 2.9]]
    end

    test "splits the spend by platform across repositories" do
      # Two repositories on both platforms: by platform, the bars carry one
      # series per platform, each summing its rows from every repository.
      by_repository = [
        %{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :macos, total_ms: 600_000},
        %{date: ~D[2026-08-21], repository: "tuist/other", platform: :macos, total_ms: 600_000},
        %{date: ~D[2026-08-21], repository: "tuist/tuist", platform: :linux, total_ms: 60_000_000}
      ]

      assert [linux, macos] = UsageLive.runner_chart_series(by_repository, [], "platform")
      assert {linux.name, linux.data} == {"Linux", [[~D[2026-08-21], 2.4]]}
      assert {macos.name, macos.data} == {"macOS", [[~D[2026-08-21], 1.0]]}
    end
  end
end
