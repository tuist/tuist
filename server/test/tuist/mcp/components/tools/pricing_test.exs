defmodule Tuist.MCP.Components.Tools.PricingTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Billing.Spend
  alias Tuist.Environment
  alias Tuist.MCP.Components.Tools.EstimateCost
  alias Tuist.MCP.Components.Tools.GetPricing
  alias Tuist.Sandboxes.Pricing
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  test "organization estimates distinguish current spend from the full-period forecast" do
    stub(Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.user_fixture()
    account = AccountsFixtures.organization_fixture(creator: user, preload: [:account]).account
    args = %{"account_handle" => account.name}
    conn = %Plug.Conn{assigns: %{current_user: user}}

    assert %{"structuredContent" => %{"plan" => "Air", "total_cents" => 0, "projected_cents" => nil}} =
             EstimateCost.call(conn, args)

    start = ~U[2026-11-09 00:00:00Z]
    finish = ~U[2026-12-09 00:00:00Z]
    stub(DateTime, :utc_now, fn -> ~U[2026-11-24 00:00:00.000000Z] end)

    BillingFixtures.subscription_fixture(
      account_id: account.id,
      plan: :pro,
      current_period_start: start,
      current_period_end: finish
    )

    id = account.id

    stub(Spend, :snapshot, fn %{id: ^id}, {^start, ^finish} ->
      %{"all" => %{actual: 100, projected: 1200}, "tests" => %{actual: 100, projected: 1200}}
    end)

    assert %{
             "structuredContent" => %{
               "plan" => "Pro",
               "total_cents" => 100,
               "projected_cents" => 1200,
               "features" => [%{"feature" => "test_insights", "cost_cents" => 100, "projected_cents" => 1200}]
             }
           } = EstimateCost.call(conn, args)
  end

  test "billing access and the browser's account scope both apply" do
    stub(Environment, :tuist_hosted?, fn -> true end)
    admin = AccountsFixtures.user_fixture()
    member = AccountsFixtures.user_fixture()
    org = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    Tuist.Accounts.add_user_to_organization(member, org, role: :user)
    other = AccountsFixtures.organization_fixture(creator: admin, preload: [:account]).account
    args = %{"account_handle" => org.account.name}

    for assigns <- [%{current_user: member}, %{current_user: admin, mcp_account_scope: other}] do
      assert %{"isError" => true} = EstimateCost.call(%Plug.Conn{assigns: assigns}, args)
    end

    assert %{"isError" => true} = EstimateCost.call(%Plug.Conn{}, %{})

    assert %{"isError" => true} =
             EstimateCost.call(%Plug.Conn{}, Map.put(args, "usage", [%{"meter" => "cache_requests", "quantity" => 1}]))
  end

  test "the catalog filters by feature and every advertised meter can be estimated" do
    %{"structuredContent" => %{"rates" => rates}} = GetPricing.call(%Plug.Conn{}, %{})
    %{"structuredContent" => %{"rates" => cache}} = GetPricing.call(%Plug.Conn{}, %{"feature" => "cache"})
    assert cache == Enum.filter(rates, &(&1["feature"] == "cache"))
    assert [%{"included" => 100_000, "cents" => 10, "per_units" => 1000}, %{"included" => 1_000_000}] = cache

    usage = Enum.map(rates, &%{"meter" => &1["meter"], "quantity" => 0})
    assert %{"structuredContent" => %{"total_cents" => 0}} = EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})
  end

  test "cache discounts precede the allowance, and tests and storage have independent tiers" do
    usage = [
      %{"meter" => "cache_egress_megabytes", "quantity" => 120_000, "runner_quantity" => 40_000},
      %{"meter" => "cache_requests", "quantity" => 1_008_000, "runner_quantity" => 6000},
      %{"meter" => "passing_test_cases", "quantity" => 5_500_000},
      %{"meter" => "runner_cache_volume_megabyte_months", "quantity" => 102_000}
    ]

    assert %{"structuredContent" => %{"total_cents" => 125, "lines" => lines}} =
             EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})

    assert Enum.map(lines, & &1["cost_cents"]) == [0, 5, 100, 20]
  end

  test "compute shares the platform allowance once, regardless of input order or machine size" do
    stub(Pricing, :billing_started?, fn -> true end)
    stub(Pricing, :simulators_billing_started?, fn -> true end)

    usage = [
      %{"meter" => "ios_simulator_minutes", "quantity" => 5},
      %{"meter" => "macos_sandbox_minutes", "quantity" => 10},
      %{"meter" => "remote_execution_linux_2vcpu_8gb_minutes", "quantity" => 150},
      %{"meter" => "runners_linux_4vcpu_16gb_minutes", "quantity" => 1200},
      %{"meter" => "runners_macos_16vcpu_48gb_minutes", "quantity" => 50}
    ]

    assert %{"structuredContent" => %{"total_cents" => 72, "lines" => lines}} =
             EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})

    assert Enum.map(lines, & &1["cost_cents"]) == [0, 0, 12, 50, 10]

    stub(Pricing, :simulators_billing_started?, fn -> false end)
    assert %{"structuredContent" => %{"total_cents" => 62}} = EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})
  end

  test "Linux sandbox CPU, memory and archive overage contribute to one feature subtotal" do
    stub(Pricing, :billing_started?, fn -> true end)

    usage = [
      %{"meter" => "runners_linux_2vcpu_8gb_minutes", "quantity" => 2500},
      %{"meter" => "linux_sandbox_vcpu_hours", "quantity" => 2.5},
      %{"meter" => "linux_sandbox_gib_hours", "quantity" => 10},
      %{"meter" => "archive_gib_months", "quantity" => 12}
    ]

    assert %{"structuredContent" => %{"features" => features, "total_cents" => 24}} =
             EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})

    assert %{"feature" => "sandboxes", "cost_cents" => 24} in features
  end

  test "invalid inputs cannot silently produce a zero quote" do
    item = %{"meter" => "cache_requests", "quantity" => 1}

    for usage <- [
          [],
          [item, item],
          [%{item | "meter" => "unknown"}],
          [%{item | "quantity" => -1}],
          [%{item | "quantity" => 1.5}],
          [Map.put(item, "runner_quantity", 2)]
        ] do
      assert %{"isError" => true} = EstimateCost.call(%Plug.Conn{}, %{"usage" => usage})
    end
  end
end
