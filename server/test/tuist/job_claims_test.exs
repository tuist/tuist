defmodule Tuist.JobClaimsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.JobClaims
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker

  defp changeset(account_id, opts \\ []), do: ProvisionOnDemandWorker.new(%{account_id: account_id}, opts)

  test "enqueues one job per key within the window" do
    assert {:ok, %Oban.Job{}} = JobClaims.insert(changeset(1), "k:1", 300)
    assert {:ok, :duplicate} = JobClaims.insert(changeset(1), "k:1", 300)
    assert {:ok, %Oban.Job{}} = JobClaims.insert(changeset(2), "k:2", 300)

    assert [%{args: %{"account_id" => 2}}, %{args: %{"account_id" => 1}}] =
             all_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "enqueues again once the claim has expired" do
    # The test's transaction pins now(), so a zero-second claim is expired
    # at once while a longer one is still held.
    assert {:ok, %Oban.Job{}} = JobClaims.insert(changeset(1), "k", 0)
    assert {:ok, %Oban.Job{}} = JobClaims.insert(changeset(1), "k", 300)
    assert {:ok, :duplicate} = JobClaims.insert(changeset(1), "k", 300)

    assert length(all_enqueued(worker: ProvisionOnDemandWorker)) == 2
  end

  test "keeps no claim when the job is not inserted" do
    assert {:error, %Ecto.Changeset{}} = JobClaims.insert(changeset(1, max_attempts: 0), "k", 300)
    assert {:ok, %Oban.Job{}} = JobClaims.insert(changeset(1), "k", 300)
  end
end
