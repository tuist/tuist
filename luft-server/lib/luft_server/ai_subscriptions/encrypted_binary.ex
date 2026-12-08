defmodule LuftServer.AISubscriptions.EncryptedBinary do
  @moduledoc """
  Authenticated storage for AI subscription credentials, with a dedicated salt and
  the keys `LuftServer.CredentialEncryption` holds. A value that no longer decrypts, such as after its
  key is dropped, loads as nil with a warning: the credential reads
  as disconnected and people connect again, instead of every read of the row
  failing.
  """
  use Ecto.Type

  alias LuftServer.CredentialEncryption

  require Logger

  @salt "luft ai subscription credential v1"

  def salt, do: @salt

  def type, do: :binary

  def cast(value) when is_binary(value), do: {:ok, value}
  def cast(_value), do: :error

  def dump(value) when is_binary(value),
    do: {:ok, CredentialEncryption.encrypt(@salt, value)}

  def dump(_value), do: :error

  def load(value) when is_binary(value) do
    case CredentialEncryption.decrypt(@salt, value) do
      {:ok, plaintext} ->
        {:ok, plaintext}

      :error ->
        # Never the value: a warning per read shows a rotated or wrong
        # key before people find their connections gone.
        Logger.warning(
          "AI subscription credential could not be decrypted; it reads as disconnected. Check CREDENTIAL_ENCRYPTION_KEYS and SECRET_KEY_BASE."
        )

        {:ok, nil}
    end
  end

  def load(_value), do: :error
end
