defmodule Tuist.Accounts.MembershipConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Accounts
  alias Tuist.Accounts.Role
  alias Tuist.Repo
  alias TuistTestSupport.DatabaseRace

  test "concurrent enrollment creates one membership that can be changed and removed" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    owner = user_fixture()
    member = user_fixture()
    organization = organization_fixture(creator: owner)

    try do
      assert [:ok, :ok] =
               DatabaseRace.run(fn -> Repo.query!("LOCK TABLE roles IN SHARE MODE") end, [
                 fn -> Accounts.add_user_to_organization(member, organization) end,
                 fn -> Accounts.add_user_to_organization(member, organization) end
               ])

      assert %Role{name: "user"} = Accounts.get_user_role_in_organization(member, organization)
      assert {:ok, %Role{name: "viewer"}} = Accounts.update_user_role_in_organization(member, organization, :viewer)
      assert :ok = Accounts.remove_user_from_organization(member, organization)
      assert is_nil(Accounts.get_user_role_in_organization(member, organization))
    after
      Repo.delete_all(from(r in Role, where: r.resource_type == "Organization" and r.resource_id == ^organization.id))
      Repo.delete!(organization.account)
      Repo.delete!(organization)

      for user <- [owner, member] do
        Repo.delete!(user.account)
        Repo.delete!(user)
      end

      Sandbox.checkin(Repo)
    end
  end
end
