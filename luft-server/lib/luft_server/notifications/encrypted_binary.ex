defmodule LuftServer.Notifications.EncryptedBinary do
  @moduledoc "Notification tokens, under the data keys of `LuftServer.CredentialEncryption`."
  use Ecto.Type

  alias LuftServer.CredentialEncryption

  @salt "luft notification token v1"

  def salt, do: @salt

  def type, do: :binary
  def cast(value) when is_binary(value), do: {:ok, value}
  def cast(_), do: :error

  def dump(value) when is_binary(value),
    do: {:ok, CredentialEncryption.encrypt(@salt, value, CredentialEncryption.secrets(:data))}

  def dump(_), do: :error

  def load(value) when is_binary(value),
    do: CredentialEncryption.decrypt(@salt, value, CredentialEncryption.secrets(:data))

  def load(_), do: :error
end
