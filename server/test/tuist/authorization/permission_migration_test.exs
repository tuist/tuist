defmodule Tuist.Authorization.PermissionMigrationTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Ecto.Migration.Runner
  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Accounts.OrganizationRoleEvent
  alias Tuist.Authorization.PermissionMigration
  alias Tuist.Authorization.Permissions
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @migrations_path Path.expand("../../../priv/repo/migrations", __DIR__)
  @never_agent ~w(account:roles:write account:organization:delete)

  # What `20261228110000_create_organization_roles` seeded each row with. Frozen: never edit it to follow a catalog change. Write a
  # migration with `Tuist.Authorization.PermissionMigration` instead.
  @seeded_viewer ~w(
    account:cache:read account:organization:read account:remote_builds:read account:runners:read
    account:sandboxes:read account:usage:read project:admin:read project:alerts:read project:builds:read
    project:bundles:read project:cache:read project:dashboard:read project:notifications:subscribe
    project:previews:read project:runs:read project:runs:read_session project:tests:read
  )
  @seeded_user @seeded_viewer ++
                 ~w(
                   account:cache:write account:projects:create account:runners:interactive account:sandboxes:manage
                   account:sandboxes:write account:tokens:read project:builds:write project:bundles:delete
                   project:bundles:write project:cache:write project:previews:delete project:previews:write
                   project:runs:write project:tests:write
                 )
  @seeded_admin @seeded_user ++
                  ~w(
                    account:agent_integrations:write account:ai:write account:authentication:write
                    account:billing:read account:billing:write account:cache_settings:write
                    account:integrations:write account:invitations:read account:invitations:write
                    account:members:write account:organization:delete account:organization:write
                    account:remote_builds:write account:runners:write account:sandbox_settings:write
                    account:tokens:write account:webhooks:write account:workload_identities:write
                    project:admin:write project:alerts:write project:delete
                  )

  defmodule AddKey do
    @moduledoc false
    use Ecto.Migration

    def change, do: PermissionMigration.add_permission("account:aaa:read", [:admin, :user])
  end

  defmodule CopyKey do
    @moduledoc false
    use Ecto.Migration

    def change, do: PermissionMigration.copy_permission("project:runs:write", "project:zzz:write")
  end

  defmodule RemoveKey do
    @moduledoc false
    use Ecto.Migration

    def up, do: PermissionMigration.remove_permission("project:runs:write")
  end

  setup do
    organization = AccountsFixtures.organization_fixture()

    for {preset, keys} <- [admin: @seeded_admin, user: @seeded_user, viewer: @seeded_viewer] do
      set_permissions(organization, preset, Enum.sort(keys))
    end

    %{organization: organization}
  end

  test "rows seeded with the first catalog hold today's defaults after every catalog migration", %{
    organization: organization
  } do
    for path <- catalog_migrations() do
      [{module, _}] = Code.require_file(path) || [{module_in(path), nil}]
      direction = if function_exported?(module, :up, 0), do: :up, else: :change
      migrate(module, direction, :up)
    end

    for preset <- [:admin, :user, :viewer] do
      defaults = preset |> Permissions.for_preset() |> Enum.sort()

      assert {preset, permissions(organization, preset)} == {preset, {defaults, defaults -- @never_agent}},
             "the catalog in Tuist.Authorization.Permissions changed without a matching PermissionMigration"
    end
  end

  test "add_permission/2 adds the key to the given presets, edited rows included, and rolls back", %{
    organization: organization
  } do
    set_permissions(organization, :user, ["project:runs:read"])

    migrate(AddKey, :change, :up)

    assert permissions(organization, :user) ==
             {["account:aaa:read", "project:runs:read"], ["account:aaa:read", "project:runs:read"]}

    {admin, _} = permissions(organization, :admin)
    assert admin == Enum.sort(["account:aaa:read" | @seeded_admin])
    assert elem(permissions(organization, :viewer), 0) == Enum.sort(@seeded_viewer)

    migrate(AddKey, :change, :down)
    assert permissions(organization, :user) == {["project:runs:read"], ["project:runs:read"]}
  end

  test "copy_permission/2 and remove_permission/1 rename a key only where it was held", %{organization: organization} do
    set_permissions(organization, :user, ["account:cache:read"])

    migrate(CopyKey, :change, :up)
    migrate(RemoveKey, :up, :up)

    assert permissions(organization, :user) == {["account:cache:read"], ["account:cache:read"]}
    {admin, _} = permissions(organization, :admin)
    assert "project:zzz:write" in admin
    refute "project:runs:write" in admin
  end

  test "each changed row is recorded in the organization's audit log", %{organization: organization} do
    set_permissions(organization, :user, ["account:cache:read"])
    set_permissions(organization, :viewer, ["project:runs:write"])

    migrate(AddKey, :change, :up)

    assert events(organization) == [
             {:system, nil, "admin", ["account:aaa:read"], []},
             {:system, nil, "user", ["account:aaa:read"], []}
           ]

    migrate(AddKey, :change, :down)

    assert events(organization) == [
             {:system, nil, "admin", [], ["account:aaa:read"]},
             {:system, nil, "user", [], ["account:aaa:read"]}
           ]

    migrate(CopyKey, :change, :up)

    assert events(organization) == [
             {:system, nil, "admin", ["project:zzz:write"], []},
             {:system, nil, "viewer", ["project:zzz:write"], []}
           ]

    migrate(RemoveKey, :up, :up)

    assert events(organization) == [
             {:system, nil, "admin", [], ["project:runs:write"]},
             {:system, nil, "viewer", [], ["project:runs:write"]}
           ]

    migrate(RemoveKey, :up, :up)
    assert events(organization) == []
  end

  defp catalog_migrations do
    @migrations_path
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.filter(&(&1 |> File.read!() |> String.contains?(["PermissionMigration", "UPDATE organization_roles"])))
    |> Enum.sort()
  end

  defp module_in(path) do
    [_, name] = Regex.run(~r/defmodule (\S+) do/, File.read!(path))
    Module.concat([name])
  end

  defp migrate(module, operation, direction) do
    runner_direction = if operation == :change and direction == :down, do: :backward, else: :forward

    Runner.run(Repo, Repo.config(), 1, module, runner_direction, operation, direction,
      log: false,
      log_migrations_sql: false
    )
  end

  defp set_permissions(organization, preset, keys) do
    Repo.update_all(row(organization, preset), set: [permissions: keys, agent_permissions: keys -- @never_agent])
  end

  defp permissions(organization, preset) do
    organization |> row(preset) |> select([r], {r.permissions, r.agent_permissions}) |> Repo.one!()
  end

  # The permission changes recorded since the last call.
  defp events(organization) do
    query =
      from(e in OrganizationRoleEvent,
        where: e.organization_id == ^organization.id and e.event_type == :role_permissions_changed
      )

    events = Repo.all(query)
    Repo.delete_all(query)

    events
    |> Enum.map(&{&1.source, &1.actor_user_id, &1.role, &1.permissions_added, &1.permissions_removed})
    |> Enum.sort()
  end

  defp row(organization, preset),
    do: from(r in OrganizationRole, where: r.organization_id == ^organization.id and r.preset == ^preset)
end
