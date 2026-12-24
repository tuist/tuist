# Writes only rows it creates and `accounts.organization_id`, in batches of
# accounts that each hold their row locks for one statement.
# excellent_migrations:safety-assured-for-this-file raw_sql_executed
defmodule Tuist.Repo.Migrations.ConvertPersonalAccountsToOrganizations do
  @moduledoc """
  Turns every personal account into an organization its person administers, as
  `Tuist.Accounts.convert_personal_account_to_organization/1` does for one. The
  account keeps its ID, handle and `user_id`, and gains an `organization_id`.

  Each batch is one transaction, so it commits whole or not at all, and a batch
  only takes accounts without an organization. A run that stops is not recorded
  as migrated, so the next one continues after the last batch that committed.
  """
  use Ecto.Migration

  alias Tuist.Authorization.Permissions

  # Without a surrounding transaction every batch commits on its own.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # Inserting a row that references an account waits for the batch holding it.
  @batch_size 100

  # Not the accounts of people who deleted their organization.
  @personal "user_id IS NOT NULL AND organization_id IS NULL AND organization_deleted_at IS NULL"
  @never_agent ~w(account:roles:write account:organization:delete)

  def up do
    execute(fn -> convert_all(repo(), @batch_size) end)
  end

  # Accounts created as organizations at sign-up look the same as converted
  # ones, so there is no telling which to turn back.
  def down, do: :ok

  @doc false
  def convert_all(repo, batch_size) do
    params = [batch_size | Enum.flat_map([:admin, :user, :viewer], &preset_permissions/1)]
    convert_batches(repo, params)
  end

  defp convert_batches(repo, params) do
    # A batch waits for accounts another transaction holds and drops the ones
    # that transaction converted, so it can come back empty with some left.
    if remaining?(repo) do
      # A batch waiting for a long transaction holds the accounts it already
      # locked, so it gives up, and the next run continues from here.
      {:ok, _} =
        repo.transaction(
          fn ->
            repo.query!("SET LOCAL lock_timeout = '5s'")
            repo.query!(batch_statement(), params, timeout: :infinity)
          end,
          timeout: :infinity
        )

      convert_batches(repo, params)
    else
      :ok
    end
  end

  defp remaining?(repo) do
    %{rows: [[remaining?]]} =
      repo.query!(
        "SELECT EXISTS (SELECT 1 FROM accounts WHERE #{@personal})",
        [],
        timeout: :infinity
      )

    remaining?
  end

  defp preset_permissions(preset) do
    permissions = preset |> Permissions.for_preset() |> Enum.sort()
    [permissions, permissions -- @never_agent]
  end

  defp batch_statement do
    """
    WITH locked AS MATERIALIZED (
      SELECT id, user_id, created_at
      FROM accounts
      WHERE #{@personal}
      ORDER BY id
      LIMIT $1
      FOR UPDATE
    ),
    batch AS MATERIALIZED (
      SELECT id AS account_id, user_id, created_at,
             nextval('organizations_id_seq') AS organization_id,
             nextval('roles_id_seq') AS role_id,
             timezone('utc', now()) AS converted_at
      FROM locked
    ),
    new_organizations AS (
      INSERT INTO organizations (id, created_at, updated_at)
      SELECT organization_id, created_at, converted_at FROM batch
    ),
    new_organization_roles AS (
      INSERT INTO organization_roles
        (id, organization_id, preset, name, description, permissions, agent_permissions, inserted_at, updated_at)
      SELECT gen_random_uuid(), batch.organization_id, preset.preset, preset.name, preset.description,
             preset.permissions, preset.agent_permissions, now(), now()
      FROM batch
      CROSS JOIN (
        VALUES
          ('admin', 'Admin', 'Full access to the organization.', $2::text[], $3::text[]),
          ('user', 'User', 'Works on the organization''s projects.', $4::text[], $5::text[]),
          ('viewer', 'Viewer', 'Reads the organization''s projects.', $6::text[], $7::text[])
      ) AS preset (preset, name, description, permissions, agent_permissions)
    ),
    new_roles AS (
      INSERT INTO roles (id, name, resource_type, resource_id, created_at, updated_at)
      SELECT role_id, 'admin', 'Organization', organization_id, converted_at, converted_at FROM batch
    ),
    new_memberships AS (
      INSERT INTO users_roles (user_id, role_id, created_at, updated_at)
      SELECT user_id, role_id, converted_at, converted_at FROM batch
    ),
    new_role_events AS (
      INSERT INTO organization_role_events (id, organization_id, event_type, source, member_user_id, role)
      SELECT gen_random_uuid(), organization_id, 'member_added', 'system', user_id, 'admin' FROM batch
    )
    UPDATE accounts
    SET organization_id = batch.organization_id, updated_at = batch.converted_at
    FROM batch
    WHERE accounts.id = batch.account_id
    """
  end
end
