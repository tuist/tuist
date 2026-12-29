defmodule Tuist.AccountKeysTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.AccountKeys
  alias Tuist.AccountKeys.Key
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Kura.VolumeKeys
  alias Tuist.Sandboxes.NodeKey
  alias Tuist.Sandboxes.NodeKeys
  alias TuistTestSupport.Fixtures.AccountsFixtures

  test "a server without root keys refuses to create a key" do
    stub(Environment, :kura_volume_root_keys, fn -> [] end)
    assert AccountKeys.ensure_active_key(AccountsFixtures.account_fixture()) == {:error, :root_keys_unavailable}
  end

  # Volumes, archives and nodes in use were encrypted with these. A change that
  # needs new values here makes their data unreadable.
  test "keys derived from a fixed root key never change" do
    root = :binary.copy(<<7>>, 32)
    stub(Environment, :kura_volume_root_keys, fn -> [{"r1", root}] end)

    wrapped = fn seed, aad ->
      nonce = :binary.copy(<<9>>, 12)
      share = :crypto.hash(:sha256, seed)
      {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, root, nonce, share, aad, 16, true)
      %{"provider" => "tuist_root", "key_id" => "r1", "ciphertext" => Base.encode64(nonce <> ciphertext <> tag)}
    end

    account = %Account{id: 42, name: "renamed", kura_tenant_id: "acme"}
    key = %Key{account_id: 42, version: 3, shares: [wrapped.("fixed share", "kura-tenant-key/v1|acme|3|0")]}
    node = %NodeKey{node_name: "node-a", version: 1, share: wrapped.("fixed node key", "sandbox-node-key/v1|node-a|1")}
    volume = "pvc-11111111-2222-3333-4444-555555555555"
    child = volume <> "-unit-66666666-7777-8888-9999-000000000000"

    hex = fn {:ok, value} -> Base.encode16(value) end

    assert hex.(VolumeKeys.volume_passphrase(account, key, volume)) ==
             "02EAFEF4637702C204C4A53E1648D5B342DEF6EAE1DAAF0D3F5DE5586B160F77"

    assert hex.(VolumeKeys.volume_passphrase(account, key, child)) ==
             "FE9949743325330281158AF091A3064CEE9A20A8440B50036621E8136D2F5DE2"

    assert hex.(AccountKeys.derive_key(account, key, "tuist-sandbox-archive/v1", "42/upload-1")) ==
             "DAF84C8492E527201AF264BF5F7DD344600EA3B22E3FFF4B298920ED03D22358"

    assert hex.(NodeKeys.unwrap(node)) == "7A1F93DBE7C072693ACDD86A0B48B2E56805987D8B536DB66D5260773F51C5A2"
  end
end
