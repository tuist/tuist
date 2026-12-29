defmodule Tuist.Kura.Workers.ComputePlacementWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false

  import Mimic

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Kura.PlacementProposal
  alias Tuist.Kura.PlacementProposals
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Server
  alias Tuist.Kura.Workers.ComputePlacementWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures

  setup :set_mimic_from_context

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :dev?, fn -> false end)
    stub(Environment, :test?, fn -> false end)
    stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)

    :ok
  end

  test "applies the expansion beside the Linux compute within the automatic budget" do
    stub(Environment, :kura_placement_automatic_applies_per_day, fn -> %{"expand" => :unlimited} end)
    account = account_served_from_us_east()

    assert :ok = perform_job(ComputePlacementWorker, %{account_id: account.id})

    assert "eu-west" in PlacerRegions.serving_regions(account)
    assert PlacementProposals.open_proposal_for(account) == nil
  end

  test "leaves the proposal open for an operator when the budget is spent" do
    stub(Environment, :kura_placement_automatic_applies_per_day, fn -> %{"expand" => 0} end)
    account = account_served_from_us_east()

    assert :ok = perform_job(ComputePlacementWorker, %{account_id: account.id})

    assert %PlacementProposal{kind: :expand, to_region: "eu-west", status: :open} =
             PlacementProposals.open_proposal_for(account)

    refute "eu-west" in PlacerRegions.serving_regions(account)
  end

  defp account_served_from_us_east do
    account = Accounts.get_account_from_user(AccountsFixtures.user_fixture())
    BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

    %Server{}
    |> Server.create_changeset(%{
      account_id: account.id,
      region: "us-east",
      provisioner_node_ref: "kura-#{account.name}-us-east"
    })
    |> Repo.insert!()
    |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(), -60 * 86_400, :second))
    |> Repo.update!()

    account
  end
end
