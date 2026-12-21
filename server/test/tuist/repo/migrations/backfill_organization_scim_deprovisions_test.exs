Code.require_file(
  Path.expand(
    "../../../../priv/repo/migrations/20261221110000_backfill_organization_scim_deprovisions.exs",
    __DIR__
  )
)

defmodule Tuist.Repo.Migrations.BackfillOrganizationSCIMDeprovisionsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts
  alias Tuist.Repo
  alias Tuist.Repo.Migrations.BackfillOrganizationSCIMDeprovisions, as: Migration
  alias Tuist.SCIM

  test "marks accounts an organization's SCIM created that no longer hold a role there" do
    org = organization_fixture()
    other_org = organization_fixture()

    # Deprovisioned before markers existed: the old code removed only the role.
    {:ok, removed} = SCIM.provision_user(org, %{user_name: "removed-#{System.unique_integer([:positive])}@example.com"})
    :ok = Accounts.remove_user_from_organization(Accounts.get_user_by_id(removed.id), org)

    # Still a member of the organization that created it.
    {:ok, member} = SCIM.provision_user(org, %{user_name: "member-#{System.unique_integer([:positive])}@example.com"})

    # Removed from the organization that created it, but a member elsewhere:
    # only the creating organization gets a marker.
    {:ok, moved} = SCIM.provision_user(org, %{user_name: "moved-#{System.unique_integer([:positive])}@example.com"})
    moved = Accounts.get_user_by_id(moved.id)
    :ok = Accounts.add_user_to_organization(moved, other_org)
    :ok = Accounts.remove_user_from_organization(moved, org)

    # Not created by SCIM and in no organization: nothing shows SCIM removed it.
    plain = user_fixture()

    assert %{num_rows: 2} = Repo.query!(Migration.backfill_statement())
    assert %{num_rows: 0} = Repo.query!(Migration.backfill_statement())

    assert markers() == MapSet.new([{org.id, removed.id}, {org.id, moved.id}])
    refute Enum.any?(markers(), fn {_org, user_id} -> user_id in [member.id, plain.id] end)

    # The marker keeps automatic enrollment out; an explicit grant clears it.
    refute Accounts.sso_automatically_enrolls?(org, Accounts.get_user_by_id(removed.id))
    :ok = Accounts.add_user_to_organization(Accounts.get_user_by_id(removed.id), org)
    refute MapSet.member?(markers(), {org.id, removed.id})
  end

  defp markers do
    from(d in "organization_scim_deprovisions", select: {d.organization_id, d.user_id})
    |> Repo.all()
    |> MapSet.new()
  end
end
