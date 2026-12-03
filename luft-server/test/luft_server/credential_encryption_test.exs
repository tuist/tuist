defmodule LuftServer.CredentialEncryptionTest do
  use ExUnit.Case, async: true

  alias LuftServer.CredentialEncryption

  @salt "luft mcp server credential v1"
  @base String.duplicate("b", 64)
  @first String.duplicate("1", 64)
  @second String.duplicate("2", 64)

  test "values written under SECRET_KEY_BASE still read once a dedicated key is added" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@base])

    assert CredentialEncryption.decrypt(@salt, stored, [@first, @base]) == {:ok, "token"}
  end

  test "new values use the newest key, so they no longer depend on SECRET_KEY_BASE" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first, @base])

    assert CredentialEncryption.decrypt(@salt, stored, [@first]) == {:ok, "token"}
    assert CredentialEncryption.decrypt(@salt, stored, [@base]) == :error
  end

  test "a rotation keeps older values readable until their key is dropped" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first, @base])

    assert CredentialEncryption.decrypt(@salt, stored, [@second, @first, @base]) ==
             {:ok, "token"}

    assert CredentialEncryption.decrypt(@salt, stored, [@second, @base]) == :error
  end

  test "another credential type's salt does not decrypt the value" do
    stored = CredentialEncryption.encrypt(@salt, "token", [@first])

    assert CredentialEncryption.decrypt("luft ai subscription credential v1", stored, [@first]) ==
             :error
  end
end
