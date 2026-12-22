Code.require_file(
  Path.expand("../../../../priv/repo/migrations/20261231236000_add_simulator_concurrency_limit.exs", __DIR__)
)

defmodule Tuist.Repo.Migrations.AddSimulatorConcurrencyLimitTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Repo.Migrations.AddSimulatorConcurrencyLimit, as: Migration
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  test "raises live paid accounts to 8 simulators, keeping higher limits and the free plan's 4" do
    pro = paid(:pro, "active", 4)
    enterprise = paid(:enterprise, "past_due", 4)
    higher = paid(:pro, "active", 12)
    lapsed = paid(:pro, "canceled", 4)
    air = paid(:air, "active", 4)

    # Same SQL as the migration, in the sandbox transaction.
    # excellent_migrations:safety-assured-for-next-line operation_query
    Repo.query!(Migration.paid_statement())

    assert limit(pro) == 8
    assert limit(enterprise) == 8
    assert limit(higher) == 12
    assert limit(lapsed) == 4
    assert limit(air) == 4
  end

  defp paid(plan, status, simulators) do
    account = AccountsFixtures.account_fixture()
    BillingFixtures.subscription_fixture(account_id: account.id, plan: plan, status: status)

    Account
    |> where([a], a.id == ^account.id)
    # excellent_migrations:safety-assured-for-next-line operation_update
    |> Repo.update_all(set: [simulator_concurrency_limit: simulators])

    account
  end

  # excellent_migrations:safety-assured-for-next-line operation_reload
  defp limit(account), do: Repo.reload!(account).simulator_concurrency_limit
end
