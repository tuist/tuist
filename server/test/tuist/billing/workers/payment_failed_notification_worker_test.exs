defmodule Tuist.Billing.Workers.PaymentFailedNotificationWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Bamboo.Test

  alias Tuist.Accounts
  alias Tuist.Accounts.UserNotifier
  alias Tuist.Billing.Workers.PaymentFailedNotificationWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    organization = AccountsFixtures.organization_fixture(name: "acme-#{System.unique_integer([:positive])}")
    admin = AccountsFixtures.user_fixture(email: "admin-#{System.unique_integer([:positive])}@tuist.dev")
    Accounts.add_user_to_organization(admin, organization, role: :admin)

    args = %{
      invoice_id: "in_open",
      account_id: organization.account.id,
      user_id: admin.id
    }

    %{account: organization.account, admin: admin, args: args}
  end

  test "emails the admin that the payment failed and where to pay", %{
    account: account,
    admin: admin,
    args: args
  } do
    stub(Stripe.Invoice, :retrieve, fn "in_open" -> {:ok, %Stripe.Invoice{id: "in_open", status: "open"}} end)

    assert :ok = perform_job(PaymentFailedNotificationWorker, args)

    assert_email_delivered_with(
      to: [nil: admin.email],
      subject: "A payment for the Tuist subscription of #{account.name} failed",
      text_body: ~r{stays active while the payment is retried.*/#{account.name}/billing/pay}s
    )
  end

  # The retry window is a Stripe setting that can change, so the email makes no
  # promise about how long the plan is kept.
  test "promises no date or duration", %{account: account, admin: admin} do
    email = UserNotifier.payment_failed_email(admin, account)

    refute email.text_body =~ ~r{active until|\b\d+ (days?|weeks?)\b|\(UTC\)}i
  end

  test "a lookup outage retries, then checks whether payment succeeded before sending", %{args: args} do
    expect(Stripe.Invoice, :retrieve, fn "in_open" -> {:error, :timeout} end)
    expect(Stripe.Invoice, :retrieve, fn "in_open" -> {:ok, %Stripe.Invoice{status: "paid"}} end)
    reject(UserNotifier, :deliver_payment_failed_notification, 2)

    assert {:error, :invoice_lookup_failed} = perform_job(PaymentFailedNotificationWorker, args)
    assert :ok = perform_job(PaymentFailedNotificationWorker, args)
  end

  test "sends nothing once the invoice was paid", %{args: args} do
    stub(Stripe.Invoice, :retrieve, fn "in_open" -> {:ok, %Stripe.Invoice{id: "in_open", status: "paid"}} end)
    reject(UserNotifier, :deliver_payment_failed_notification, 2)

    assert :ok = perform_job(PaymentFailedNotificationWorker, args)
  end

  test "sends nothing to a user who is no longer an admin", %{account: account, args: args} do
    stub(Stripe.Invoice, :retrieve, fn "in_open" -> {:ok, %Stripe.Invoice{id: "in_open", status: "open"}} end)
    reject(UserNotifier, :deliver_payment_failed_notification, 2)
    outsider = AccountsFixtures.user_fixture()

    assert :ok = perform_job(PaymentFailedNotificationWorker, %{args | user_id: outsider.id, account_id: account.id})
  end

  test "returns delivery failures to Oban so the email is retried", %{args: args} do
    stub(Stripe.Invoice, :retrieve, fn "in_open" -> {:ok, %Stripe.Invoice{id: "in_open", status: "open"}} end)
    expect(UserNotifier, :deliver_payment_failed_notification, fn _user, _account -> {:error, :smtp_timeout} end)

    assert {:error, :smtp_timeout} = perform_job(PaymentFailedNotificationWorker, args)
  end
end
