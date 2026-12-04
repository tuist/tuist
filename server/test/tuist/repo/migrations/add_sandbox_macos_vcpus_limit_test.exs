Code.require_file(
  Path.expand("../../../../priv/repo/migrations/20261201120000_add_sandbox_macos_vcpus_limit.exs", __DIR__)
)

defmodule Tuist.Repo.Migrations.AddSandboxMacosVcpusLimitTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Repo.Migrations.AddSandboxMacosVcpusLimit, as: Migration
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  test "raises live paid accounts to 48 and tuist to 128, keeping higher limits" do
    pro = paid(:pro, "active", 16)
    enterprise = paid(:enterprise, "past_due", 16)
    higher = paid(:pro, "active", 64)
    lapsed = paid(:pro, "canceled", 16)
    air = paid(:air, "active", 16)
    tuist = tuist_account()

    # Same SQL as the migration, in the sandbox transaction.
    # excellent_migrations:safety-assured-for-next-line operation_query
    Repo.query!(Migration.paid_statement())
    # excellent_migrations:safety-assured-for-next-line operation_query
    Repo.query!(Migration.tuist_statement())

    assert limit(pro) == 48
    assert limit(enterprise) == 48
    assert limit(higher) == 64
    assert limit(lapsed) == 16
    assert limit(air) == 16
    assert limit(tuist) == 128
  end

  defp paid(plan, status, macos_vcpus) do
    account = AccountsFixtures.account_fixture()
    BillingFixtures.subscription_fixture(account_id: account.id, plan: plan, status: status)
    set_limit(account, macos_vcpus)
    account
  end

  defp tuist_account do
    organization = AccountsFixtures.organization_fixture(name: "tuist")
    # excellent_migrations:safety-assured-for-next-line operation_get_by
    account = Repo.get_by!(Account, organization_id: organization.id)
    set_limit(account, 16)
    account
  end

  defp set_limit(account, macos_vcpus) do
    Account
    |> where([a], a.id == ^account.id)
    # excellent_migrations:safety-assured-for-next-line operation_update
    |> Repo.update_all(set: [sandbox_macos_vcpus_limit: macos_vcpus])
  end

  # excellent_migrations:safety-assured-for-next-line operation_reload
  defp limit(account), do: Repo.reload!(account).sandbox_macos_vcpus_limit
end
