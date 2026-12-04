defmodule Atlas.GTM.AcquisitionPerformanceTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.GTM.AcquisitionPerformance
  alias Atlas.GTM.AdSpend
  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay
  alias Atlas.GTM.PaidHistory
  alias Atlas.GTM.Workers.SyncPaidAcquisition
  alias Atlas.Stripe
  alias Atlas.TuistAcquisition
  alias Atlas.TuistServer

  test "reimports delivery and complete payment history, connecting only exact channels to first paid" do
    n = System.unique_integer([:positive])
    customer = "cus_new_#{n}"
    account = "adacct_#{n}"
    campaign = "campaign-#{n}"

    mapping = %{
      account_id: account,
      campaign_name: campaign,
      ad_name: "image",
      source: "chatgpt",
      medium: "cpc",
      campaign: campaign,
      content: "runners-image",
      site: "tuist.dev"
    }

    stub(Config, :openai_api_key, fn -> "test" end)
    stub(Config, :mappings, fn -> [mapping] end)

    stub(Req, :request, fn opts ->
      body =
        if String.ends_with?(opts[:url], "/ad_account") do
          %{"id" => account, "currency_code" => "EUR"}
        else
          %{
            "data" =>
              Enum.map(["2026-12-02", "2026-12-03"], fn day ->
                %{
                  "readable_time" => day,
                  "timezone" => "Etc/UTC",
                  "start_time" => day |> Date.from_iso8601!() |> DateTime.new!(~T[00:00:00]) |> DateTime.to_unix(),
                  "end_time" =>
                    day |> Date.from_iso8601!() |> Date.add(1) |> DateTime.new!(~T[00:00:00]) |> DateTime.to_unix(),
                  "ad_id" => "ad_#{n}",
                  "ad_name" => "image",
                  "campaign_id" => "cmp_#{n}",
                  "campaign_name" => campaign,
                  "spend" => "17.27",
                  "impressions" => 3434,
                  "clicks" => 14
                }
              end),
            "has_more" => false
          }
        end

      {:ok, %Req.Response{status: 200, body: body}}
    end)

    assert {:ok, 2} = AdSpend.sync(~D[2026-12-03])
    assert {:ok, 2} = AdSpend.sync(~D[2026-12-03])

    # A zero invoice on an older page is not a paid upgrade. The earliest
    # positive settlement is on page two, not the newest invoice on page one.
    stub(Stripe, :list_invoices_page, fn opts ->
      assert opts[:customer] == customer

      invoices =
        if opts[:after] do
          [invoice("first", "2026-12-04T09:00:00Z", 500), invoice("free", "2026-11-01T00:00:00Z", 0)]
        else
          [invoice("renewal", "2026-12-20T00:00:00Z", 1000)]
        end

      {:ok, %{invoices: invoices, has_more: is_nil(opts[:after])}}
    end)

    assert :ok = PaidHistory.sync(customer)
    assert :ok = PaidHistory.sync(customer)
    assert Repo.aggregate(from(h in PaidHistory, where: h.customer_id == ^customer), :count) == 1

    owner = %{
      "account_id" => n,
      "account" => "controlled account",
      "customer_id" => customer,
      "user_id" => n,
      "signed_up_at" => "2026-12-02T11:00:00",
      "eligible_at" => "2026-12-02T11:00:00",
      "source" => "chatgpt",
      "medium" => "cpc",
      "campaign" => campaign,
      "content" => "runners-image",
      "subscription_status" => "canceled"
    }

    stub(TuistServer, :configured?, fn -> true end)

    owners = [
      owner,
      %{owner | "user_id" => n + 1, "signed_up_at" => "2026-12-03T00:00:00", "eligible_at" => "2026-12-03T00:00:00"}
    ]

    stub(TuistAcquisition, :paid_candidates, fn -> {:ok, owners} end)

    channel = Map.take(mapping, [:source, :medium, :campaign, :content])

    funnel = %{
      channels: [
        Map.merge(channel, %{landings: 17, signups: 2}),
        %{source: "chatgpt", medium: "referral", campaign: campaign, content: "runners-image", signups: 8, landings: 20}
      ]
    }

    report = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, campaign: campaign)
    assert %{status: "complete", cohort_upgrades: 1, upgrades_in_period: 0} = report.paid
    assert [%{state: "first_paid", upgraded_on: ~D[2026-12-04], subscription_status: "canceled"}] = report.paid.accounts
    assert [ad] = report.ads
    assert ad.spend == "34.54"
    assert ad.signups == 2
    assert ad.landings == 17
    assert ad.clicks == 28
    assert ad.cost_per_signup == "17.27"
    assert ad.acquisition_cost == "34.54"
    assert ad.paid_upgrade_conversion == 0.5
    assert_in_delta ad.ctr, 28 / 6868, 0.000001

    # Until settlement history resolves membership eligibility, either owner's
    # channel can own a shared customer. Do not verify CAC by filtering one away.
    unresolved = %{
      owner
      | "customer_id" => "cus_unresolved_#{n}",
        "account_id" => n + 2,
        "user_id" => n + 2,
        "signed_up_at" => "2026-12-01T00:00:00",
        "eligible_at" => "2026-12-06T00:00:00",
        "source" => "other",
        "campaign" => "other-#{n}"
    }

    possible = %{owner | "customer_id" => unresolved["customer_id"], "account_id" => n + 3, "user_id" => n + 3}
    stub(TuistAcquisition, :paid_candidates, fn -> {:ok, owners ++ [unresolved, possible]} end)

    for opts <- [[], [source: "chatgpt"], [campaign: campaign]] do
      pending = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, opts)
      assert %{status: "partial", cohort_upgrades: 1, unknown_accounts: 1} = pending.paid
      assert length(pending.paid.accounts) == 2
      assert [pending_ad] = pending.ads
      assert pending_ad.paid_upgrades == nil
      assert pending_ad.paid_upgrade_conversion == nil
      assert pending_ad.acquisition_cost == nil
      assert pending_ad.cost_per_signup == "17.27"
    end

    resolved =
      Repo.insert!(%PaidHistory{
        customer_id: unresolved["customer_id"],
        first_paid_at: ~U[2026-12-04 09:00:00Z],
        observed_at: DateTime.truncate(DateTime.utc_now(), :second)
      })

    for opts <- [[source: "chatgpt"], [campaign: campaign]] do
      settled = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, opts)
      assert %{status: "complete", cohort_upgrades: 2, unknown_accounts: 0} = settled.paid
      assert [settled_ad] = settled.ads
      assert settled_ad.acquisition_cost == "17.27"
      assert settled_ad.paid_upgrade_conversion == 1.0
    end

    other = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, source: "other")
    assert %{status: "complete", cohort_upgrades: 0, accounts: []} = other.paid
    Repo.delete!(resolved)
    stub(TuistAcquisition, :paid_candidates, fn -> {:ok, owners} end)

    # Complementary missing days from two ads do not prove either ad reported
    # the full selection, even when they map to the same URL channel.
    day_query = from d in AdSpendDay, where: d.account_id == ^account and d.day == ^~D[2026-12-03]
    second_day = Repo.one!(day_query)
    Repo.update_all(day_query, set: [ad_id: "another-ad-#{n}"])
    assert [partial] = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel).ads
    assert partial.coverage == "partial_days"
    assert partial.cost_per_signup == nil
    assert partial.acquisition_cost == nil
    Repo.update_all(day_query, set: [ad_id: second_day.ad_id])

    # A present but incomplete UTC day does not support a full-cohort cost.
    Repo.update_all(day_query, set: [period_end: ~U[2026-12-03 10:00:00Z]])
    assert [partial] = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel).ads
    assert partial.period_end == ~U[2026-12-03 10:00:00Z]
    assert partial.cost_per_signup == nil
    assert partial.acquisition_cost == nil
    Repo.update_all(day_query, set: [period_end: ~U[2026-12-04 00:00:00Z]])

    # The conversion belongs to the upgrade-date report, but not that report's
    # signup cohort. Narrowing dates must not reassign it to the second admin.
    report = AcquisitionPerformance.report({~D[2026-12-03], ~D[2026-12-04]}, funnel, campaign: campaign)
    assert %{cohort_upgrades: 0, upgrades_in_period: 1} = report.paid
    assert [ad] = report.ads
    assert ad.cost_per_signup == nil

    report = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, source: "linkedin")
    assert report.ads == []

    # A failed historical page must preserve evidence, never replace it with
    # a zero or infer first paid from the subset returned before the failure.
    stub(Stripe, :list_invoices_page, fn _ -> {:error, :transport} end)
    assert {:error, :transport} = PaidHistory.sync(customer)
    assert Repo.one(from h in PaidHistory, where: h.customer_id == ^customer).first_invoice_id == "first"

    # A shared URL cannot allocate signups to separate account/currency spend.
    original = Repo.one!(from d in AdSpendDay, where: d.account_id == ^account, limit: 1)
    Repo.insert!(%{original | id: Atlas.UUIDv7.generate(), account_id: "another-#{n}", currency: "USD"})
    report = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, funnel, campaign: campaign)
    assert length(report.ads) == 2
    assert Enum.all?(report.ads, &(is_nil(&1.cost_per_signup) and is_nil(&1.acquisition_cost)))
  end

  test "prior payments exclude existing customers; unknown, offline and stale history suppress CAC" do
    n = System.unique_integer([:positive])
    now = DateTime.truncate(DateTime.utc_now(), :second)

    for {suffix, offline, observed} <- [
          {"old", false, now},
          {"offline", true, now},
          {"stale", false, DateTime.add(now, -90_000)}
        ] do
      Repo.insert!(%PaidHistory{
        customer_id: "cus_#{n}_#{suffix}",
        first_paid_at: ~U[2026-11-01 00:00:00Z],
        first_invoice_id: "in_#{n}_#{suffix}",
        offline_payment: offline,
        observed_at: observed
      })
    end

    rows =
      Enum.map(~w(old offline stale missing), fn suffix ->
        %{
          "account_id" => "#{n}-#{suffix}",
          "account" => suffix,
          "customer_id" => "cus_#{n}_#{suffix}",
          "user_id" => n,
          "signed_up_at" => "2026-12-02T00:00:00",
          "eligible_at" => "2026-12-02T00:00:00",
          "source" => "chatgpt",
          "medium" => "cpc",
          "campaign" => "c-#{n}",
          "content" => "image",
          "subscription_status" => "active"
        }
      end)

    stub(TuistServer, :configured?, fn -> true end)
    stub(TuistAcquisition, :paid_candidates, fn -> {:ok, rows} end)
    report = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, %{channels: []})
    assert %{status: "partial", cohort_upgrades: 0, unknown_accounts: 3, existing_customer_accounts: 1} = report.paid

    # A positive Stripe invoice cannot prove a first payment for an Enterprise
    # contract whose earlier contract charges may be invoiced separately.
    enterprise = rows |> hd() |> Map.put("has_enterprise", true)
    stub(TuistAcquisition, :paid_candidates, fn -> {:ok, [enterprise]} end)
    report = AcquisitionPerformance.report({~D[2026-12-02], ~D[2026-12-03]}, %{channels: []})
    assert report.paid.unknown_accounts == 1

    PaidHistory.retain_customers([enterprise["customer_id"]])

    assert Repo.all(
             from h in PaidHistory, where: h.customer_id in ^Enum.map(rows, & &1["customer_id"]), select: h.customer_id
           ) == [enterprise["customer_id"]]
  end

  test "scheduler preserves evidence on malformed source reads and prunes removed attribution after a complete read" do
    customer = "cus_prune_#{System.unique_integer([:positive])}"
    Repo.insert!(%PaidHistory{customer_id: customer, observed_at: DateTime.truncate(DateTime.utc_now(), :second)})
    stub(TuistServer, :configured?, fn -> true end)
    stub(TuistServer, :query, fn _, _ -> {:ok, %{"rows" => [%{"candidates" => "invalid"}]}} end)

    assert {:error, :incomplete_candidates} = SyncPaidAcquisition.perform(%Oban.Job{args: %{}})
    assert Repo.exists?(from h in PaidHistory, where: h.customer_id == ^customer)

    stub(TuistServer, :query, fn _, _ -> {:ok, %{"rows" => [%{"candidates" => []}]}} end)
    assert :ok = SyncPaidAcquisition.perform(%Oban.Job{args: %{}})
    refute Repo.exists?(from h in PaidHistory, where: h.customer_id == ^customer)
  end

  test "candidate SQL reads exact customer IDs and membership times, excluding invited, provisioned and agent signups" do
    customer = "cus_exact_#{System.unique_integer([:positive])}"

    for sql <- [
          "CREATE TEMP TABLE accounts (id bigint, name text, customer_id text, user_id bigint, organization_id bigint, created_at timestamp) ON COMMIT DROP",
          "CREATE TEMP TABLE users (id bigint, email text, created_at timestamp, provisioned_by_organization_id bigint) ON COMMIT DROP",
          "CREATE TEMP TABLE organizations (id bigint, created_at timestamp) ON COMMIT DROP",
          "CREATE TEMP TABLE roles (id bigint, name text, resource_id bigint, resource_type text) ON COMMIT DROP",
          "CREATE TEMP TABLE users_roles (user_id bigint, role_id bigint, created_at timestamp) ON COMMIT DROP",
          "CREATE TEMP TABLE signup_attributions (user_id bigint, source text, medium text, campaign text, content text) ON COMMIT DROP",
          "CREATE TEMP TABLE subscriptions (id bigint, account_id bigint, plan integer, status text) ON COMMIT DROP",
          "INSERT INTO users VALUES (1, 'owner@example.test', '2026-12-02', NULL), (2, 'invite@example.test', '2026-12-02', NULL), (3, 'scim@example.test', '2026-12-02', 10), (4, 'agent-4@agents.tuist.local', '2026-12-02', NULL)",
          "INSERT INTO accounts VALUES (10, 'New account', '#{customer}', 1, NULL, '2026-12-02'), (20, 'Organization', 'cus_org', NULL, 10, '2026-11-01')",
          "INSERT INTO organizations VALUES (10, '2026-11-01')",
          "INSERT INTO roles VALUES (1, 'admin', 10, 'Organization')",
          "INSERT INTO users_roles VALUES (1, 1, '2026-12-10'), (2, 1, '2026-12-02'), (3, 1, '2026-12-02'), (4, 1, '2026-12-02')",
          "INSERT INTO signup_attributions VALUES (1, 'chatgpt', 'cpc', 'runners', 'image'), (2, 'chatgpt', 'cpc', 'runners', 'image')",
          "INSERT INTO subscriptions VALUES (1, 10, 3, 'canceled'), (2, 20, 1, 'active')"
        ] do
      Ecto.Adapters.SQL.query!(Repo, sql, [])
    end

    stub(TuistServer, :query, fn sql, _opts ->
      %{columns: columns, rows: values} = Ecto.Adapters.SQL.query!(Repo, sql, [])
      {:ok, %{"rows" => Enum.map(values, &Map.new(Enum.zip(columns, &1)))}}
    end)

    assert {:ok, candidates} = TuistAcquisition.paid_candidates()
    assert length(candidates) == 2
    assert Enum.all?(candidates, &(&1["user_id"] == 1))

    assert %{"customer_id" => ^customer, "subscription_status" => "canceled", "has_enterprise" => false} =
             Enum.find(candidates, &(&1["account_id"] == 10))

    assert %{"customer_id" => "cus_org", "eligible_at" => "2026-12-10T00:00:00", "has_enterprise" => true} =
             Enum.find(candidates, &(&1["account_id"] == 20))

    # A later attributed account cannot claim a Stripe customer whose earlier
    # independent owner on another account arrived without campaign parameters.
    Ecto.Adapters.SQL.query!(Repo, "INSERT INTO users VALUES (5, 'earlier@example.test', '2026-12-01', NULL)", [])

    Ecto.Adapters.SQL.query!(
      Repo,
      "INSERT INTO accounts VALUES (30, 'Earlier account', '#{customer}', 5, NULL, '2026-12-01'), (40, 'Unattributed without customer', NULL, 5, NULL, '2026-12-01'), (50, 'Attributed without customer', NULL, 1, NULL, '2026-12-02')",
      []
    )

    assert {:ok, candidates} = TuistAcquisition.paid_candidates()
    assert Enum.any?(candidates, &(&1["account_id"] == 50))
    refute Enum.any?(candidates, &(&1["account_id"] == 40))

    Repo.insert!(%PaidHistory{
      customer_id: customer,
      first_paid_at: ~U[2026-12-03 00:00:00Z],
      observed_at: DateTime.truncate(DateTime.utc_now(), :second)
    })

    stub(TuistServer, :configured?, fn -> true end)
    range = {~D[2026-12-01], ~D[2026-12-03]}
    report = AcquisitionPerformance.report(range, %{channels: []})
    assert %{account_id: 30, source: "", state: "first_paid"} = Enum.find(report.paid.accounts, &(&1.account_id == 30))
    assert AcquisitionPerformance.report(range, %{channels: []}, source: "chatgpt").paid.cohort_upgrades == 0

    Ecto.Adapters.SQL.query!(Repo, "INSERT INTO subscriptions VALUES (3, 30, 1, 'canceled')", [])
    report = AcquisitionPerformance.report(range, %{channels: []})
    assert %{account_id: 30, state: "unknown"} = Enum.find(report.paid.accounts, &(&1.account_id == 30))
  end

  defp invoice(id, timestamp, amount) do
    %Stripe.Invoice{
      id: id,
      status: "paid",
      amount_paid: amount,
      paid_at: timestamp |> DateTime.from_iso8601() |> elem(1) |> DateTime.to_unix(),
      paid_out_of_band: false
    }
  end
end
