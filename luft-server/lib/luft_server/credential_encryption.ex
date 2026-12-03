defmodule LuftServer.CredentialEncryption do
  @moduledoc """
  Keys for the credentials Luft stores for people: AI subscriptions and MCP
  servers (their `EncryptedBinary` types). `CREDENTIAL_ENCRYPTION_KEYS` lists
  dedicated keys, newest first, separated by commas: values are encrypted with
  the newest and decrypted with any of them, so a key rotates by adding a new
  one in front, running `reencrypt_stored/0` and dropping the old one. A leaked
  or rotated SECRET_KEY_BASE then no longer decides whether these credentials
  read.

  SECRET_KEY_BASE is tried last only while the legacy fallback is on
  (`CREDENTIAL_ENCRYPTION_LEGACY_FALLBACK`), which production allows only until
  `reencrypt_stored/0` has moved every stored value to a dedicated key; in
  production a dedicated key is always required (`config/runtime.exs`).
  Development and tests keep the fallback, so they run without a key.
  """

  alias LuftServer.AISubscriptions
  alias LuftServer.MCPServers
  alias LuftServer.Repo
  alias LuftServer.Secrets

  require Logger

  @batch 200

  @doc "Encrypts with the first secret, the newest dedicated key when one is configured."
  def encrypt(salt, plaintext, secrets \\ secrets()) when is_binary(plaintext),
    do: Plug.Crypto.encrypt(hd(secrets), salt, plaintext, max_age: :infinity)

  @doc "Decrypts with the first secret that authenticates the value, or returns `:error`."
  def decrypt(salt, ciphertext, secrets \\ secrets()) when is_binary(ciphertext) do
    Enum.find_value(secrets, :error, fn secret ->
      case Plug.Crypto.decrypt(secret, salt, ciphertext, max_age: :infinity) do
        {:ok, plaintext} when is_binary(plaintext) -> {:ok, plaintext}
        _ -> nil
      end
    end)
  end

  @doc """
  For releases (`bin/luft_server eval "LuftServer.CredentialEncryption.reencrypt_stored()"`):
  starts the repository and runs `reencrypt/1` with the configured keys.
  """
  def reencrypt_stored do
    Application.load(:luft_server)
    # `eval` starts no applications; Plug.Crypto caches derived keys in a
    # table its application owns.
    {:ok, _apps} = Application.ensure_all_started(:plug_crypto)

    {:ok, result, _apps} =
      Ecto.Migrator.with_repo(Repo, fn _repo -> reencrypt() end)

    Logger.info("credential re-encryption: #{inspect(result)}")
    result
  end

  @doc """
  Rewrites every stored AI subscription and MCP server credential that isn't
  under the newest dedicated key with that key, reading old values with any
  dedicated key or SECRET_KEY_BASE, whatever the legacy fallback says.

  Each value is written on its own, and only if it still holds what was read,
  so a change people make meanwhile wins and an interrupted run loses nothing:
  running it again rewrites only what is left. Values no key decrypts are
  left as they are and counted, never logged. Returns the counts, or
  `{:error, :no_dedicated_key}` when no dedicated key is configured.
  """
  def reencrypt(opts \\ []) do
    keys = Keyword.get_lazy(opts, :keys, &dedicated_keys/0)
    legacy = Keyword.get_lazy(opts, :legacy, &secret_key_base/0)

    case keys do
      [newest | _] ->
        counts = %{rewritten: 0, current: 0, undecryptable: 0, changed_meanwhile: 0}

        result =
          Enum.reduce(stored_columns(), counts, fn {table, salt, columns}, counts ->
            reencrypt_table(table, salt, columns, newest, keys ++ [legacy], nil, counts)
          end)

        {:ok, result}

      [] ->
        {:error, :no_dedicated_key}
    end
  end

  defp stored_columns do
    [
      {"ai_subscriptions", AISubscriptions.EncryptedBinary.salt(),
       ~w(access_token refresh_token pending_login)},
      {"mcp_servers", MCPServers.EncryptedBinary.salt(),
       ~w(client_secret access_token refresh_token pending_authorization)}
    ]
  end

  # Keyset pagination by id, so concurrent inserts and deletes never skip or
  # repeat a row.
  defp reencrypt_table(table, salt, columns, newest, secrets, after_id, counts) do
    {where, params} = if after_id, do: {"WHERE id > $2", [after_id]}, else: {"", []}

    %{rows: rows} =
      Repo.query!(
        "SELECT id, #{Enum.join(columns, ", ")} FROM #{table} #{where} ORDER BY id LIMIT $1",
        [@batch | params],
        log: false
      )

    counts =
      for [id | values] <- rows,
          {column, value} <- Enum.zip(columns, values),
          is_binary(value),
          reduce: counts do
        counts ->
          outcome = reencrypt_value(table, column, id, value, salt, newest, secrets)
          Map.update!(counts, outcome, &(&1 + 1))
      end

    case List.last(rows) do
      [last_id | _] when length(rows) == @batch ->
        reencrypt_table(table, salt, columns, newest, secrets, last_id, counts)

      _ ->
        counts
    end
  end

  defp reencrypt_value(table, column, id, value, salt, newest, secrets) do
    with :error <- decrypt(salt, value, [newest]),
         {:ok, plaintext} <- decrypt(salt, value, secrets) do
      %{num_rows: rows} =
        Repo.query!(
          "UPDATE #{table} SET #{column} = $1 WHERE id = $2 AND #{column} = $3",
          [encrypt(salt, plaintext, [newest]), id, value],
          log: false
        )

      if rows == 1, do: :rewritten, else: :changed_meanwhile
    else
      {:ok, _plaintext} ->
        :current

      :error ->
        Logger.warning(
          "credential re-encryption: #{table}.#{column} of #{Ecto.UUID.cast!(id)} decrypts with no key"
        )

        :undecryptable
    end
  end

  defp secrets do
    if Application.get_env(:luft_server, :credential_encryption_legacy_fallback, true),
      do: dedicated_keys() ++ [secret_key_base()],
      else: dedicated_keys()
  end

  defp dedicated_keys, do: Application.get_env(:luft_server, :credential_encryption_keys, [])

  defp secret_key_base, do: Secrets.key_base()
end
