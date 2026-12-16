defmodule LuftServer.Threads.EncryptedBinary do
  @moduledoc """
  Authenticated, non-expiring storage for thread checkpoints and tool results,
  under the data keys of `LuftServer.CredentialEncryption` with a dedicated salt.

  Legacy Tuist.Vault values must be decrypted at their source and re-encrypted
  through this type during import; ciphertext from the old key/format is never
  accepted as live data.
  """
  use Ecto.Type

  alias LuftServer.CredentialEncryption

  @salt "luft thread encrypted binary v1"

  def salt, do: @salt

  def type, do: :binary

  def cast(value) when is_binary(value), do: {:ok, value}
  def cast(_value), do: :error

  def dump(value) when is_binary(value),
    do: {:ok, CredentialEncryption.encrypt(@salt, value, CredentialEncryption.secrets(:data))}

  def dump(_value), do: :error

  def load(value) when is_binary(value),
    do: CredentialEncryption.decrypt(@salt, value, CredentialEncryption.secrets(:data))

  def load(_value), do: :error
end
