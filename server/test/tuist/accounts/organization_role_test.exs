defmodule Tuist.Accounts.OrganizationRoleTest do
  use ExUnit.Case, async: true

  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Authorization.Permissions

  defp role(preset) do
    permissions = preset |> Permissions.for_preset() |> Enum.to_list()
    %OrganizationRole{preset: preset, name: "Role", permissions: permissions, agent_permissions: permissions}
  end

  describe "update_changeset/2" do
    test "keeps every permission on the admin role" do
      assert OrganizationRole.update_changeset(role(:admin), %{agent_permissions: []}).valid?

      refute OrganizationRole.update_changeset(role(:admin), %{
               permissions: Permissions.keys() -- ["account:billing:write"],
               agent_permissions: []
             }).valid?
    end

    test "lets the user role gain admin permissions" do
      permissions = Enum.to_list(Permissions.for_preset(:user)) ++ ["account:billing:write"]

      assert OrganizationRole.update_changeset(role(:user), %{permissions: permissions}).valid?
    end

    test "refuses permissions on the user role that only admins hold" do
      user = role(:user)

      for key <-
            ~w(account:authentication:write account:workload_identities:write account:agent_integrations:write account:images:write account:luft:write) do
        changeset = OrganizationRole.update_changeset(user, %{permissions: [key | user.permissions]})
        assert {key, changeset.valid?} == {key, false}
        assert {message, _} = changeset.errors[:permissions]
        assert message =~ key
      end
    end

    test "lets the viewer role lose reads but not gain any permission it lacks by default" do
      viewer = role(:viewer)

      assert OrganizationRole.update_changeset(viewer, %{
               permissions: viewer.permissions -- ["project:builds:read"],
               agent_permissions: []
             }).valid?

      refute OrganizationRole.update_changeset(viewer, %{permissions: viewer.permissions ++ ["project:builds:write"]}).valid?
    end

    test "limits agents to what the role grants members, never organization deletion" do
      user = role(:user)

      refute OrganizationRole.update_changeset(user, %{agent_permissions: ["account:billing:write"]}).valid?

      refute OrganizationRole.update_changeset(role(:admin), %{agent_permissions: ["account:organization:delete"]}).valid?
      assert OrganizationRole.update_changeset(role(:admin), %{agent_permissions: ["account:billing:write"]}).valid?
    end

    test "stores keys sorted and without duplicates" do
      changeset =
        OrganizationRole.update_changeset(role(:user), %{
          permissions: ["project:runs:write", "project:builds:read", "project:runs:write"],
          agent_permissions: ["project:runs:write", "project:builds:read"]
        })

      assert Ecto.Changeset.get_change(changeset, :permissions) == ["project:builds:read", "project:runs:write"]
      assert Ecto.Changeset.get_change(changeset, :agent_permissions) == ["project:builds:read", "project:runs:write"]
    end

    test "refuses keys outside the catalog" do
      refute OrganizationRole.update_changeset(role(:user), %{permissions: ["account:unknown:write"]}).valid?
    end
  end
end
