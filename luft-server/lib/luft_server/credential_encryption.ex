defmodule LuftServer.CredentialEncryption do
  @moduledoc """
  Keys for what Luft encrypts at rest besides Tuist session tokens: people's
  credentials (AI subscriptions and MCP servers) and their data (notification
  tokens, thread checkpoints, tool results and agent session journals), each
  under its own salt. `CREDENTIAL_ENCRYPTION_KEYS` lists
  dedicated keys, newest first, separated by commas: values are encrypted with
  the newest and decrypted with any of them, so a key rotates by adding a new
  one in front, running `reencrypt_stored/0` and dropping the old one. A leaked
  or rotated SECRET_KEY_BASE then no longer decides whether these values read.

  SECRET_KEY_BASE is tried last only while the domain's legacy fallback is on
  (`CREDENTIAL_ENCRYPTION_LEGACY_FALLBACK` for credentials,
  `DATA_ENCRYPTION_LEGACY_FALLBACK` for data), which production allows only
  until `reencrypt_stored/0` has moved every stored value to a dedicated key;
  in production a dedicated key is always required (`config/runtime.exs`).
  Development and tests keep both fallbacks, so they run without a key.
  """

  alias LuftServer.Agents.SessionStore
  alias LuftServer.AISubscriptions
  alias LuftServer.MCPServers
  alias LuftServer.Notifications
  alias LuftServer.Repo
  alias LuftServer.Secrets
  alias LuftServer.Threads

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
  Rewrites every stored credential and data value that isn't under the newest
  dedicated key with that key, reading old values with any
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
          Enum.reduce(stored_columns(), counts, fn {table, id, columns, codec}, counts ->
            reencrypt_table({table, id, columns, codec}, newest, keys ++ [legacy], nil, counts)
          end)

        {:ok, result}

      [] ->
        {:error, :no_dedicated_key}
    end
  end

  # {table, primary key, encrypted columns, codec for a row's primary key}.
  # A codec is {encrypt.(plaintext, secrets), decrypt.(ciphertext, secrets)},
  # or :skip for a row nothing here wrote.
  defp stored_columns do
    [
      {"ai_subscriptions", "id", ~w(access_token refresh_token pending_login),
       salted(AISubscriptions.EncryptedBinary.salt())},
      {"mcp_servers", "id", ~w(client_secret access_token refresh_token pending_authorization),
       salted(MCPServers.EncryptedBinary.salt())},
      {"thread_live_activities", "id", ~w(token), salted(Notifications.EncryptedBinary.salt())},
      {"thread_live_activity_starters", "id", ~w(token),
       salted(Notifications.EncryptedBinary.salt())},
      {"thread_runs", "id", ~w(checkpoint), salted(Threads.EncryptedBinary.salt())},
      {"thread_tool_calls", "id", ~w(result), salted(Threads.EncryptedBinary.salt())},
      # Condukt journals under agents/, exit watches beside them.
      {"agent_objects", "key", ~w(body),
       fn
         "agents/" <> _ -> {&SessionStore.encrypt/2, &SessionStore.decrypt/2}
         "thread-exit-watch:" <> _ -> salted(Threads.EncryptedBinary.salt()).(nil)
         _key -> :skip
       end}
    ]
  end

  defp salted(salt),
    do: fn _id -> {&encrypt(salt, &1, &2), &decrypt(salt, &1, &2)} end

  # Keyset pagination by primary key, so concurrent inserts and deletes never
  # skip or repeat a row.
  defp reencrypt_table(
         {table, id_column, columns, codec} = spec,
         newest,
         secrets,
         after_id,
         counts
       ) do
    {where, params} =
      if after_id, do: {"WHERE #{id_column} > $2", [after_id]}, else: {"", []}

    %{rows: rows} =
      Repo.query!(
        "SELECT #{id_column}, #{Enum.join(columns, ", ")} FROM #{table} #{where} ORDER BY #{id_column} LIMIT $1",
        [@batch | params],
        log: false
      )

    counts =
      for [id | values] <- rows,
          row_codec = codec.(id),
          row_codec != :skip,
          {column, value} <- Enum.zip(columns, values),
          is_binary(value),
          reduce: counts do
        counts ->
          outcome =
            reencrypt_value({table, id_column, column, id}, value, row_codec, newest, secrets)

          Map.update!(counts, outcome, &(&1 + 1))
      end

    case List.last(rows) do
      [last_id | _] when length(rows) == @batch ->
        reencrypt_table(spec, newest, secrets, last_id, counts)

      _ ->
        counts
    end
  end

  defp reencrypt_value({table, id_column, column, id}, value, {encrypt, decrypt}, newest, secrets) do
    with :error <- decrypt.(value, [newest]),
         {:ok, plaintext} <- decrypt.(value, secrets) do
      %{num_rows: rows} =
        Repo.query!(
          "UPDATE #{table} SET #{column} = $1 WHERE #{id_column} = $2 AND #{column} = $3",
          [encrypt.(plaintext, [newest]), id, value],
          log: false
        )

      if rows == 1, do: :rewritten, else: :changed_meanwhile
    else
      {:ok, _plaintext} ->
        :current

      :error ->
        Logger.warning(
          "credential re-encryption: #{table}.#{column} of #{row_id(id)} decrypts with no key"
        )

        :undecryptable
    end
  end

  defp row_id(<<_::128>> = uuid), do: Ecto.UUID.cast!(uuid)
  defp row_id(key), do: key

  @doc """
  The secrets a domain (`:credentials` or `:data`) encrypts with, newest
  first, ending with SECRET_KEY_BASE while that domain's legacy fallback is on.
  """
  def secrets(domain \\ :credentials) do
    if Application.get_env(:luft_server, fallback_setting(domain), true),
      do: dedicated_keys() ++ [secret_key_base()],
      else: dedicated_keys()
  end

  defp fallback_setting(:credentials), do: :credential_encryption_legacy_fallback
  defp fallback_setting(:data), do: :data_encryption_legacy_fallback

  defp dedicated_keys, do: Application.get_env(:luft_server, :credential_encryption_keys, [])

  defp secret_key_base, do: Secrets.key_base()
end
