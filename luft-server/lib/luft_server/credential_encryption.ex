defmodule LuftServer.CredentialEncryption do
  @moduledoc """
  Keys for the credentials Luft stores for people: AI subscriptions and MCP
  servers (their `EncryptedBinary` types). `CREDENTIAL_ENCRYPTION_KEYS` lists
  dedicated keys, newest first, separated by commas: values are encrypted with
  the newest and decrypted with any of them, so a key rotates by adding a new
  one in front and dropping the old one once nothing uses it. A leaked or
  rotated SECRET_KEY_BASE then no longer decides whether these credentials
  read.

  Until every stored value is encrypted under a dedicated key, SECRET_KEY_BASE
  stays the last key tried, and the only one used when no dedicated key is
  configured, so existing values keep reading.
  """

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

  defp secrets do
    Application.get_env(:luft_server, :credential_encryption_keys, []) ++
      [
        :luft_server
        |> Application.fetch_env!(LuftServerWeb.Endpoint)
        |> Keyword.fetch!(:secret_key_base)
      ]
  end
end
