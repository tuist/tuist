defmodule Tuist.Accounts.MembershipConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Accounts
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.Repo
  alias Tuist.SCIM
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

  for {change, role} <- [demotion: :admin, demotion: :user, removal: :admin, removal: :user] do
    test "accepting a #{role} invitation waits for its inviter's #{change} and is then refused" do
      :ok = Sandbox.checkout(Repo, sandbox: false)
      owner = user_fixture()
      inviter = user_fixture()
      invitee = user_fixture()
      organization = organization_fixture(creator: owner)

      try do
        Accounts.add_user_to_organization(inviter, organization, role: :admin)

        {:ok, invitation} =
          Accounts.invite_user_to_organization(invitee.email, %{inviter: inviter, to: organization, url: & &1},
            role: unquote(role)
          )

        accept = fn ->
          Accounts.accept_invitation(%{invitation: invitation, invitee: invitee, organization: organization})
        end

        {change, refusal} =
          case unquote(change) do
            :demotion ->
              {fn ->
                 {:ok, _} =
                   Accounts.update_user_role_in_organization(inviter, organization, :user, may_change_admins: true)
               end, :inviter_not_authorized}

            :removal ->
              {fn -> :ok = Accounts.remove_user_from_organization(inviter, organization, may_change_admins: true) end,
               :not_found}
          end

        assert [{:error, ^refusal}] = DatabaseRace.run(change, [accept])
        refute Accounts.belongs_to_organization?(invitee, organization)
      after
        Repo.delete_all(from(r in Role, where: r.resource_type == "Organization" and r.resource_id == ^organization.id))
        Repo.delete!(organization.account)
        Repo.delete!(organization)

        for user <- [owner, inviter, invitee] do
          Repo.delete!(user.account)
          Repo.delete!(user)
        end

        Sandbox.checkin(Repo)
      end
    end
  end

  for claimant <- [:owner, :inviter] do
    test "accepting an admin invitation doesn't deadlock with its #{claimant}'s claim of their account" do
      with_admin_invitation(fn %{organization: organization, invitee: invitee, invitation: invitation} = context ->
        accept = fn ->
          Accounts.accept_invitation(%{invitation: invitation, invitee: invitee, organization: organization})
        end

        # Holds the acceptance once it has checked the inviter.
        hold_membership = fn ->
          Repo.query!("SELECT pg_advisory_xact_lock($1::integer, $2::integer)", [invitee.id, organization.id])
        end

        {claim, _token} = claim(context[unquote(claimant)])
        assert [{:ok, _}, {:ok, _}] = DatabaseRace.run(hold_membership, [accept, claim])

        # The owner's claim also ends what was accepted before it.
        assert Accounts.belongs_to_organization?(invitee, organization) == (unquote(claimant) == :inviter)
      end)
    end
  end

  test "resending another admin's invitation doesn't deadlock with the resender's claim of their account" do
    with_admin_invitation(fn %{owner: owner, invitation: invitation} ->
      {claim, token} = claim(owner)

      # Holds the claim once it has the owner's row, before it deletes the invitation.
      hold_token = fn -> Repo.one!(from(t in UserToken, where: t.id == ^token.id, lock: "FOR UPDATE")) end

      resend = fn -> Accounts.resend_invitation(invitation, %{url: & &1, inviter: owner}) end

      assert [{:ok, _}, {:error, %Ecto.Changeset{errors: [token: _]}}] = DatabaseRace.run(hold_token, [claim, resend])
      assert {:error, :not_found} = Accounts.get_invitation_by_token(invitation.token)
    end)
  end

  for request <- [:provision, :role_change] do
    test "a SCIM #{request} racing the owner's claim doesn't add them back" do
      race_claim(unquote(request))
    end
  end

  defp claim(user) do
    {token, user_token} = UserToken.build_email_token(user, "reset_password")
    user_token = Repo.insert!(user_token)
    {fn -> Accounts.reset_user_password(token, %{"password" => "owner StrongP@ss 2038"}) end, user_token}
  end

  # The owner hasn't proved their address, and SCIM created the inviter, so a
  # password reset by either claims the account.
  defp with_admin_invitation(fun) do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    owner = user_fixture(confirmed_at: nil)
    invitee = user_fixture()
    organization = Organization |> Repo.get!(owner.account.organization_id) |> Repo.preload(:account)

    {:ok, inviter} =
      SCIM.provision_user(organization, %{user_name: "inviter-#{System.unique_integer([:positive])}@raced.example"})

    inviter = Repo.preload(inviter, :account)

    try do
      {:ok, _} = Accounts.update_user_role_in_organization(inviter, organization, :admin)

      {:ok, invitation} =
        Accounts.invite_user_to_organization(invitee.email, %{inviter: inviter, to: organization, url: & &1},
          role: :admin
        )

      fun.(%{owner: owner, inviter: inviter, invitee: invitee, organization: organization, invitation: invitation})
    after
      user_ids = Enum.map([owner, inviter, invitee], & &1.id)
      Repo.delete_all(from(j in Oban.Job, where: j.args["user_id"] in ^user_ids))
      Repo.delete_all(from(r in Role, where: r.resource_type == "Organization" and r.resource_id == ^organization.id))

      for user <- [owner, inviter, invitee] do
        Repo.delete!(user.account)
        Repo.delete!(user)
      end

      Repo.delete!(organization)
      Sandbox.checkin(Repo)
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
