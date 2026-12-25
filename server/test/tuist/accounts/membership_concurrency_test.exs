defmodule Tuist.Accounts.MembershipConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Accounts
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.Repo
  alias Tuist.SCIM
  alias TuistTestSupport.DatabaseRace

  test "renaming an account lets a concurrent sandbox reference its creator" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    owner = personal_user_fixture()

    try do
      Repo.transaction(fn ->
        assert {:ok, _} = Accounts.update_account(owner.account, %{name: "renamed-#{owner.id}"})

        # Admission can hold the account before the rename. Its creator FK
        # must still be able to take KEY SHARE without waiting on the rename.
        creator =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.one!(from(u in User, where: u.id == ^owner.id, lock: "FOR KEY SHARE NOWAIT", select: u.id))
            end)
          end)

        assert Task.await(creator) == owner.id
      end)
    after
      Repo.delete!(owner.account)
      Repo.delete!(owner)
      Sandbox.checkin(Repo)
    end
  end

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

  for request <- [:provision, :role_change] do
    test "a SCIM #{request} racing the owner's claim doesn't add them back" do
      race_claim(unquote(request))
    end
  end

  defp race_claim(request) do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    owner = user_fixture()
    organization = organization_fixture(creator: owner)

    {:ok, member} =
      SCIM.provision_user(organization, %{user_name: "raced-#{System.unique_integer([:positive])}@raced.example"})

    try do
      {operation, refusal} =
        case request do
          :provision ->
            {:ok, _} = SCIM.deactivate_user(organization, member.id)
            {fn -> SCIM.provision_user(organization, %{user_name: member.email}) end, {:error, :email_taken}}

          :role_change ->
            ops = [%{"op" => "add", "path" => "members", "value" => [%{"value" => to_string(member.id)}]}]

            {fn ->
               SCIM.patch_group(organization, "admins", ops)
               :done
             end, :done}
        end

      {token, user_token} = UserToken.build_email_token(member, "reset_password")
      Repo.insert!(user_token)

      assert [{:ok, _}, ^refusal] =
               DatabaseRace.run(fn -> Repo.one!(from(u in User, where: u.id == ^member.id, lock: "FOR UPDATE")) end, [
                 fn -> Accounts.reset_user_password(token, %{"password" => "owner StrongP@ss 2038"}) end,
                 operation
               ])

      refute Accounts.belongs_to_organization?(member, organization)
    after
      Repo.delete_all(from(j in Oban.Job, where: j.args["user_id"] == ^member.id))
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
