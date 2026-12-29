defmodule Tuist.Repo.Migrations.CreateSecretVaults do
  @moduledoc """
  An account's vaults, their secrets, what they are connected to and the log of
  it all (`Tuist.Secrets`).

  The secrets move to a table of their own, because servers of the previous
  release hand every row of `runner_secrets` to the remote builds of every
  project while a deploy rolls out. The rows of an account are copied to a vault
  named `default`, connected to all of its projects, so they keep reaching the
  remote builds an administrator starts. `runner_secrets` can be dropped a
  release later.
  """
  use Ecto.Migration

  alias Tuist.AccountKeys
  alias Tuist.Accounts.Account
  alias Tuist.Secrets.Secret

  require Logger

  # The tables are new, so nothing waits for their indexes and constraints, and
  # `runner_secrets` holds at most 100 rows an account.
  # excellent_migrations:safety-assured-for-this-file check_constraint_added
  # excellent_migrations:safety-assured-for-this-file index_not_concurrently
  # excellent_migrations:safety-assured-for-this-file raw_sql_executed
  # excellent_migrations:safety-assured-for-this-file table_dropped

  def up do
    create table(:secret_vaults, primary_key: false) do
      add :id, :uuid, primary_key: true, null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps(type: :timestamptz)
    end

    create unique_index(:secret_vaults, [:account_id, :name])

    create table(:account_secrets, primary_key: false) do
      add :id, :uuid, primary_key: true, null: false
      add :account_id, references(:accounts, on_delete: :delete_all), null: false

      add :vault_id, references(:secret_vaults, type: :uuid, on_delete: :delete_all), null: false

      add :name, :string, null: false
      # Encrypted under version `key_version` of the account's key
      # (`Tuist.AccountKeys`).
      add :encrypted_value, :binary, null: false
      add :key_version, :integer, null: false

      timestamps(type: :timestamptz)
    end

    create unique_index(:account_secrets, [:vault_id, :name])
    create index(:account_secrets, [:account_id])

    create table(:secret_vault_connections, primary_key: false) do
      add :id, :uuid, primary_key: true, null: false

      add :vault_id, references(:secret_vaults, type: :uuid, on_delete: :delete_all), null: false

      add :feature, :string, null: false
      add :project_id, references(:projects, on_delete: :delete_all)
      add :everywhere, :boolean, null: false, default: false

      timestamps(type: :timestamptz, updated_at: false)
    end

    # A connection that lost its target must never read as one for all of them.
    create constraint(:secret_vault_connections, :secret_vault_connections_one_target,
             check: "(project_id IS NULL) = everywhere"
           )

    create unique_index(
             :secret_vault_connections,
             [
               "vault_id",
               "feature",
               "coalesce(project_id, 0)"
             ],
             name: :secret_vault_connections_target_index
           )

    create index(:secret_vault_connections, [:project_id])

    create table(:secret_events) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      # Not references: the log outlives the vault, the secret and the token.
      add :vault_id, :uuid, null: false
      add :vault_name, :string, null: false
      add :secret_id, :uuid
      add :secret_name, :string
      add :type, :string, null: false
      add :source, :string
      add :user_id, references(:users, on_delete: :nilify_all)
      add :token_id, :uuid
      add :token_name, :string
      add :feature, :string
      add :repository, :string
      add :project, :string
      add :workflow_job_id, :bigint
      add :commit_sha, :string
      add :inserted_at, :timestamptz, null: false, default: fragment("now()")
    end

    create index(:secret_events, [:account_id, :id])
    create index(:secret_events, [:vault_id, :id])
    create index(:secret_events, [:secret_id, :type, :id])
    create index(:secret_events, [:workflow_job_id], where: "type = 'delivered'")
    create index(:secret_events, [:user_id])

    flush()

    move_runner_secrets(repo())
  end

  # `runner_secrets` is encrypted with the key all accounts share
  # (`Tuist.Vault`), which the new table doesn't accept, so each value is
  # encrypted again. Most servers have no rows and need no keys here. A name that
  # can change what a build runs is refused now, so it isn't carried over either:
  # a token could have added it, and it would reach the vault's other secrets.
  @doc false
  def move_runner_secrets(repo) do
    repo.query!("""
    INSERT INTO secret_vaults (id, account_id, name, inserted_at, updated_at)
    SELECT gen_random_uuid(), account_id, 'default', now(), now()
    FROM (SELECT DISTINCT account_id FROM runner_secrets) accounts
    """)

    copy_runner_secrets(repo)

    repo.query!("""
    INSERT INTO secret_vault_connections (id, vault_id, feature, everywhere, inserted_at)
    SELECT gen_random_uuid(), id, 'remote_builds', true, now() FROM secret_vaults
    """)

    repo.query!("""
    INSERT INTO secret_events (account_id, vault_id, vault_name, type, source, feature, project)
    SELECT account_id, id, name, 'connected', 'system', 'remote_builds', '*' FROM secret_vaults
    """)
  end

  defp copy_runner_secrets(repo) do
    %{rows: rows} =
      repo.query!("""
      SELECT s.id, s.name, s.value, a.id, a.kura_tenant_id::text
      FROM runner_secrets s JOIN accounts a ON a.id = s.account_id
      """)

    {refused, rows} = Enum.split_with(rows, fn [_id, name | _] -> Secret.changes_code?(name) end)

    for [id, name | _] <- refused do
      Logger.warning(
        "runner secret #{Ecto.UUID.cast!(id)} was not copied, because #{name} can change what a build runs"
      )
    end

    if rows != [] and is_nil(Process.whereis(Tuist.Vault)),
      do: {:ok, _pid} = Tuist.Vault.start_link()

    for [id, _name, value, account_id, tenant_id] <- rows do
      # Not loaded, since later migrations may add columns its schema reads.
      account = %Account{id: account_id, kura_tenant_id: tenant_id}

      case Tuist.Vault.decrypt(value) do
        {:ok, plaintext} when is_binary(plaintext) ->
          {:ok, key} = AccountKeys.ensure_active_key(account)

          {:ok, sealed} =
            AccountKeys.seal(
              account,
              key,
              plaintext,
              "tuist-account-secret/v1",
              Ecto.UUID.cast!(id)
            )

          repo.query!(
            """
            INSERT INTO account_secrets (id, account_id, vault_id, name, encrypted_value, key_version, inserted_at, updated_at)
            SELECT s.id, s.account_id, v.id, s.name, $2, $3, s.inserted_at, s.updated_at
            FROM runner_secrets s JOIN secret_vaults v ON v.account_id = s.account_id
            WHERE s.id = $1
            """,
            [id, sealed, key.version],
            log: false
          )

        # Its key is gone, so no build could receive it before either.
        _ ->
          Logger.warning(
            "runner secret #{Ecto.UUID.cast!(id)} can't be decrypted and was not copied"
          )
      end
    end
  end

  def down do
    drop table(:secret_events)
    drop table(:secret_vault_connections)
    drop table(:account_secrets)
    drop table(:secret_vaults)
  end
end
