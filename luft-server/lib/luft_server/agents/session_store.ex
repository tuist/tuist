defmodule LuftServer.Agents.SessionStore do
  @moduledoc """
  Encrypted durable conversation and journal storage. Condukt fences writes by
  lease epoch. AES-256-GCM uses a domain key derived from each data key of
  `LuftServer.CredentialEncryption` (never upstream Tuist's vault): writes use
  the newest, reads try each, so rotation follows that module.
  """
  alias Condukt.SessionStore.ObjectStore
  alias LuftServer.CredentialEncryption
  alias Plug.Crypto.KeyGenerator

  @aad "luft-agent-session-v1"

  def store(kind, id, epoch) do
    {ObjectStore,
     [
       bucket: bucket(),
       prefix: prefix(kind),
       key: id,
       epoch: epoch,
       encrypt: &encrypt/1,
       decrypt: &decrypt!/1
     ]}
  end

  def delete(kind, id) do
    {module, config} = bucket()

    with {:ok, keys} <- module.list(config, "#{prefix(kind)}/#{id}/", nil) do
      Enum.reduce_while(keys, :ok, fn key, :ok ->
        case module.delete(config, key) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp prefix(kind), do: "agents/#{kind}"

  defp bucket do
    :luft_server
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:bucket, {LuftServer.Agents.Bucket, []})
  end

  defp encrypt(plaintext), do: encrypt(plaintext, CredentialEncryption.secrets(:data))

  defp decrypt!(ciphertext) do
    case decrypt(ciphertext, CredentialEncryption.secrets(:data)) do
      {:ok, plaintext} -> plaintext
      :error -> raise ArgumentError, "invalid agent session ciphertext"
    end
  end

  @doc "Encrypts a journal object under the first secret."
  def encrypt(plaintext, [secret | _]) do
    iv = :crypto.strong_rand_bytes(12)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(secret), iv, plaintext, @aad, true)

    <<1, iv::binary, tag::binary, ciphertext::binary>>
  end

  @doc "Decrypts a journal object with the first secret that authenticates it, or returns `:error`."
  def decrypt(<<1, iv::binary-12, tag::binary-16, ciphertext::binary>>, secrets) do
    Enum.find_value(secrets, :error, fn secret ->
      case :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key(secret),
             iv,
             ciphertext,
             @aad,
             tag,
             false
           ) do
        plaintext when is_binary(plaintext) -> {:ok, plaintext}
        :error -> nil
      end
    end)
  end

  def decrypt(_ciphertext, _secrets), do: :error

  defp key(secret) do
    KeyGenerator.generate(secret, "luft agent session journals v1",
      length: 32,
      cache: Plug.Crypto.Keys
    )
  end
end
