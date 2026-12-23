defmodule Tuist.Sandboxes.Workers.PruneEgressChangesWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Repo
  alias Tuist.Sandboxes.EgressChange
  alias Tuist.Sandboxes.Workers.PruneEgressChangesWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures

  test "deletes changes older than a year and keeps newer ones" do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    old = insert_change(account, 366)
    recent = insert_change(account, 364)

    assert :ok = PruneEgressChangesWorker.perform(%Oban.Job{})

    assert Repo.get(EgressChange, old.id) == nil
    assert Repo.get(EgressChange, recent.id)
  end

  defp insert_change(account, days_ago) do
    at = DateTime.utc_now() |> DateTime.add(-days_ago, :day) |> DateTime.truncate(:second)
    Repo.insert!(%EgressChange{account_id: account.id, action: :policy_created, inserted_at: at})
  end
end
