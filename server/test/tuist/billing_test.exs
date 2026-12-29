defmodule Tuist.BillingTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Stripe.Checkout.Session
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Billing
  alias Tuist.Billing.Card
  alias Tuist.Billing.Customer
  alias Tuist.Billing.PaymentMethod
  alias Tuist.Billing.UsagePricing
  alias Tuist.Billing.Workers.CancelSubscriptionWorker
  alias Tuist.Billing.Workers.SubscriptionUnpaidNotificationWorker
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.RemoteExecution.UsageEvent, as: RemoteExecutionUsageEvent
  alias Tuist.Repo
  alias Tuist.Runners.Billing, as: RunnerBilling
  alias Tuist.Runners.CacheVolumes.SavedSize
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.Concurrency
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  setup do
    stub(Environment, :stripe_prices, fn ->
      %{
        "air" => %{
          "usage" => ["air.usage"],
          "flat_monthly" => ["air.flat.monthly"]
        },
        "pro" => %{
          "usage" => ["pro.usage"],
          "flat_monthly" => ["pro.flat.monthly"]
        },
        "enterprise" => %{
          "usage" => ["enterprise.usage"],
          "flat_monthly" => ["enterprise.flat.monthly"]
        },
        "runners" => %{}
      }
    end)

    stub(Stripe.Customer, :create, fn _ -> {:ok, %Stripe.Customer{id: "customer_id"}} end)
    :ok
  end

  describe "create_customer" do
    test "creates the customer if it doesn't exist" do
      # Given
      email = "#{UUIDv7.generate()}@tuist.dev"
      name = UUIDv7.generate()
      customer_id = UUIDv7.generate()
      search_params = %{query: "email:\"#{email}\""}
      create_params = %{name: name, email: email}
      stub(Stripe.Customer, :search, fn ^search_params -> {:ok, %{data: []}} end)
      stub(Stripe.Customer, :create, fn ^create_params -> {:ok, %{id: customer_id}} end)

      # When/then
      assert Billing.create_customer(%{name: name, email: email}) == customer_id
    end
  end

  describe "get_payment_method_id_from_subscription_id/1" do
    test "returns the default payment method from the subscription if it exists" do
      # Given
      subscription_id = "subscription_id"
      payment_method_id = "payment_method_id"

      stub(Stripe.Subscription, :retrieve, fn ^subscription_id ->
        {:ok, %{default_payment_method: payment_method_id}}
      end)

      # When
      got = Billing.get_payment_method_id_from_subscription_id(subscription_id)

      # Then
      assert got == payment_method_id
    end

    test "returns the customer's invoice settings default payment method when the subscription has no default payment method" do
      # Given
      subscription_id = "subscription_id"
      payment_method_id = "payment_method_id"
      customer_id = "customer_id"

      stub(Stripe.Subscription, :retrieve, fn ^subscription_id ->
        {:ok, %{default_payment_method: nil, customer: customer_id}}
      end)

      stub(Stripe.Customer, :retrieve, fn ^customer_id ->
        {:ok, %{invoice_settings: %{default_payment_method: payment_method_id}}}
      end)

      # When
      got = Billing.get_payment_method_id_from_subscription_id(subscription_id)

      # Then
      assert got == payment_method_id
    end

    test "returns nil when the payment method id can't be obtained from neither the subscription nor the customer invoice settings" do
      # Given
      subscription_id = "subscription_id"
      customer_id = "customer_id"

      stub(Stripe.Subscription, :retrieve, fn ^subscription_id ->
        {:ok, %{default_payment_method: nil, customer: customer_id}}
      end)

      stub(Stripe.Customer, :retrieve, fn ^customer_id ->
        {:ok, %{invoice_settings: %{default_payment_method: nil}}}
      end)

      # When
      got = Billing.get_payment_method_id_from_subscription_id(subscription_id)

      # Then
      assert got == nil
    end
  end

  describe "current_billing_period/1" do
    test "reads the boundaries mirrored onto the subscription row" do
      # Given
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      now = DateTime.utc_now()
      current_period_start = DateTime.truncate(DateTime.shift(now, day: -15), :second)
      current_period_end = DateTime.truncate(DateTime.shift(now, day: 15), :second)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        current_period_start: current_period_start,
        current_period_end: current_period_end
      )

      # The webhooks keep the row current, so the page render that asks
      # for the period owes Stripe nothing.
      reject(&Stripe.Subscription.retrieve/1)

      # When
      got = Billing.current_billing_period(account)

      # Then
      assert got == {current_period_start, current_period_end}
    end

    test "asks Stripe when the mirrored period has already closed" do
      # Given
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      # A renewal webhook that is late, or an older event delivered after
      # a newer one, leaves a period the account has already been
      # invoiced for on the row.
      now = DateTime.utc_now()

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        subscription_id: "sub_id",
        current_period_start: DateTime.truncate(DateTime.shift(now, month: -2), :second),
        current_period_end: DateTime.truncate(DateTime.shift(now, month: -1), :second)
      )

      expect(Stripe.Subscription, :retrieve, fn "sub_id" ->
        {:ok,
         %{
           current_period_start: DateTime.to_unix(~U[2026-09-08 10:00:00Z]),
           current_period_end: DateTime.to_unix(~U[2026-10-08 10:00:00Z])
         }}
      end)

      # When
      got = Billing.current_billing_period(account)

      # Then
      assert got == {~U[2026-09-08 10:00:00Z], ~U[2026-10-08 10:00:00Z]}
    end

    test "falls back to Stripe for a row that has not seen a webhook yet" do
      # Given
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: "sub_id")

      expect(Stripe.Subscription, :retrieve, fn "sub_id" ->
        {:ok,
         %{
           current_period_start: DateTime.to_unix(~U[2026-09-08 10:00:00Z]),
           current_period_end: DateTime.to_unix(~U[2026-10-08 10:00:00Z])
         }}
      end)

      # When
      got = Billing.current_billing_period(account)

      # Then
      assert got == {~U[2026-09-08 10:00:00Z], ~U[2026-10-08 10:00:00Z]}
    end
  end

  describe "on_subscription_change/1 when a payment is given up on" do
    defp pro_subscription_payload(status) do
      %{
        id: "sub_lapsing",
        status: status,
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      }
    end

    test "emails the account's admins once the subscription turns unpaid" do
      user = AccountsFixtures.user_fixture(customer_id: "customer_id", preload: [:account])
      Billing.on_subscription_change(pro_subscription_payload("past_due"))

      Billing.on_subscription_change(pro_subscription_payload("unpaid"))

      assert [%{args: %{"account_id" => account_id, "user_id" => user_id}}] =
               all_enqueued(worker: SubscriptionUnpaidNotificationWorker)

      assert account_id == user.account.id
      assert user_id == user.id
    end

    # Stripe can deliver the same event more than once; only the transition
    # into `unpaid` is news.
    test "does not email again when Stripe redelivers the unpaid subscription" do
      AccountsFixtures.user_fixture(customer_id: "customer_id")
      Billing.on_subscription_change(pro_subscription_payload("past_due"))
      Billing.on_subscription_change(pro_subscription_payload("unpaid"))

      Billing.on_subscription_change(pro_subscription_payload("unpaid"))

      assert [_one] = all_enqueued(worker: SubscriptionUnpaidNotificationWorker)
    end

    test "a failed notification enqueue leaves the unpaid transition retryable" do
      AccountsFixtures.user_fixture(customer_id: "customer_id")
      Billing.on_subscription_change(pro_subscription_payload("past_due"))
      stub(Oban, :insert!, &Mimic.call_original(Oban, :insert!, [&1]))
      expect(Oban, :insert!, fn _job -> raise "queue unavailable" end)

      assert_raise RuntimeError, "queue unavailable", fn ->
        Billing.on_subscription_change(pro_subscription_payload("unpaid"))
      end

      Billing.on_subscription_change(pro_subscription_payload("unpaid"))
      assert [_one] = all_enqueued(worker: SubscriptionUnpaidNotificationWorker)
    end

    test "does not email while the payment is still being retried" do
      AccountsFixtures.user_fixture(customer_id: "customer_id")
      Billing.on_subscription_change(pro_subscription_payload("active"))

      Billing.on_subscription_change(pro_subscription_payload("past_due"))

      assert all_enqueued(worker: SubscriptionUnpaidNotificationWorker) == []
    end
  end

  describe "on_subscription_change/1" do
    for ended_status <- ["canceled", "incomplete_expired"] do
      test "ignores a late event for a subscription stored as #{ended_status}" do
        # Given
        user = AccountsFixtures.user_fixture(customer_id: "customer_id")
        account = Accounts.get_account_from_user(user)

        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :pro,
          status: unquote(ended_status),
          subscription_id: "sub_ended"
        )

        reject(&Stripe.Subscription.update/2)

        # When
        Billing.on_subscription_change(%{
          id: "sub_ended",
          status: "active",
          customer: "customer_id",
          default_payment_method: nil,
          items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
        })

        # Then
        assert Billing.get_current_active_subscription(account) == nil
        assert Billing.effective_plan(account) == :air
      end
    end

    test "does not store a prepaid runner instalment subscription as the account's plan" do
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # Its items carry no plan Price, so storing it would raise.
      assert Billing.on_subscription_change(%{
               id: "sub_instalments",
               status: "active",
               customer: "customer_id",
               default_payment_method: nil,
               metadata: %{"tuist_runner_prepaid_instalments" => "true"},
               items: %{data: [%{price: %{id: "price_runner_instalment"}}]}
             }) == :ok

      assert Billing.get_current_active_subscription(account) == nil
    end

    test "when an account for the given customer doesn't exist" do
      # When
      assert(
        Billing.on_subscription_change(%{
          id: "sub_some-id",
          status: "trialing",
          customer: "non_existing_customer_id",
          default_payment_method: nil,
          items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]},
          trial_end: 1_722_433_329
        }) == :ok
      )
    end

    test "when it's a new trial air subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "trialing",
        customer: "customer_id",
        default_payment_method: nil,
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]},
        trial_end: 1_722_433_329
      })

      # Then
      subscription = Billing.get_current_active_subscription(account)
      assert subscription.plan == :air
      assert subscription.status == "trialing"
      assert subscription.trial_end == ~U[2024-07-31 13:42:09Z]
    end

    test "when it's a new air subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # Then
      subscription = Billing.get_current_active_subscription(account)
      assert subscription.plan == :air
      assert subscription.default_payment_method == "pm_some-id"
      refute subscription.cancel_at_period_end
    end

    test "persists the current service period from the Stripe payload" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        current_period_start: DateTime.to_unix(~U[2026-09-08 10:00:00Z]),
        current_period_end: DateTime.to_unix(~U[2026-10-08 10:00:00Z]),
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # Then
      subscription = Billing.get_current_active_subscription(account)
      assert subscription.current_period_start == ~U[2026-09-08 10:00:00Z]
      assert subscription.current_period_end == ~U[2026-10-08 10:00:00Z]
    end

    test "moves the persisted service period when the subscription renews" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      payload = %{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      }

      Billing.on_subscription_change(
        Map.merge(payload, %{
          current_period_start: DateTime.to_unix(~U[2026-09-08 10:00:00Z]),
          current_period_end: DateTime.to_unix(~U[2026-10-08 10:00:00Z])
        })
      )

      # When
      Billing.on_subscription_change(
        Map.merge(payload, %{
          current_period_start: DateTime.to_unix(~U[2026-10-08 10:00:00Z]),
          current_period_end: DateTime.to_unix(~U[2026-11-08 10:00:00Z])
        })
      )

      # Then
      subscription = Billing.get_current_active_subscription(account)
      assert subscription.current_period_start == ~U[2026-10-08 10:00:00Z]
      assert subscription.current_period_end == ~U[2026-11-08 10:00:00Z]
    end

    test "persists cancel_at_period_end from the Stripe payload" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        cancel_at_period_end: true,
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # Then
      subscription = Billing.get_current_active_subscription(account)
      assert subscription.cancel_at_period_end
    end

    test "when a user downgrades from the pro to the air plan" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: nil,
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # Then
      assert Billing.get_current_active_subscription(account).plan == :air
    end

    test "when a default_payment_method is updated" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: nil,
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-different-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # Then
      assert Billing.get_current_active_subscription(account).default_payment_method ==
               "pm_some-different-id"
    end

    test "when it's a new monthly pro subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # Then
      assert Billing.get_current_active_subscription(account).plan == :pro
    end

    test "raises an Air account's runner limits to the paid plan's, never lowering one and never again on redelivery" do
      # Given an Air account whose Linux limit an operator already raised past Pro's
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      assert Concurrency.limits_for(account, :macos) == %{vcpus: 16, memory_gb: 48}

      {:ok, _} =
        Concurrency.update_limits(account, %{
          runner_linux_vcpus_limit: 96,
          runner_linux_memory_gb_limit: 192,
          runner_macos_vcpus_limit: 8,
          runner_macos_memory_gb_limit: 24
        })

      event = fn status ->
        Billing.on_subscription_change(%{
          id: "sub_some-id",
          status: status,
          customer: "customer_id",
          default_payment_method: "pm_some-id",
          items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
        })
      end

      # When
      event.("active")
      event.("active")
      event.("canceled")

      # Then
      assert Concurrency.limits_for(account, :macos) == %{vcpus: 48, memory_gb: 144}
      assert Concurrency.limits_for(account, :linux) == %{vcpus: 96, memory_gb: 192}

      assert [%{platform: :macos, vcpus: 48, memory_gb: 144}] =
               Repo.all(
                 from(h in Tuist.Runners.ConcurrencyHistory, where: h.account_id == ^account.id and h.source == "plan")
               )
    end

    test "when it's a new enterprise monthly subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: nil,
        items: %{data: [%{price: %{id: "enterprise.flat.monthly"}}]}
      })

      # Then
      assert Billing.get_current_active_subscription(account).plan == :enterprise
    end

    test "when a user cancels a subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      stub(Stripe.Subscription, :cancel, fn "sub_some-id" ->
        {:ok, %Stripe.Subscription{status: "canceled"}}
      end)

      # When
      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "canceled",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # Then
      assert Billing.get_current_active_subscription(account) == nil
    end
  end

  describe "update_plan/1" do
    test "adds the configured runner meter price to a new subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      customer_id = account.customer_id

      stub(Environment, :stripe_prices, fn ->
        %{
          "pro" => %{
            "usage" => ["pro.usage"],
            "flat_monthly" => ["pro.flat.monthly"]
          },
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos"}
        }
      end)

      expect(Session, :create, fn %{
                                    success_url: "success_url",
                                    line_items: [
                                      %{price: "pro.usage"},
                                      %{price: "runner.macos"},
                                      %{price: "pro.flat.monthly", quantity: 1}
                                    ],
                                    mode: "subscription",
                                    customer: ^customer_id
                                  } ->
        {:ok, %{url: "session_url"}}
      end)

      # When/then
      assert Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"}) ==
               {:ok, {:external_redirect, "session_url"}}
    end

    test "creates a new session when upgrading to the pro plan if there is no current active subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      customer_id = account.customer_id

      stub(Session, :create, fn %{
                                  success_url: "success_url",
                                  line_items: [
                                    %{price: "pro.usage"},
                                    %{price: "pro.flat.monthly", quantity: 1}
                                  ],
                                  mode: "subscription",
                                  customer: ^customer_id
                                } ->
        {:ok, %{url: "session_url"}}
      end)

      # When
      session_url =
        Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert session_url == {:ok, {:external_redirect, "session_url"}}
    end

    test "updates a subscription to the pro plan if the current active plan is air" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      expect(Stripe.Subscription, :update, fn "sub_some-id",
                                              %{
                                                items: [
                                                  %{id: "air.usage", deleted: true},
                                                  %{id: "air.flat.monthly", deleted: true},
                                                  %{price: "pro.usage"},
                                                  %{price: "pro.flat.monthly", quantity: 1}
                                                ],
                                                cancel_at_period_end: false
                                              } ->
        {:ok, %{}}
      end)

      stub(Stripe.Subscription, :retrieve, fn "sub_some-id" ->
        {:ok, %Stripe.Subscription{items: %{data: [%{id: "air.usage"}, %{id: "air.flat.monthly"}]}}}
      end)

      Billing.on_subscription_change(%{
        id: "sub_some-id",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # When
      session_url =
        Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert session_url == :ok
    end

    test "schedules a pro subscription to cancel at the end of the period when the account downgrades to air" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, subscription_id: "sub_some-id")

      stub(Stripe.Invoice, :list, fn %{customer: "customer_id", status: "open"} -> {:ok, %Stripe.List{data: []}} end)
      reject(&Stripe.Subscription.cancel/2)
      reject(&Session.create/1)

      # Cancelling at once would stop Stripe collecting the period's draft
      # invoice and lose usage reported after it, so the period runs out.
      expect(Stripe.Subscription, :update, fn "sub_some-id", params ->
        assert params == %{cancel_at_period_end: true}
        {:ok, pro_stripe_subscription("sub_some-id", cancel_at_period_end: true)}
      end)

      # When
      got = Billing.update_plan(%{plan: :air, account: account, success_url: "success_url"})

      # Then
      assert got == :ok
      assert %{plan: :pro, cancel_at_period_end: true} = Billing.get_current_active_subscription(account)
    end

    test "keeping pro withdraws a pending downgrade without touching the items" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        subscription_id: "sub_some-id",
        cancel_at_period_end: true
      )

      reject(&Session.create/1)
      reject(&Stripe.Subscription.retrieve/1)

      expect(Stripe.Subscription, :update, fn "sub_some-id", params ->
        assert params == %{cancel_at_period_end: false}
        {:ok, pro_stripe_subscription("sub_some-id", cancel_at_period_end: false)}
      end)

      # When
      got = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert got == :ok
      assert %{plan: :pro, cancel_at_period_end: false} = Billing.get_current_active_subscription(account)
    end

    test "creates no subscription when an account without one chooses air" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      reject(&Session.create/1)
      reject(&Stripe.Subscription.create/1)

      # When/then
      assert Billing.update_plan(%{plan: :air, account: account, success_url: "success_url"}) == :ok
    end

    test "leaves a plan other than pro untouched when air is chosen" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise, subscription_id: "sub_enterprise")

      reject(&Stripe.Subscription.cancel/2)
      reject(&Stripe.Subscription.update/2)

      # When
      got = Billing.update_plan(%{plan: :air, account: account, success_url: "success_url"})

      # Then
      assert got == :ok
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end

    # A past due subscription is still live, so a plan change updates it in
    # place and cannot open a second subscription. Only an account with no
    # live subscription is sent to settle first.
    test "lets a past due account change its plan on the subscription it has" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :air,
        status: "past_due",
        subscription_id: "sub_past_due"
      )

      reject(&Session.create/1)
      reject(&Stripe.Invoice.list/1)

      stub(Stripe.Subscription, :retrieve, fn "sub_past_due" ->
        {:ok, %Stripe.Subscription{items: %{data: [%{id: "air.usage"}, %{id: "air.flat.monthly"}]}}}
      end)

      expect(Stripe.Subscription, :update, fn "sub_past_due", %{items: items} ->
        assert %{price: "pro.usage"} in items
        {:ok, %{}}
      end)

      # When
      got = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert got == :ok
    end

    # Cancelling stops Stripe collecting the subscription's open invoices, so
    # a downgrade would write off what the account owes.
    test "sends a past due account to its open invoice instead of cancelling on a downgrade" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        status: "past_due",
        subscription_id: "sub_past_due"
      )

      reject(&Stripe.Subscription.cancel/2)

      stub(Stripe.Invoice, :list, fn %{status: "open", limit: 1} ->
        {:ok,
         %Stripe.List{data: [%Stripe.Invoice{id: "in_open", hosted_invoice_url: "https://invoice.stripe.com/i/open"}]}}
      end)

      # When
      got = Billing.update_plan(%{plan: :air, account: account, success_url: "success_url"})

      # Then
      assert got == {:ok, {:external_redirect, "https://invoice.stripe.com/i/open"}}
      assert %{plan: :pro, status: "past_due"} = Billing.get_current_active_subscription(account)
    end

    test "sends an unpaid account to its open invoice instead of opening a second checkout" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        status: "unpaid",
        subscription_id: "sub_unpaid"
      )

      reject(&Session.create/1)

      expect(Stripe.Invoice, :list, fn %{subscription: "sub_unpaid", status: "open", limit: 1} ->
        {:ok,
         %Stripe.List{data: [%Stripe.Invoice{id: "in_open", hosted_invoice_url: "https://invoice.stripe.com/i/open"}]}}
      end)

      # When
      got = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert got == {:ok, {:external_redirect, "https://invoice.stripe.com/i/open"}}
    end

    test "sends an unpaid account without an open invoice to the billing portal" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        status: "unpaid",
        subscription_id: "sub_unpaid"
      )

      reject(&Session.create/1)
      stub(Stripe.Invoice, :list, fn _params -> {:ok, %Stripe.List{data: []}} end)

      expect(Stripe.BillingPortal.Session, :create, fn %{customer: "customer_id"} ->
        {:ok, %{url: "https://billing.stripe.com/p/session"}}
      end)

      # When
      got = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert got == {:ok, {:external_redirect, "https://billing.stripe.com/p/session"}}
    end

    test "opens a checkout when the only earlier subscription was canceled" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "canceled")

      expect(Session, :create, fn %{mode: "subscription", customer: "customer_id"} ->
        {:ok, %{url: "session_url"}}
      end)

      # When
      got = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert got == {:ok, {:external_redirect, "session_url"}}
    end
  end

  describe "payment_failed?/1" do
    test "is true when the account's subscription is unpaid and nothing replaced it" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "unpaid")

      assert Billing.payment_failed?(account)
    end

    test "is false while Stripe is still retrying the payment" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "past_due")

      refute Billing.payment_failed?(account)
    end

    test "is false when a live subscription replaced the unpaid one" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        status: "unpaid",
        inserted_at: ~N[2026-01-01 00:00:00]
      )

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :pro,
        inserted_at: ~N[2026-02-01 00:00:00]
      )

      refute Billing.payment_failed?(account)
    end

    test "is false for a canceled subscription" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "canceled")

      refute Billing.payment_failed?(account)
    end
  end

  test "runner price configuration is ignored when identifying a subscription plan" do
    # Given
    user = AccountsFixtures.user_fixture(customer_id: "customer_id")
    account = Accounts.get_account_from_user(user)

    stub(Environment, :stripe_prices, fn ->
      %{
        "pro" => %{
          "usage" => ["pro.usage"],
          "flat_monthly" => ["pro.flat.monthly"]
        },
        "runners" => %{
          "runner_macos_compute_unit_milliseconds" => "runner.macos"
        }
      }
    end)

    # When
    Billing.on_subscription_change(%{
      id: "sub_with_runner",
      status: "active",
      customer: "customer_id",
      default_payment_method: "pm_some-id",
      items: %{
        data: [
          %{price: %{id: "pro.usage"}},
          %{price: %{id: "pro.flat.monthly"}},
          %{price: %{id: "runner.macos"}}
        ]
      }
    })

    # Then
    assert %{plan: :pro} = Billing.get_current_active_subscription(account)
  end

  describe "runner subscription items across plan changes" do
    setup do
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")

      stub(Environment, :stripe_prices, fn ->
        %{
          "air" => %{"usage" => ["air.usage"], "flat_monthly" => ["air.flat.monthly"]},
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "enterprise" => %{"usage" => ["enterprise.usage"], "flat_monthly" => ["enterprise.flat.monthly"]},
          "runners" => %{
            "runner_linux_compute_unit_milliseconds" => "runner.linux",
            "runner_macos_compute_unit_milliseconds" => "runner.macos"
          }
        }
      end)

      %{account: Accounts.get_account_from_user(user)}
    end

    test "adding runner items never invoices usage recorded before they existed", %{account: account} do
      # A trial's whole promise is that its minutes are free. Stripe's
      # default proration can bill usage already recorded in the open
      # period when the item is added, which would charge for exactly the
      # minutes the trial covered.
      BillingFixtures.subscription_fixture(
        account_id: account.id,
        subscription_id: "sub_ending_trial",
        plan: :pro,
        status: "active"
      )

      stub(Stripe.Subscription, :retrieve, fn "sub_ending_trial" ->
        {:ok, %Stripe.Subscription{items: %{data: []}}}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_ending_trial", params ->
        send(parent, {:params, params})
        {:ok, %{}}
      end)

      assert {:ok, _} = Billing.sync_runner_subscription_items(account)

      assert_received {:params, params}
      assert params.proration_behavior == "none"
    end

    test "keeps an existing runner item instead of deleting and re-adding it", %{account: account} do
      # Given a subscription that already carries the Linux runner item, so
      # its accrued usage would be lost if the plan change deleted it.
      stub(Stripe.Subscription, :retrieve, fn "sub_runner" ->
        {:ok,
         %Stripe.Subscription{
           items: %{
             data: [
               %{id: "si_air_usage", price: %{id: "air.usage"}},
               %{id: "si_air_flat", price: %{id: "air.flat.monthly"}},
               %{id: "si_runner_linux", price: %{id: "runner.linux"}}
             ]
           }
         }}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_runner", %{items: items} ->
        send(parent, {:items, items})
        {:ok, %{}}
      end)

      Billing.on_subscription_change(%{
        id: "sub_runner",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # When
      assert :ok = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then the Linux runner item is absent from the payload entirely: not
      # deleted, not re-added, so it keeps its Stripe id and its usage. Only
      # the macOS price it was missing gets attached.
      assert_received {:items, items}

      assert items == [
               %{id: "si_air_usage", deleted: true},
               %{id: "si_air_flat", deleted: true},
               %{price: "pro.usage"},
               %{price: "runner.macos"},
               %{price: "pro.flat.monthly", quantity: 1}
             ]
    end

    test "attaches the runner price to a subscription that predates the rollout", %{account: account} do
      # Given
      stub(Stripe.Subscription, :retrieve, fn "sub_no_runner" ->
        {:ok,
         %Stripe.Subscription{
           items: %{
             data: [
               %{id: "si_air_usage", price: %{id: "air.usage"}},
               %{id: "si_air_flat", price: %{id: "air.flat.monthly"}}
             ]
           }
         }}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_no_runner", %{items: items} ->
        send(parent, {:items, items})
        {:ok, %{}}
      end)

      Billing.on_subscription_change(%{
        id: "sub_no_runner",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # When
      assert :ok = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert_received {:items, items}

      assert items == [
               %{id: "si_air_usage", deleted: true},
               %{id: "si_air_flat", deleted: true},
               %{price: "pro.usage"},
               %{price: "runner.linux"},
               %{price: "runner.macos"},
               %{price: "pro.flat.monthly", quantity: 1}
             ]
    end

    test "keeps both runner items when switching to enterprise", %{account: account} do
      # Given
      stub(Stripe.Subscription, :retrieve, fn "sub_runner_enterprise" ->
        {:ok,
         %Stripe.Subscription{
           items: %{
             data: [
               %{id: "si_pro_usage", price: %{id: "pro.usage"}},
               %{id: "si_pro_flat", price: %{id: "pro.flat.monthly"}},
               %{id: "si_runner_linux", price: %{id: "runner.linux"}},
               %{id: "si_runner_macos", price: %{id: "runner.macos"}}
             ]
           }
         }}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_runner_enterprise", %{items: items} ->
        send(parent, {:items, items})

        {:ok,
         %{
           id: "sub_runner_enterprise",
           status: "active",
           customer: "customer_id",
           default_payment_method: "pm_some-id",
           items: %{data: [%{price: %{id: "enterprise.flat.monthly"}}]}
         }}
      end)

      Billing.on_subscription_change(%{
        id: "sub_runner_enterprise",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
      })

      # When
      assert {:ok, _} = Billing.upgrade_to_enterprise(account, %{cadence: "monthly"})

      # Then
      assert_received {:items, items}

      assert items == [
               %{id: "si_pro_usage", deleted: true},
               %{id: "si_pro_flat", deleted: true},
               %{price: "enterprise.usage"},
               %{price: "enterprise.flat.monthly", quantity: 0}
             ]
    end
  end

  describe "retired runner Prices" do
    setup do
      stub(Environment, :stripe_prices, fn ->
        %{
          "air" => %{"usage" => ["air.usage"], "flat_monthly" => ["air.flat.monthly"]},
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{
            "runner_linux_compute_unit_milliseconds" => "",
            "runner_macos_compute_unit_milliseconds" => "runner.macos.new"
          },
          "retired_runners" => %{"runner_macos_compute_unit_milliseconds" => ["runner.macos.old"]}
        }
      end)

      %{account: AccountsFixtures.user_fixture(customer_id: "customer_id", preload: [:account]).account}
    end

    test "a plan change keeps an item on a retired Price and adds no second item for its meter", %{account: account} do
      # Given
      stub(Stripe.Subscription, :retrieve, fn "sub_retired" ->
        {:ok, stripe_subscription("active", ["air.usage", "air.flat.monthly", "runner.macos.old"])}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_retired", %{items: items} ->
        send(parent, {:items, items})
        {:ok, %{}}
      end)

      Billing.on_subscription_change(%{
        id: "sub_retired",
        status: "active",
        customer: "customer_id",
        default_payment_method: "pm_some-id",
        items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]}
      })

      # When
      assert :ok = Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"})

      # Then
      assert_received {:items, items}

      assert items == [
               %{id: "si_air.usage", deleted: true},
               %{id: "si_air.flat.monthly", deleted: true},
               %{price: "pro.usage"},
               %{price: "pro.flat.monthly", quantity: 1}
             ]
    end

    test "an account off trial on a retired Price is not given the current one too", %{account: account} do
      # Given
      BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: "sub_retired", status: "active")

      stub(Stripe.Subscription, :retrieve, fn "sub_retired" ->
        {:ok, stripe_subscription("active", ["pro.usage", "pro.flat.monthly", "runner.macos.old"])}
      end)

      reject(&Stripe.Subscription.update/2)

      # When / Then
      assert {:ok, :unchanged} = Billing.sync_runner_subscription_items(account)
    end

    test "an account starting a trial loses its item on a retired Price", %{account: account} do
      # Given
      account = account |> Ecto.Changeset.change(runner_trial_started_at: DateTime.utc_now(:second)) |> Repo.update!()
      BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: "sub_retired", status: "active")

      stub(Stripe.Subscription, :retrieve, fn "sub_retired" ->
        {:ok, stripe_subscription("active", ["pro.usage", "pro.flat.monthly", "runner.macos.old"])}
      end)

      parent = self()

      stub(Stripe.Subscription, :update, fn "sub_retired", %{items: items} ->
        send(parent, {:items, items})
        {:ok, %{}}
      end)

      # When
      assert {:ok, _} = Billing.sync_runner_subscription_items(account)

      # Then
      assert_received {:items, [%{id: "si_runner.macos.old", deleted: true}]}
    end
  end

  describe "migrate_retired_runner_prices/1" do
    setup do
      stub(Environment, :stripe_prices, fn ->
        %{
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos.new"},
          "retired_runners" => %{"runner_macos_compute_unit_milliseconds" => ["runner.macos.old"]}
        }
      end)

      accounts =
        Map.new(["sub_idle", "sub_busy", "sub_scheduled", "sub_migrated"], fn subscription_id ->
          account = AccountsFixtures.user_fixture(preload: [:account]).account
          BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: subscription_id, status: "active")
          {subscription_id, account.id}
        end)

      period_start = DateTime.utc_now() |> DateTime.add(-10, :day) |> DateTime.to_unix()
      retired = ["pro.usage", "pro.flat.monthly", "runner.macos.old"]

      stub(Stripe.Subscription, :retrieve, fn
        "sub_idle" -> {:ok, %{stripe_subscription("active", retired) | current_period_start: period_start}}
        "sub_busy" -> {:ok, %{stripe_subscription("active", retired) | current_period_start: period_start}}
        "sub_scheduled" -> {:ok, %{stripe_subscription("active", retired) | schedule: "sub_sched_1"}}
        "sub_migrated" -> {:ok, stripe_subscription("active", ["pro.usage", "pro.flat.monthly", "runner.macos.new"])}
      end)

      busy_account_id = accounts["sub_busy"]

      stub(RunnerBilling, :compute_milliseconds, fn
        ^busy_account_id, _since, _now -> 60_000
        _account_id, _since, _now -> 0
      end)

      %{accounts: accounts}
    end

    test "only reports what it would do by default" do
      # Given
      reject(&Stripe.Subscription.update/2)

      # When
      got = Billing.migrate_retired_runner_prices()

      # Then
      assert Map.new(got, &{&1.subscription_id, {&1.action, &1.result}}) == %{
               "sub_idle" => {{:swap, [%{id: "si_runner.macos.old", price: "runner.macos.new"}]}, :dry_run},
               "sub_busy" => {{:skip, :runner_usage}, :skipped},
               "sub_scheduled" => {{:skip, :scheduled}, :skipped}
             }
    end

    test "moves only the subscriptions with no runner usage at stake", %{accounts: accounts} do
      # Given
      expect(Stripe.Subscription, :update, fn "sub_idle", params ->
        assert params == %{
                 items: [%{id: "si_runner.macos.old", price: "runner.macos.new"}],
                 proration_behavior: "none"
               }

        {:ok, %Stripe.Subscription{}}
      end)

      # When
      got = Billing.migrate_retired_runner_prices(dry_run: false)

      # Then
      assert Enum.find(got, &(&1.subscription_id == "sub_idle")) == %{
               subscription_id: "sub_idle",
               account_id: accounts["sub_idle"],
               action: {:swap, [%{id: "si_runner.macos.old", price: "runner.macos.new"}]},
               result: :ok
             }
    end

    test "looks back past the start of a period that has only just begun" do
      # Given
      period_start = DateTime.add(DateTime.utc_now(), -1, :hour)
      parent = self()

      stub(Stripe.Subscription, :retrieve, fn _subscription_id ->
        {:ok,
         %{
           stripe_subscription("active", ["runner.macos.old"])
           | current_period_start: DateTime.to_unix(period_start)
         }}
      end)

      stub(RunnerBilling, :compute_milliseconds, fn _account_id, since, _now ->
        send(parent, {:since, since})
        0
      end)

      # When
      Billing.migrate_retired_runner_prices()

      # Then
      assert_received {:since, since}
      assert DateTime.diff(period_start, since, :day) >= 3
    end
  end

  describe "add_missing_runner_items/1" do
    setup do
      stub(Environment, :stripe_prices, fn ->
        %{
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{
            "runner_linux_compute_unit_milliseconds" => "runner.linux",
            "runner_macos_compute_unit_milliseconds" => "runner.macos.new"
          },
          "retired_runners" => %{"runner_macos_compute_unit_milliseconds" => ["runner.macos.old"]}
        }
      end)

      accounts =
        Map.new(["sub_macos", "sub_retired", "sub_both", "sub_trial", "sub_scheduled"], fn subscription_id ->
          account = AccountsFixtures.user_fixture(preload: [:account]).account
          BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: subscription_id, status: "active")
          {subscription_id, account.id}
        end)

      stub(Stripe.Subscription, :retrieve, fn
        "sub_macos" ->
          {:ok, stripe_subscription("active", ["pro.usage", "runner.macos.new"])}

        "sub_retired" ->
          {:ok, stripe_subscription("active", ["pro.usage", "runner.macos.old"])}

        "sub_both" ->
          {:ok, stripe_subscription("active", ["pro.usage", "runner.macos.new", "runner.linux"])}

        "sub_trial" ->
          {:ok, stripe_subscription("active", ["pro.usage", "pro.flat.monthly"])}

        "sub_scheduled" ->
          {:ok, %{stripe_subscription("active", ["runner.macos.new"]) | schedule: "sub_sched_1"}}
      end)

      %{accounts: accounts}
    end

    test "only reports what it would do by default" do
      # Given
      reject(&Stripe.Subscription.update/2)

      # When
      got = Billing.add_missing_runner_items()

      # Then
      assert Map.new(got, &{&1.subscription_id, {&1.action, &1.result}}) == %{
               "sub_macos" => {{:add, [%{price: "runner.linux"}]}, :dry_run},
               "sub_retired" => {{:add, [%{price: "runner.linux"}]}, :dry_run},
               "sub_scheduled" => {{:skip, :scheduled}, :skipped}
             }
    end

    test "adds the Linux item beside a macOS one without prorating", %{accounts: accounts} do
      # Given
      expect(Stripe.Subscription, :update, 2, fn subscription_id, params ->
        assert subscription_id in ["sub_macos", "sub_retired"]
        assert params == %{items: [%{price: "runner.linux"}], proration_behavior: "none"}
        {:ok, %Stripe.Subscription{}}
      end)

      # When
      got = Billing.add_missing_runner_items(dry_run: false)

      # Then
      assert Enum.find(got, &(&1.subscription_id == "sub_macos")) == %{
               subscription_id: "sub_macos",
               account_id: accounts["sub_macos"],
               action: {:add, [%{price: "runner.linux"}]},
               result: :ok
             }
    end
  end

  describe "usage meter Prices" do
    setup do
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")

      stub(Environment, :stripe_prices, fn ->
        %{
          "air" => %{"usage" => ["air.usage"], "flat_monthly" => ["air.flat.monthly"]},
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos"},
          "usage_meters" => %{
            "cache_egress_megabytes" => "meter.egress",
            "cache_requests" => "meter.requests",
            "passing_test_cases" => "meter.tests"
          }
        }
      end)

      %{account: Accounts.get_account_from_user(user)}
    end

    test "reads no Price while any meter is still reporting-only" do
      stub(Environment, :stripe_prices, fn ->
        %{
          "usage_meters" => %{
            "cache_egress_megabytes" => "meter.egress",
            "cache_requests" => "",
            "passing_test_cases" => "meter.tests"
          }
        }
      end)

      assert Billing.usage_meter_price_ids() == []
    end

    test "checkout subscribes to a Price per meter instead of the plan's usage Price", %{account: account} do
      customer_id = account.customer_id

      expect(Session, :create, fn %{
                                    success_url: "success_url",
                                    line_items: [
                                      %{price: "meter.egress"},
                                      %{price: "meter.requests"},
                                      %{price: "meter.tests"},
                                      %{price: "runner.macos"},
                                      %{price: "pro.flat.monthly", quantity: 1}
                                    ],
                                    mode: "subscription",
                                    customer: ^customer_id
                                  } ->
        {:ok, %{url: "session_url"}}
      end)

      assert Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"}) ==
               {:ok, {:external_redirect, "session_url"}}
    end

    test "checkout falls back to the plan's usage Price when the meters have no Price", %{account: account} do
      stub(Environment, :stripe_prices, fn ->
        %{
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "usage_meters" => %{"cache_egress_megabytes" => ""}
        }
      end)

      expect(Session, :create, fn %{line_items: [%{price: "pro.usage"}, %{price: "pro.flat.monthly", quantity: 1}]} ->
        {:ok, %{url: "session_url"}}
      end)

      assert Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"}) ==
               {:ok, {:external_redirect, "session_url"}}
    end

    test "a subscription carrying the meters is the pro plan", %{account: account} do
      :ok =
        Billing.on_subscription_change(
          pro_subscription_event("sub_on_meters", ["meter.egress", "meter.requests", "meter.tests"])
        )

      assert %{plan: :pro} = Billing.get_current_active_subscription(account)
    end

    test "a subscription carrying only some of the meters is still the pro plan", %{account: account} do
      :ok = Billing.on_subscription_change(pro_subscription_event("sub_some_meters", ["meter.egress"]))

      assert %{plan: :pro} = Billing.get_current_active_subscription(account)
    end

    test "a subscription carrying the plan's own usage Price resolves to its plan", %{account: account} do
      :ok =
        Billing.on_subscription_change(%{
          id: "sub_air_renewal",
          status: "active",
          customer: "customer_id",
          default_payment_method: nil,
          items: %{data: [%{price: %{id: "air.usage"}}, %{price: %{id: "air.flat.monthly"}}]},
          trial_end: nil
        })

      assert %{plan: :air} = Billing.get_current_active_subscription(account)
    end

    defp pro_subscription_event(id, usage_price_ids) do
      %{
        id: id,
        status: "active",
        customer: "customer_id",
        default_payment_method: nil,
        items: %{data: Enum.map(usage_price_ids ++ ["pro.flat.monthly"], &%{price: %{id: &1}})},
        trial_end: nil
      }
    end
  end

  describe "customer_meter_values/4" do
    setup do
      stub(UsagePricing, :meter_values, fn _account, _period_start, _period_end ->
        [
          %{event_name: "cache_egress_megabytes", value: 0},
          %{event_name: "cache_requests", value: 0},
          %{event_name: "passing_test_cases", value: 0}
        ]
      end)

      :ok
    end

    test "snapshots usage meter and runner values for the supplied period" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      account_id = account.id
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      # Only the macOS price is configured, so Linux usage stays unreported
      # until its own price lands. Each platform turns on independently.
      stub(Environment, :stripe_prices, fn ->
        %{
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos"},
          "usage_meters" => %{
            "cache_egress_megabytes" => "meter.egress",
            "cache_requests" => "meter.requests",
            "passing_test_cases" => "meter.tests"
          }
        }
      end)

      expect(UsagePricing, :meter_values, fn ^account, ^period_start, ^period_end ->
        [
          %{event_name: "cache_egress_megabytes", value: 1_200},
          %{event_name: "cache_requests", value: 30},
          %{event_name: "passing_test_cases", value: 42}
        ]
      end)

      expect(RunnerBilling, :compute_units_by_platform, fn ^account_id, ^period_start, ^period_end ->
        [%{platform: :linux, total_units: 400_000}, %{platform: :macos, total_units: 750_125}]
      end)

      assert Billing.customer_meter_values(account, period_start, period_end) == [
               %{event_name: "cache_egress_megabytes", value: 1_200},
               %{event_name: "cache_requests", value: 30},
               %{event_name: "passing_test_cases", value: 42},
               %{event_name: "runner_macos_compute_unit_milliseconds", value: 750_125}
             ]
    end

    test "adds remote execution to the Linux runner meter" do
      %{account: account} = AccountsFixtures.user_fixture(customer_id: "customer-#{UUIDv7.generate()}")
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      stub(Environment, :stripe_prices, fn -> %{"runners" => %{"runner_linux_compute_unit_milliseconds" => ""}} end)
      stub(RunnerBilling, :compute_units_by_platform, fn _account_id, _from, _to -> [] end)

      event = fn inserted_at ->
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          project_id: 1,
          sandbox_id: UUIDv7.generate(),
          mode: "leased",
          vcpus: 4,
          memory_mb: 8_192,
          duration_ms: 60_000,
          inserted_at: inserted_at
        }
      end

      # The second action finished after the window, so it belongs to the
      # next report.
      IngestRepo.insert_all(RemoteExecutionUsageEvent, [
        event.(~N[2026-07-16 10:00:00.000000]),
        event.(~N[2026-07-17 00:00:00.000000])
      ])

      # A minute on 4 vCPU / 8 GB ($0.004) is 1.66 baseline minutes ($0.0024).
      assert [%{event_name: "runner_linux_compute_unit_milliseconds", value: value}] =
               Billing.customer_meter_values(account, period_start, period_end)

      assert value in 99_990..100_000

      stub(RunnerBilling, :compute_units_by_platform, fn _account_id, _from, _to ->
        [%{platform: :linux, total_units: 400_000}]
      end)

      assert [%{value: combined}] = Billing.customer_meter_values(account, period_start, period_end)
      assert combined == value + 400_000
    end

    test "reports a platform whose Meter exists but whose Price is not set yet" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      account_id = account.id
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      # An empty Price id is the reporting-only state: the Meter exists in
      # Stripe and receives usage, but no subscription can carry the item,
      # so nothing is charged.
      stub(Environment, :stripe_prices, fn ->
        %{"runners" => %{"runner_macos_compute_unit_milliseconds" => ""}}
      end)

      expect(RunnerBilling, :compute_units_by_platform, fn ^account_id, ^period_start, ^period_end ->
        [%{platform: :macos, total_units: 750_125}]
      end)

      assert Billing.customer_meter_values(account, period_start, period_end) == [
               %{event_name: "runner_macos_compute_unit_milliseconds", value: 750_125}
             ]
    end

    test "reports cache volume storage in megabyte-months once its key exists" do
      %{account: account} = AccountsFixtures.user_fixture(customer_id: "customer-#{UUIDv7.generate()}")
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      stub(RunnerBilling, :compute_units_by_platform, fn _account_id, _period_start, _period_end -> [] end)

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
        size_bytes: 73_000_000_000,
        observed_at: ~U[2026-07-01 00:00:00.000000Z]
      })

      assert Billing.customer_meter_values(account, period_start, period_end) == []

      stub(Environment, :stripe_prices, fn ->
        %{"runners" => %{"runner_cache_volume_megabyte_months" => ""}}
      end)

      # 73 GB for a day of a 730-hour month is 2.4 GB-months.
      assert Billing.customer_meter_values(account, period_start, period_end) == [
               %{event_name: "runner_cache_volume_megabyte_months", value: 2_400}
             ]
    end

    test "attaches no subscription item for a Meter whose Price is not set yet" do
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      stub(Environment, :stripe_prices, fn ->
        %{
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{"runner_macos_compute_unit_milliseconds" => ""}
        }
      end)

      expect(Session, :create, fn %{
                                    success_url: "success_url",
                                    line_items: [
                                      %{price: "pro.usage"},
                                      %{price: "pro.flat.monthly", quantity: 1}
                                    ],
                                    mode: "subscription",
                                    customer: "customer_id"
                                  } ->
        {:ok, %{url: "session_url"}}
      end)

      assert Billing.update_plan(%{plan: :pro, account: account, success_url: "success_url"}) ==
               {:ok, {:external_redirect, "session_url"}}
    end

    test "drops a platform whose Meter does not exist in Stripe yet" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      # The base setup stub ships `"runners" => %{}`, so neither Meter has
      # been created in Stripe yet.
      stub(RunnerBilling, :compute_units_by_platform, fn _, _, _ ->
        [%{platform: :linux, total_units: 400_000}, %{platform: :macos, total_units: 750_125}]
      end)

      assert Billing.customer_meter_values(account, period_start, period_end) == []
    end

    test "drops a usage meter that does not exist in Stripe yet" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      stub(Environment, :stripe_prices, fn ->
        %{"runners" => %{}, "usage_meters" => %{"cache_egress_megabytes" => ""}}
      end)

      stub(UsagePricing, :meter_values, fn _account, _period_start, _period_end ->
        [
          %{event_name: "cache_egress_megabytes", value: 1_200},
          %{event_name: "cache_requests", value: 30},
          %{event_name: "passing_test_cases", value: 42}
        ]
      end)

      stub(RunnerBilling, :compute_units_by_platform, fn _, _, _ -> [] end)

      assert Billing.customer_meter_values(account, period_start, period_end) == [
               %{event_name: "cache_egress_megabytes", value: 1_200}
             ]
    end

    test "includes language-model values when quality-assurance billing is enabled" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      account_id = account.id
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 100,
          output_tokens: 50,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: account_id,
          timestamp: ~U[2026-07-16 12:00:00Z]
        })

      stub(RunnerBilling, :compute_units_by_platform, fn ^account_id, ^period_start, ^period_end -> [] end)

      assert Billing.customer_meter_values(account, period_start, period_end, include_qa: true) == [
               %{event_name: "llm_input_token", value: 100},
               %{event_name: "llm_output_token", value: 50}
             ]
    end

    test "drops zero-value meters so an idle customer snapshots nothing" do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)
      account_id = account.id
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      stub(RunnerBilling, :compute_units_by_platform, fn ^account_id, ^period_start, ^period_end -> [] end)

      assert Billing.customer_meter_values(account, period_start, period_end, include_qa: true) == []
    end
  end

  describe "report_meter_event/5" do
    test "stamps the event inside its own usage window under a period-specific identifier" do
      customer_id = "customer-#{UUIDv7.generate()}"
      event_name = "runner_macos_compute_unit_milliseconds"
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      identifier =
        "#{customer_id}-#{event_name}-#{DateTime.to_unix(period_start)}-#{DateTime.to_unix(period_end)}"

      # One second before the half-open end, so the event lands in the
      # period the usage happened in rather than the one after it.
      timestamp = DateTime.to_unix(~U[2026-07-16 23:59:59.000000Z])

      expect(Stripe.Request, :make_request, fn %{
                                                 method: :post,
                                                 endpoint: "/v1/billing/meter_events",
                                                 headers: %{"Idempotency-Key" => ^identifier},
                                                 params: %{
                                                   event_name: ^event_name,
                                                   identifier: ^identifier,
                                                   timestamp: ^timestamp,
                                                   payload: %{
                                                     value: 750_125,
                                                     stripe_customer_id: ^customer_id
                                                   }
                                                 }
                                               } ->
        {:ok, %{id: "meter-event"}}
      end)

      assert {:ok, %{id: "meter-event"}} =
               Billing.report_meter_event(
                 customer_id,
                 event_name,
                 750_125,
                 period_start,
                 period_end,
                 ~U[2026-07-17 02:00:00.000000Z]
               )
    end

    test "never stamps an event in the future when the window is still open" do
      customer_id = "customer-#{UUIDv7.generate()}"
      # A window reported before it closes: the nightly run reports
      # yesterday, but a manual kick or a backfill can report today, and
      # Stripe rejects a future-dated meter event outright.
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      reported_at = ~U[2026-07-16 15:10:00.000000Z]
      reported_at_unix = DateTime.to_unix(reported_at)

      expect(Stripe.Request, :make_request, fn %{params: %{timestamp: ^reported_at_unix}} ->
        {:ok, %{id: "meter-event"}}
      end)

      assert {:ok, %{id: "meter-event"}} =
               Billing.report_meter_event(
                 customer_id,
                 "runner_macos_compute_unit_milliseconds",
                 6_000,
                 period_start,
                 period_end,
                 reported_at
               )
    end

    test "stamps every retry identically so the idempotency key stays valid" do
      customer_id = "customer-#{UUIDv7.generate()}"
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      reported_at = ~U[2026-07-16 15:10:00.000000Z]

      # Stripe rejects a reused idempotency key whose parameters changed,
      # and the key covers only the customer, meter, and period. Reading
      # the clock per attempt would therefore break every retry of a
      # window that was still open when it was first reported.
      parent = self()

      stub(Stripe.Request, :make_request, fn %{params: %{timestamp: ts}} ->
        send(parent, {:timestamp, ts})
        {:ok, %{id: "meter-event"}}
      end)

      for _attempt <- 1..2 do
        assert {:ok, _} =
                 Billing.report_meter_event(
                   customer_id,
                   "runner_macos_compute_unit_milliseconds",
                   6_000,
                   period_start,
                   period_end,
                   reported_at
                 )
      end

      assert_received {:timestamp, first}
      assert_received {:timestamp, second}
      assert first == second
    end

    test "treats a duplicate rejection as already delivered" do
      customer_id = "customer-#{UUIDv7.generate()}"

      stub(Stripe.Request, :make_request, fn _ ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :invalid_request_error,
           message: "An event with identifier `abc` already exists."
         }}
      end)

      assert {:ok, :already_reported} =
               Billing.report_meter_event(
                 customer_id,
                 "runner_macos_compute_unit_milliseconds",
                 750_125,
                 ~U[2026-07-16 00:00:00.000000Z],
                 ~U[2026-07-17 00:00:00.000000Z],
                 ~U[2026-07-17 02:00:00.000000Z]
               )
    end

    test "keeps unrelated Stripe errors as errors" do
      customer_id = "customer-#{UUIDv7.generate()}"

      stub(Stripe.Request, :make_request, fn _ ->
        {:error,
         %Stripe.Error{
           source: :stripe,
           code: :invalid_request_error,
           message: "No such meter: `runner_macos_compute_unit_milliseconds`."
         }}
      end)

      assert {:error, %Stripe.Error{}} =
               Billing.report_meter_event(
                 customer_id,
                 "runner_macos_compute_unit_milliseconds",
                 750_125,
                 ~U[2026-07-16 00:00:00.000000Z],
                 ~U[2026-07-17 00:00:00.000000Z],
                 ~U[2026-07-17 02:00:00.000000Z]
               )
    end
  end

  describe "usage_windows/3" do
    setup do
      customer_id = "customer-#{UUIDv7.generate()}"
      %{account: account} = AccountsFixtures.user_fixture(customer_id: customer_id)

      %{account: account}
    end

    test "returns the whole window when the account has no subscription at all", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      assert Billing.usage_windows(account, period_start, period_end) == {:ok, [{period_start, period_end}]}
    end

    test "splits the window at a renewal that falls inside it", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      boundary = ~U[2026-07-16 09:30:00Z]

      subscription = subscription_with_stripe(account, %{current_period_start: DateTime.to_unix(boundary)})

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, boundary},
                  {boundary, period_end}
                ]}

      assert subscription.status == "active"
    end

    test "keeps the window whole when the renewal falls outside it", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      subscription_with_stripe(account, %{current_period_start: DateTime.to_unix(~U[2026-07-10 09:30:00Z])})

      assert Billing.usage_windows(account, period_start, period_end) == {:ok, [{period_start, period_end}]}
    end

    test "splits the window at a scheduled cancellation inside it", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      cancel_at = ~U[2026-07-16 14:00:00Z]

      subscription_with_stripe(account, %{
        current_period_start: DateTime.to_unix(~U[2026-06-16 14:00:00Z]),
        cancel_at: DateTime.to_unix(cancel_at)
      })

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, cancel_at},
                  {cancel_at, period_end}
                ]}
    end

    test "splits the window at the end of a subscription that has already been canceled", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      ended_at = ~U[2026-07-16 14:00:00Z]

      subscription_with_stripe(
        account,
        %{
          current_period_start: DateTime.to_unix(~U[2026-06-16 14:00:00Z]),
          cancel_at: DateTime.to_unix(ended_at),
          ended_at: DateTime.to_unix(ended_at)
        },
        status: "canceled"
      )

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, ended_at},
                  {ended_at, period_end}
                ]}
    end

    test "splits at both a renewal and a cancellation falling inside the window", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      renewal = ~U[2026-07-16 06:00:00Z]
      cancel_at = ~U[2026-07-16 18:00:00Z]

      subscription_with_stripe(account, %{
        current_period_start: DateTime.to_unix(renewal),
        cancel_at: DateTime.to_unix(cancel_at)
      })

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, renewal},
                  {renewal, cancel_at},
                  {cancel_at, period_end}
                ]}
    end

    test "errors instead of guessing when Stripe can't be reached", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      BillingFixtures.subscription_fixture(account_id: account.id)

      error = %Stripe.Error{source: :network, code: :network_code, message: "boom"}

      stub(Stripe.Subscription, :retrieve, fn _ -> {:error, error} end)

      assert Billing.usage_windows(account, period_start, period_end) == {:error, error}
    end

    test "splits the window where a runner trial ended inside it", %{account: account} do
      # The day a trial is cancelled is reported as one event stamped at
      # the day's end, which postdates the runner item the cancellation
      # adds — so Stripe billed the whole day, including the minutes the
      # trial still covered. Splitting puts those in an event of their
      # own, stamped before the item existed.
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      trial_end = ~U[2026-07-16 11:15:00Z]

      account = runner_trial_ended(account, trial_end)
      subscription_with_stripe(account, %{current_period_start: DateTime.to_unix(~U[2026-07-01 00:00:00Z])})

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, trial_end},
                  {trial_end, period_end}
                ]}
    end

    test "keeps the window whole when the trial ended outside it", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]

      account = runner_trial_ended(account, ~U[2026-07-12 11:15:00Z])
      subscription_with_stripe(account, %{current_period_start: DateTime.to_unix(~U[2026-07-01 00:00:00Z])})

      assert Billing.usage_windows(account, period_start, period_end) == {:ok, [{period_start, period_end}]}
    end

    test "splits at a trial end and a renewal falling in the same window", %{account: account} do
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      renewal = ~U[2026-07-16 06:00:00Z]
      trial_end = ~U[2026-07-16 18:00:00Z]

      account = runner_trial_ended(account, trial_end)
      subscription_with_stripe(account, %{current_period_start: DateTime.to_unix(renewal)})

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, renewal},
                  {renewal, trial_end},
                  {trial_end, period_end}
                ]}
    end

    test "splits at a trial end for an account with no subscription", %{account: account} do
      # Nothing is invoiced for such an account either way, but the split
      # is the same one the reporting path takes everywhere else, and a
      # boundary that appears only for subscribers is a boundary that has
      # to be reasoned about twice.
      period_start = ~U[2026-07-16 00:00:00.000000Z]
      period_end = ~U[2026-07-17 00:00:00.000000Z]
      trial_end = ~U[2026-07-16 11:15:00Z]

      account = runner_trial_ended(account, trial_end)

      assert Billing.usage_windows(account, period_start, period_end) ==
               {:ok,
                [
                  {period_start, trial_end},
                  {trial_end, period_end}
                ]}
    end

    defp runner_trial_ended(account, at) do
      account
      |> Ecto.Changeset.change(
        runner_trial_started_at: at |> DateTime.add(-30, :day) |> DateTime.truncate(:second),
        runner_trial_ended_at: DateTime.truncate(at, :second)
      )
      |> Repo.update!()
    end

    defp subscription_with_stripe(account, stripe_attrs, opts \\ []) do
      subscription_id = "sub-#{UUIDv7.generate()}"

      subscription =
        BillingFixtures.subscription_fixture([account_id: account.id, subscription_id: subscription_id] ++ opts)

      stub(Stripe.Subscription, :retrieve, fn ^subscription_id -> {:ok, stripe_attrs} end)

      subscription
    end
  end

  describe "get_customer_by_id/1" do
    test "returns the customer when it exists" do
      # Given
      customer_id = "customer_id"
      email = "customer_email"

      stub(Stripe.Customer, :retrieve, fn ^customer_id ->
        {:ok, %Stripe.Customer{id: customer_id, email: email}}
      end)

      # When
      customer = Billing.get_customer_by_id(customer_id)

      # Then
      assert customer == %Customer{
               id: customer_id,
               email: email
             }
    end
  end

  describe "get_payment_method_by_id/1" do
    test "returns the payment method when it exists" do
      # Given
      payment_method_id = "payment_method_id"

      card = %Stripe.Card{
        brand: "visa",
        last4: "4242",
        exp_month: 12,
        exp_year: 2022
      }

      stub(Stripe.PaymentMethod, :retrieve, fn ^payment_method_id ->
        {:ok,
         %Stripe.PaymentMethod{
           id: payment_method_id,
           billing_details: %{
             name: "Carl"
           },
           card: card,
           type: "card"
         }}
      end)

      # When
      payment_method = Billing.get_payment_method_by_id(payment_method_id)

      # Then
      assert payment_method == %PaymentMethod{
               id: payment_method_id,
               type: "card",
               card: %Card{
                 cardholder_name: "Carl",
                 brand: "visa",
                 last4: "4242",
                 exp_month: 12,
                 exp_year: 2022
               }
             }
    end
  end

  describe "customer_llm_token_usage/3" do
    test "sums only token usage in the supplied period for the given customer" do
      # Given
      period_start = ~U[2025-01-01 00:00:00Z]
      period_end = ~U[2025-01-02 00:00:00Z]

      org = AccountsFixtures.organization_fixture()
      account = Repo.get_by!(Account, organization_id: org.id)
      account = Repo.update!(Account.billing_changeset(account, %{customer_id: "cust_" <> UUIDv7.generate()}))

      other_org = AccountsFixtures.organization_fixture()
      other_account = Repo.get_by!(Account, organization_id: other_org.id)

      other_account =
        Repo.update!(Account.billing_changeset(other_account, %{customer_id: "cust_" <> UUIDv7.generate()}))

      # Yesterday usage for target account (should be included)
      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 100,
          output_tokens: 50,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: account.id,
          timestamp: ~U[2025-01-01 08:00:00Z]
        })

      # Usage exactly at the next period boundary is excluded.
      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 200,
          output_tokens: 100,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: account.id,
          timestamp: period_end
        })

      # Yesterday usage for another account (excluded by customer_id)
      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 300,
          output_tokens: 150,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: other_account.id,
          timestamp: ~U[2025-01-01 10:00:00Z]
        })

      # When
      {input, output} = Billing.customer_llm_token_usage(account.customer_id, period_start, period_end)

      # Then
      assert {input, output} == {100, 50}
    end
  end

  describe "get_current_active_subscription/1" do
    test "gets the current active subscription" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id)

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == subscription
    end

    test "returns the most recent active subscription when there are multiple subscriptions cancelled and one active" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id)
      BillingFixtures.subscription_fixture(account_id: account.id, status: "canceled")
      BillingFixtures.subscription_fixture(status: "canceled")

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == subscription
    end

    test "gets the latest active subscription if there are mutliple active subscriptions" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        inserted_at: ~N[2021-01-01 00:00:00]
      )

      subscription =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          inserted_at: ~N[2021-01-01 01:00:00]
        )

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == subscription
    end

    test "keeps returning the subscription while its renewal payment is being retried" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id, status: "past_due")

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == subscription
    end

    test "returns nil once the subscription is unpaid" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      for status <- ~w(unpaid incomplete incomplete_expired paused) do
        BillingFixtures.subscription_fixture(account_id: account.id, status: status)
      end

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == nil
    end

    test "returns nil if only a canceled subscription exists for a given account" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      BillingFixtures.subscription_fixture(account_id: account.id, status: "canceled")

      # When
      got = Billing.get_current_active_subscription(account)

      # Then
      assert got == nil
    end
  end

  describe "effective_plan/1" do
    test "returns Air when an organization account has no active subscription" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      assert Billing.effective_plan(account) == :air
    end

    test "returns the active subscription plan for a personal account" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      BillingFixtures.subscription_fixture(account_id: user.account.id, plan: :pro)

      assert Billing.effective_plan(user.account) == :pro
    end

    test "keeps the plan of a past due subscription" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "past_due")

      assert Billing.effective_plan(account) == :pro
      assert Billing.effective_plan(%{account | subscriptions: [subscription]}) == :pro
    end

    test "returns Air for an unpaid subscription" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "unpaid")

      assert Billing.effective_plan(account) == :air
      assert Billing.effective_plan(%{account | subscriptions: [subscription]}) == :air
    end

    test "ignores inactive subscriptions" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise, status: "canceled")

      assert Billing.effective_plan(account) == :air
    end

    test "uses the latest active or trialing preloaded subscription" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      older =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :pro,
          inserted_at: ~N[2026-01-31 23:59:59]
        )

      newer =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :enterprise,
          status: "trialing",
          inserted_at: ~N[2026-02-01 00:00:00]
        )

      canceled =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :air,
          status: "canceled",
          inserted_at: ~N[2026-02-02 00:00:00]
        )

      account = %{account | subscriptions: [older, newer, canceled]}

      assert Billing.effective_plan(account) == :enterprise
    end

    test "returns Air when preloaded subscriptions contain no active subscription" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)

      canceled =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :enterprise,
          status: "canceled"
        )

      account = %{account | subscriptions: [canceled]}

      assert Billing.effective_plan(account) == :air
    end

    test "uses the subscription identifier to break preloaded timestamp ties" do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      inserted_at = ~N[2026-02-01 00:00:00]

      older =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :pro,
          inserted_at: inserted_at
        )

      newer =
        BillingFixtures.subscription_fixture(
          account_id: account.id,
          plan: :enterprise,
          inserted_at: inserted_at
        )

      account = %{account | subscriptions: [older, newer]}

      assert Billing.effective_plan(account) == :enterprise
    end
  end

  describe "cache_access_blocked?/1" do
    test "gates an Air account on the cache allowances" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      under = %{account | current_month_cache_egress_megabytes: 99_999, current_month_cache_requests: 999_999}

      refute Billing.cache_access_blocked?(under)
      assert Billing.cache_access_blocked?(%{under | current_month_cache_egress_megabytes: 100_000})
      assert Billing.cache_access_blocked?(%{under | current_month_cache_requests: 1_000_000})
    end

    test "reads cache counters the nightly refresh has not written yet as unused" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      refute Billing.cache_access_blocked?(%{
               account
               | current_month_cache_egress_megabytes: nil,
                 current_month_cache_requests: nil
             })
    end

    test "returns true when the account is on Air and has reached an allowance" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      account = with_cache_usage(account, 100_000, 0)

      assert Billing.cache_access_blocked?(account)
      assert Billing.cache_blocked_account_ids([account]) == MapSet.new([account.id])
    end

    test "returns false when the account is on a paid plan and over an allowance" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      account = with_cache_usage(account, 1_000_000, 0)

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      refute Billing.cache_access_blocked?(account)
      assert Billing.cache_blocked_account_ids([account]) == MapSet.new()
    end

    test "returns false when the paid subscription is still trialing" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      account = with_cache_usage(account, 1_000_000, 0)

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "trialing")

      refute Billing.cache_access_blocked?(account)
    end

    test "returns false while a paid subscription's renewal payment is being retried" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      account = with_cache_usage(account, 1_000_000, 0)

      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro, status: "past_due")

      refute Billing.cache_access_blocked?(account)
      assert Billing.cache_blocked_account_ids([account]) == MapSet.new()
    end

    test "never blocks an account on a runner trial, and blocks it again once the trial ends" do
      now = DateTime.truncate(DateTime.utc_now(), :second)
      %{account: on_air} = AccountsFixtures.user_fixture(preload: [:account])
      on_air = with_cache_usage(on_air, 100_000, 1_000_000)
      %{account: on_trial} = AccountsFixtures.user_fixture(preload: [:account])
      on_trial = on_trial |> with_cache_usage(100_000, 1_000_000) |> Map.put(:runner_trial_started_at, now)

      refute Billing.over_free_tier?(on_trial)
      refute Billing.cache_access_blocked?(on_trial)
      assert Billing.cache_blocked_account_ids([on_trial, on_air]) == MapSet.new([on_air.id])
      assert Billing.cache_access_blocked?(%{on_trial | runner_trial_ended_at: now})
    end

    test "returns true when the only subscription has lapsed and the account is over an allowance" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      account = with_cache_usage(account, 0, 2_000_000)

      BillingFixtures.subscription_fixture(
        account_id: account.id,
        plan: :enterprise,
        status: "canceled"
      )

      assert Billing.cache_access_blocked?(account)
    end
  end

  describe "reset_free_tier/1" do
    test "zeroes the counters so the account is no longer blocked" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      account = with_cache_usage(account, 150_000, 2_000_000)

      assert Billing.cache_access_blocked?(account)

      {:ok, account} = Billing.reset_free_tier(account)

      assert {account.current_month_cache_egress_megabytes, account.current_month_cache_requests} == {0, 0}
      refute Billing.cache_access_blocked?(Repo.preload(account, :subscriptions))
    end

    test "moves the counting window forward so the nightly recount does not undo it" do
      # Given
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      before = DateTime.utc_now() |> DateTime.add(-1, :second) |> DateTime.truncate(:second)

      # When
      {:ok, account} = Billing.reset_free_tier(account)

      # Then
      assert DateTime.after?(account.free_tier_reset_at, before)
    end
  end

  describe "start_open_source_plan/1" do
    setup do
      stub(Environment, :stripe_prices, fn ->
        %{
          "open_source" => %{
            "usage" => ["open_source.usage"],
            "flat_monthly" => ["open_source.flat.monthly"]
          },
          "runners" => %{"runner_macos_minutes" => "runner.macos"},
          "usage_meters" => %{"passing_test_cases" => "meter.passing_test_cases"}
        }
      end)

      :ok
    end

    test "creates a customer and a subscription carrying only the open source prices" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: nil)
      account = Accounts.get_account_from_user(user)

      expect(Stripe.Customer, :create, fn _ -> {:ok, %Stripe.Customer{id: "cus_open_source"}} end)

      expect(Stripe.Subscription, :create, fn %{
                                                customer: "cus_open_source",
                                                items: [
                                                  %{price: "open_source.flat.monthly"},
                                                  %{price: "open_source.usage"}
                                                ]
                                              } = params ->
        assert map_size(params) == 2

        {:ok,
         %{
           id: "sub_open_source",
           status: "active",
           customer: "cus_open_source",
           default_payment_method: nil,
           items: %{
             data: [
               %{price: %{id: "open_source.flat.monthly"}},
               %{price: %{id: "open_source.usage"}}
             ]
           }
         }}
      end)

      # When
      {:ok, stripe_sub} = Billing.start_open_source_plan(account)

      # Then
      assert stripe_sub.id == "sub_open_source"

      assert %{plan: :open_source, status: "active", subscription_id: "sub_open_source"} =
               Billing.get_current_active_subscription(account)
    end

    test "refuses an account that already has a live subscription" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      reject(&Stripe.Subscription.create/1)

      # When / Then
      assert {:error, :subscription_exists} = Billing.start_open_source_plan(account)
      assert %{plan: :pro} = Billing.get_current_active_subscription(account)
    end
  end

  describe "upgrade_to_enterprise/2" do
    test "creates an invoice-billed subscription and updates the customer when no sub exists" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      expect(Stripe.Customer, :update, fn "customer_id",
                                          %{
                                            name: "Acme",
                                            email: "billing@acme.test",
                                            address: %{line1: "1 Market St", country: "US"}
                                          } ->
        {:ok, %Stripe.Customer{id: "customer_id"}}
      end)

      expect(Stripe.Subscription, :create, fn %{
                                                customer: "customer_id",
                                                items: [
                                                  %{price: "enterprise.usage"},
                                                  %{price: "enterprise.flat.monthly", quantity: 0}
                                                ],
                                                collection_method: "send_invoice",
                                                days_until_due: 30
                                              } ->
        {:ok,
         %{
           id: "sub_new",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly"}}]}
         }}
      end)

      # When
      {:ok, stripe_sub} =
        Billing.upgrade_to_enterprise(account, %{
          name: "Acme",
          billing_email: "billing@acme.test",
          cadence: "monthly",
          address: %{line1: "1 Market St", country: "US"}
        })

      # Then — Stripe returned the new subscription AND our local row is in sync.
      assert stripe_sub.id == "sub_new"
      assert %{plan: :enterprise, status: "active"} = Billing.get_current_active_subscription(account)
    end

    test "switches an existing subscription's items and flips it to invoice billing" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: "sub_existing", plan: :pro)

      stub(Stripe.Customer, :update, fn _, _ -> {:ok, %Stripe.Customer{id: "customer_id"}} end)

      stub(Stripe.Subscription, :retrieve, fn "sub_existing" ->
        {:ok,
         %Stripe.Subscription{
           items: %{data: [%{id: "pro.flat.monthly"}, %{id: "pro.usage"}]}
         }}
      end)

      expect(Stripe.Subscription, :update, fn "sub_existing",
                                              %{
                                                items: [
                                                  %{id: "pro.flat.monthly", deleted: true},
                                                  %{id: "pro.usage", deleted: true},
                                                  %{price: "enterprise.usage"},
                                                  %{price: "enterprise.flat.monthly", quantity: 0}
                                                ],
                                                cancel_at_period_end: false,
                                                collection_method: "send_invoice",
                                                days_until_due: 30
                                              } ->
        {:ok,
         %{
           id: "sub_existing",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly"}}]}
         }}
      end)

      # When — a caller still asking for yearly gets monthly anyway. The
      # yearly price is being retired, and enterprises are invoiced off
      # to the side rather than through it.
      {:ok, _} =
        Billing.upgrade_to_enterprise(account, %{
          name: "Acme",
          billing_email: "billing@acme.test",
          cadence: "yearly",
          address: %{line1: "1 Market St", country: "US"}
        })

      # Then
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end

    test "picks the enterprise price matching the customer's currency when several are configured" do
      # Given — a customer pinned to USD on Stripe, and both a USD and an EUR
      # enterprise price configured. The old code always used the first entry
      # and Stripe rejected the sub with a currency mismatch.
      stub(Environment, :stripe_prices, fn ->
        %{
          "enterprise" => %{
            "flat_monthly" => ["enterprise.flat.monthly.eur", "enterprise.flat.monthly.usd"]
          }
        }
      end)

      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      stub(Stripe.Customer, :retrieve, fn "customer_id" ->
        {:ok, %Stripe.Customer{id: "customer_id", currency: "usd"}}
      end)

      stub(Stripe.Price, :retrieve, fn
        "enterprise.flat.monthly.eur" -> {:ok, %{currency: "eur"}}
        "enterprise.flat.monthly.usd" -> {:ok, %{currency: "usd"}}
      end)

      expect(Stripe.Subscription, :create, fn %{
                                                customer: "customer_id",
                                                items: [%{price: "enterprise.flat.monthly.usd", quantity: 0}],
                                                collection_method: "send_invoice",
                                                days_until_due: 30
                                              } ->
        {:ok,
         %{
           id: "sub_new",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly.usd"}}]}
         }}
      end)

      # When
      {:ok, _} = Billing.upgrade_to_enterprise(account, %{cadence: "monthly"})

      # Then
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end

    test "falls back to the enterprise price matching runner/usage currency when the customer has no currency yet" do
      # Given — a brand-new Stripe customer whose currency isn't pinned yet
      # (Stripe returns nil until the first invoice) and a fixed-currency USD
      # runner price already in the subscription. Stripe rejects the whole
      # subscription unless every item shares a currency, so the enterprise
      # flat price has to be the USD one even though the EUR variant is first
      # in config order.
      stub(Environment, :stripe_prices, fn ->
        %{
          "enterprise" => %{
            "flat_monthly" => ["enterprise.flat.monthly.eur", "enterprise.flat.monthly.usd"]
          },
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos.usd"}
        }
      end)

      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      stub(Stripe.Customer, :retrieve, fn "customer_id" ->
        {:ok, %Stripe.Customer{id: "customer_id", currency: nil}}
      end)

      stub(Stripe.Price, :retrieve, fn
        "runner.macos.usd" -> {:ok, %{currency: "usd"}}
        "enterprise.flat.monthly.eur" -> {:ok, %{currency: "eur"}}
        "enterprise.flat.monthly.usd" -> {:ok, %{currency: "usd"}}
      end)

      expect(Stripe.Subscription, :create, fn %{
                                                items: [
                                                  %{price: "runner.macos.usd"},
                                                  %{price: "enterprise.flat.monthly.usd", quantity: 0}
                                                ]
                                              } = _args ->
        {:ok,
         %{
           id: "sub_new",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly.usd"}}]}
         }}
      end)

      # When
      {:ok, _} = Billing.upgrade_to_enterprise(account, %{cadence: "monthly"})

      # Then
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end

    test "falls back to the first enterprise price when nothing pins the currency" do
      # Given — no customer currency and no fixed-currency items in the
      # subscription (no runner or usage prices configured). Nothing forces a
      # currency, so the first candidate wins and Stripe pins the currency
      # from that first invoice.
      stub(Environment, :stripe_prices, fn ->
        %{
          "enterprise" => %{
            "flat_monthly" => ["enterprise.flat.monthly.eur", "enterprise.flat.monthly.usd"]
          }
        }
      end)

      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      stub(Stripe.Customer, :retrieve, fn "customer_id" ->
        {:ok, %Stripe.Customer{id: "customer_id", currency: nil}}
      end)

      reject(&Stripe.Price.retrieve/1)

      expect(Stripe.Subscription, :create, fn %{
                                                items: [%{price: "enterprise.flat.monthly.eur", quantity: 0}]
                                              } = _args ->
        {:ok,
         %{
           id: "sub_new",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly.eur"}}]}
         }}
      end)

      # When
      {:ok, _} = Billing.upgrade_to_enterprise(account, %{cadence: "monthly"})

      # Then
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end

    test "skips the Stripe customer update when params don't include an address" do
      # Given — a customer with full billing details on file; the one-click
      # path should create the subscription without re-updating the customer.
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)

      reject(&Stripe.Customer.update/2)

      expect(Stripe.Subscription, :create, fn _args ->
        {:ok,
         %{
           id: "sub_new",
           status: "active",
           customer: "customer_id",
           default_payment_method: nil,
           items: %{data: [%{price: %{id: "enterprise.flat.monthly"}}]}
         }}
      end)

      # When
      {:ok, _} = Billing.upgrade_to_enterprise(account, %{cadence: "monthly"})

      # Then — Mimic's `reject` asserts Stripe.Customer.update was never called.
      assert %{plan: :enterprise} = Billing.get_current_active_subscription(account)
    end
  end

  describe "cancel_subscription_at_period_end/1" do
    test "flags the Stripe subscription to cancel at period end" do
      # Given
      user = AccountsFixtures.user_fixture(customer_id: "customer_id")
      account = Accounts.get_account_from_user(user)
      subscription = BillingFixtures.subscription_fixture(account_id: account.id, subscription_id: "sub_cancel_me")

      expect(Stripe.Subscription, :update, fn "sub_cancel_me", %{cancel_at_period_end: true} ->
        {:ok, %{id: "sub_cancel_me", cancel_at_period_end: true}}
      end)

      # When
      {:ok, updated} = Billing.cancel_subscription_at_period_end(subscription)

      # Then
      assert updated.cancel_at_period_end
    end
  end

  describe "stopping the renewal of a deleted account's subscriptions" do
    test "deleting an organization or a person ends their live subscriptions with the billing period" do
      delete_organization = fn user ->
        {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
        Accounts.delete_organization!(organization)
      end

      for delete <- [delete_organization, &Accounts.delete_user/1] do
        user = AccountsFixtures.user_fixture(preload: [:account])
        live = "sub_#{System.unique_integer([:positive])}"
        BillingFixtures.subscription_fixture(account_id: user.account.id, subscription_id: live, status: "past_due")
        ended = BillingFixtures.subscription_fixture(account_id: user.account.id, status: "canceled")

        delete.(user)

        assert_enqueued(worker: CancelSubscriptionWorker, args: %{subscription_id: live})
        refute_enqueued(worker: CancelSubscriptionWorker, args: %{subscription_id: ended.subscription_id})
      end
    end

    test "releases a schedule that manages the subscription first" do
      expect(Stripe.Subscription, :retrieve, fn "sub_1" ->
        {:ok, %{id: "sub_1", status: "active", cancel_at_period_end: false, schedule: "sched_1"}}
      end)

      expect(Stripe.SubscriptionSchedule, :release, fn "sched_1" -> {:ok, %{id: "sched_1"}} end)
      expect(Stripe.Subscription, :update, fn "sub_1", %{cancel_at_period_end: true} -> {:ok, %{id: "sub_1"}} end)

      assert :ok = perform_job(CancelSubscriptionWorker, %{subscription_id: "sub_1"})
    end

    test "leaves ended and unknown subscriptions alone, and retries when Stripe fails" do
      reject(&Stripe.Subscription.update/2)
      failure = %Stripe.Error{source: :stripe, code: :api_error, message: "down", extra: %{http_status: 500}}
      missing = %Stripe.Error{source: :stripe, code: :invalid_request_error, message: "gone", extra: %{http_status: 404}}

      for {answer, result} <- [
            {{:ok, %{id: "sub_1", status: "canceled"}}, :ok},
            {{:error, missing}, :ok},
            {{:error, failure}, {:error, failure}}
          ] do
        expect(Stripe.Subscription, :retrieve, fn "sub_1" -> answer end)
        assert perform_job(CancelSubscriptionWorker, %{subscription_id: "sub_1"}) == result
      end
    end
  end

  describe "cancel_air_subscriptions/1" do
    setup do
      stub(Environment, :stripe_prices, fn ->
        %{
          "air" => %{"usage" => ["air.usage"], "flat_monthly" => ["air.flat.monthly"]},
          "pro" => %{"usage" => ["pro.usage"], "flat_monthly" => ["pro.flat.monthly"]},
          "runners" => %{"runner_macos_compute_unit_milliseconds" => "runner.macos"},
          "runner_prepaid_minutes" => "runner.prepaid"
        }
      end)

      for {plan, subscription_id, status} <- [
            {:air, "sub_air", "active"},
            {:air, "sub_air_with_prepaid", "active"},
            {:air, "sub_air_with_open_invoice", "active"},
            {:air, "sub_air_cancelled_in_stripe", "active"},
            {:air, "sub_air_past_due", "past_due"},
            {:pro, "sub_pro", "active"}
          ] do
        BillingFixtures.subscription_fixture(
          account_id: AccountsFixtures.user_fixture(preload: [:account]).account.id,
          plan: plan,
          subscription_id: subscription_id,
          status: status
        )
      end

      free_air = ["air.usage", "runner.macos", "air.flat.monthly"]

      stub(Stripe.Subscription, :retrieve, fn
        "sub_air" -> {:ok, stripe_subscription("active", free_air)}
        "sub_air_with_prepaid" -> {:ok, stripe_subscription("active", ["runner.prepaid" | free_air])}
        "sub_air_with_open_invoice" -> {:ok, %{stripe_subscription("active", free_air) | customer: "cus_owes"}}
        "sub_air_cancelled_in_stripe" -> {:ok, stripe_subscription("canceled", free_air)}
      end)

      stub(Stripe.Invoice, :list, fn
        %{customer: "cus_owes", status: "open"} -> {:ok, %Stripe.List{data: [%Stripe.Invoice{}]}}
        %{customer: _customer, status: "open"} -> {:ok, %Stripe.List{data: []}}
      end)

      :ok
    end

    test "only reports what it would do by default" do
      # Given
      reject(&Stripe.Subscription.cancel/2)

      # When
      got = Billing.cancel_air_subscriptions()

      # Then
      assert Map.new(got, &{&1.subscription_id, {&1.action, &1.result}}) == %{
               "sub_air" => {:cancel, :dry_run},
               "sub_air_with_prepaid" => {{:skip, {:unexpected_prices, ["runner.prepaid"]}}, :skipped},
               "sub_air_with_open_invoice" => {{:skip, :open_invoice}, :skipped},
               "sub_air_cancelled_in_stripe" => {{:skip, {:status, "canceled"}}, :skipped}
             }
    end

    test "cancels only the free air subscriptions, without a final invoice" do
      # Given
      expect(Stripe.Subscription, :cancel, fn "sub_air", %{invoice_now: false, prorate: false} ->
        {:ok, stripe_subscription("canceled", [])}
      end)

      # When
      got = Billing.cancel_air_subscriptions(dry_run: false)

      # Then
      assert got |> Enum.map(&{&1.subscription_id, &1.result}) |> Enum.sort() == [
               {"sub_air", :ok},
               {"sub_air_cancelled_in_stripe", :skipped},
               {"sub_air_with_open_invoice", :skipped},
               {"sub_air_with_prepaid", :skipped}
             ]
    end
  end

  defp pro_stripe_subscription(subscription_id, opts) do
    %Stripe.Subscription{
      id: subscription_id,
      status: "active",
      customer: "customer_id",
      cancel_at_period_end: Keyword.fetch!(opts, :cancel_at_period_end),
      items: %{data: [%{price: %{id: "pro.usage"}}, %{price: %{id: "pro.flat.monthly"}}]}
    }
  end

  defp stripe_subscription(status, price_ids) do
    %Stripe.Subscription{
      status: status,
      customer: "cus_air",
      items: %{data: Enum.map(price_ids, &%{id: "si_" <> &1, price: %{id: &1}})}
    }
  end

  defp with_cache_usage(account, egress_megabytes, requests) do
    account
    |> Ecto.Changeset.change(
      current_month_cache_egress_megabytes: egress_megabytes,
      current_month_cache_requests: requests
    )
    |> Repo.update!()
  end
end
