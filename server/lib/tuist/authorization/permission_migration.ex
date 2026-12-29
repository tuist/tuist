defmodule Tuist.Authorization.PermissionMigration do
  @moduledoc """
  Brings the stored organization roles in line with a change to the catalog in
  `Tuist.Authorization.Permissions`. Call these from an Ecto migration.

  A stored User or Viewer row grants no key it does not hold, so a new catalog
  key reaches no existing one until a migration adds it. Admins hold every key
  whatever their row says, but their rows get it too, so that rows holding their
  defaults keep comparing equal to them.

    * **Adding a key**, or giving it to another preset: ship the catalog entry
      and `add_permission/2` together. Every row of those presets gets the key,
      edited ones too, because their admins never chose to leave it out.
    * **Removing a key** takes two deploys: first stop checking it and drop it
      from the catalog, then call `remove_permission/1`. In one deploy, servers
      still running the old code would refuse the action.
    * **Renaming a key** takes the same two: `copy_permission/2` with the new
      key in the catalog, so edited rows keep their meaning, then
      `remove_permission/1` for the old one.

  Each is one `UPDATE` over the rows that need it, which also records a
  `role_permissions_changed` audit entry with source `system` for every row it
  changes (`Tuist.Accounts.OrganizationRoleEvent`). Keys stay sorted by byte and
  unique, as `Tuist.Accounts.OrganizationRole` stores them, so rows holding
  their defaults keep comparing equal to them.
  """
  import Ecto.Migration, only: [execute: 1, execute: 2]

  @key_format ~r/\A[a-z_]+(:[a-z_]+)+\z/

  @doc "Adds `key` to the rows of `presets` (`:admin`, `:user`, `:viewer`). Rolling back removes it."
  def add_permission(key, presets) when is_list(presets) and presets != [] do
    names = Enum.map_join(presets, ", ", fn preset when preset in [:admin, :user, :viewer] -> "'#{preset}'" end)

    execute(insert_sql(key, "preset IN (#{names}) AND NOT '#{key}' = ANY(permissions)"), delete_sql(key))
  end

  @doc "Adds `new_key` to every row that holds `key`. Rolling back removes `new_key`."
  def copy_permission(key, new_key) do
    execute(
      insert_sql(new_key, "'#{validate!(key)}' = ANY(permissions) AND NOT '#{new_key}' = ANY(permissions)"),
      delete_sql(new_key)
    )
  end

  @doc "Removes `key` from every row. Can't be rolled back: which rows held it is lost."
  def remove_permission(key), do: execute(delete_sql(key))

  defp insert_sql(key, condition) do
    validate!(key)

    recorded(
      """
      UPDATE organization_roles
      SET permissions = #{sorted_with("permissions", key)},
          agent_permissions = #{sorted_with("agent_permissions", key)},
          updated_at = now()
      WHERE #{condition}
      """,
      "ARRAY['#{key}']",
      "ARRAY[]"
    )
  end

  defp delete_sql(key) do
    validate!(key)

    recorded(
      """
      UPDATE organization_roles
      SET permissions = array_remove(permissions, '#{key}'),
          agent_permissions = array_remove(agent_permissions, '#{key}'),
          updated_at = now()
      WHERE '#{key}' = ANY(permissions)
      """,
      "ARRAY[]",
      "ARRAY['#{key}']"
    )
  end

  defp recorded(update, added, removed) do
    """
    WITH changed AS (
    #{update}RETURNING organization_id, preset
    )
    INSERT INTO organization_role_events
      (id, organization_id, event_type, source, role, permissions_added, permissions_removed)
    SELECT gen_random_uuid(), organization_id, 'role_permissions_changed', 'system', preset, #{added}::text[], #{removed}::text[]
    FROM changed
    """
  end

  defp sorted_with(column, key) do
    ~s|ARRAY(SELECT DISTINCT held COLLATE "C" AS held FROM unnest(#{column} \|\| ARRAY['#{key}']::text[]) AS held ORDER BY held)|
  end

  defp validate!(key) do
    if key =~ @key_format, do: key, else: raise(ArgumentError, "not a permission key: #{inspect(key)}")
  end
end
