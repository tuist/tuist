defmodule Tuist.Kura.VolumeKeysTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Kura.VolumeKeys
  alias Tuist.Kura.VolumeKeys.HKDF
  alias Tuist.Kura.VolumeKeys.MLKEM768
  alias Tuist.Kura.VolumeKeys.Rotation
  alias Tuist.Kura.VolumeKeys.TenantKey
  alias Tuist.Kura.VolumeKeys.TuistRootShareProvider
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    root_key = :crypto.strong_rand_bytes(32)
    stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", root_key}] end)
    %{account: AccountsFixtures.account_fixture(), root_key: root_key}
  end

  describe "root rewrap and recovery" do
    test "rewrap preserves passphrases, survives removal of the old root and retries", %{
      account: account,
      root_key: old_root
    } do
      {:ok, key} = VolumeKeys.ensure_active_key(account)
      {:ok, before} = VolumeKeys.volume_passphrase(account, key, "pvc-a")
      new_root = :crypto.strong_rand_bytes(32)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-b", new_root}, {"root-a", old_root}] end)

      assert {:ok, %{processed: 1, done: true}} = Rotation.batch({"tuist_root", "root-b"})
      assert [%{key_id: "root-b", shares: 1}] = Rotation.inventory()
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-b", new_root}] end)
      assert VolumeKeys.volume_passphrase(account, Repo.reload!(key), "pvc-a") == {:ok, before}
      assert :ok = VolumeKeys.rewrap_key(key.id, {"tuist_root", "root-b"})
      assert VolumeKeys.volume_passphrase(account, Repo.reload!(key), "pvc-a") == {:ok, before}

      # Restoring a pre-migration DB backup still requires the old root.
      assert {:error, :unknown_root_key} = VolumeKeys.volume_passphrase(account, key, "pvc-a")
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-a", old_root}] end)
      assert VolumeKeys.volume_passphrase(account, key, "pvc-a") == {:ok, before}
    end

    test "missing source key leaves the stored row unchanged", %{account: account} do
      {:ok, key} = VolumeKeys.ensure_active_key(account)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-b", :crypto.strong_rand_bytes(32)}] end)
      assert {:error, :unknown_root_key} = VolumeKeys.rewrap_key(key.id, {"tuist_root", "root-b"})

      assert {:error, %{reason: :unknown_root_key, progress: %{processed: 0, after_id: nil, done: false}}} =
               Rotation.batch({"tuist_root", "root-b"})

      assert Repo.reload!(key).shares == key.shares
    end

    test "pins the intended target and includes retired versions", %{account: account, root_key: old_root} do
      {:ok, key} = VolumeKeys.ensure_active_key(account)
      Repo.update_all(from(k in TenantKey, where: k.id == ^key.id), set: [state: :retired])
      {:ok, active} = VolumeKeys.ensure_active_key(account)
      new_root = :crypto.strong_rand_bytes(32)
      stub(Environment, :kura_volume_root_keys, fn -> [{"root-b", new_root}, {"root-a", old_root}] end)
      assert {:error, :wrapping_target_changed} = Rotation.batch({"tuist_root", "wrong"})
      assert {:error, :invalid_limit} = Rotation.batch({"tuist_root", "root-b"}, limit: 0)
      assert {:ok, %{processed: 1, after_id: cursor, done: false}} = Rotation.batch({"tuist_root", "root-b"}, limit: 1)
      assert {:ok, %{processed: 1}} = Rotation.batch({"tuist_root", "root-b"}, limit: 1, after_id: cursor)
      assert Enum.all?(Rotation.inventory(), &(&1.key_id == "root-b"))
      assert Repo.reload!(key).state == :retired
      assert Repo.reload!(active).state == :active
    end
  end

  describe "TuistRootShareProvider" do
    test "unwraps what it wrapped" do
      plaintext = :crypto.strong_rand_bytes(32)

      assert {:ok, %{"provider" => "tuist_root", "key_id" => "root-a", "ciphertext" => ciphertext} = share} =
               TuistRootShareProvider.wrap(plaintext, "aad")

      assert byte_size(Base.decode64!(ciphertext)) == 12 + 32 + 16
      assert TuistRootShareProvider.unwrap(share, "aad") == {:ok, plaintext}
    end

    test "unwraps with an old root and wraps with the new one", %{root_key: root_key} do
      plaintext = :crypto.strong_rand_bytes(32)
      {:ok, share} = TuistRootShareProvider.wrap(plaintext, "aad")

      stub(Environment, :kura_volume_root_keys, fn ->
        [{"root-b", :crypto.strong_rand_bytes(32)}, {"root-a", root_key}]
      end)

      assert TuistRootShareProvider.unwrap(share, "aad") == {:ok, plaintext}
      assert {:ok, %{"key_id" => "root-b"}} = TuistRootShareProvider.wrap(plaintext, "aad")
    end

    test "refuses a share whose root key is gone, or whose AAD differs" do
      {:ok, share} = TuistRootShareProvider.wrap(:crypto.strong_rand_bytes(32), "aad")

      assert TuistRootShareProvider.unwrap(share, "other aad") == {:error, :decryption_failed}

      stub(Environment, :kura_volume_root_keys, fn -> [{"root-b", :crypto.strong_rand_bytes(32)}] end)
      assert TuistRootShareProvider.unwrap(share, "aad") == {:error, :unknown_root_key}
    end

    test "wraps nothing without root keys" do
      stub(Environment, :kura_volume_root_keys, fn -> [] end)
      assert TuistRootShareProvider.wrap(:crypto.strong_rand_bytes(32), "aad") == {:error, :root_keys_unavailable}
    end
  end

  describe "ensure_active_key/1" do
    test "creates version 1 once and returns it afterwards", %{account: account} do
      result = VolumeKeys.ensure_active_key(account)
      assert {:ok, %TenantKey{version: 1, state: :active, shares: [share]} = key} = result
      assert %{"provider" => "tuist_root", "key_id" => "root-a"} = share

      assert {:ok, %TenantKey{id: id}} = VolumeKeys.ensure_active_key(account)
      assert id == key.id
      assert Repo.aggregate(from(k in TenantKey, where: k.account_id == ^account.id), :count) == 1
    end

    test "returns the winner when another request created the key first", %{account: account} do
      {:ok, winner} = VolumeKeys.ensure_active_key(account)

      assert {:error, %Ecto.Changeset{}} =
               %{account_id: account.id, version: 2, shares: winner.shares, state: :active}
               |> TenantKey.create_changeset()
               |> Repo.insert()

      assert {:ok, %TenantKey{id: id}} = VolumeKeys.ensure_active_key(account)
      assert id == winner.id
    end

    test "deleting the account deletes its keys", %{account: account} do
      {:ok, key} = VolumeKeys.ensure_active_key(account)
      Repo.delete!(account)
      assert Repo.get(TenantKey, key.id) == nil
    end
  end

  describe "volume_passphrase/3" do
    test "is a deterministic 32-byte secret per volume", %{account: account} do
      {:ok, key} = VolumeKeys.ensure_active_key(account)

      assert {:ok, passphrase} = VolumeKeys.volume_passphrase(account, key, "pvc-a")
      assert byte_size(passphrase) == 32
      assert VolumeKeys.volume_passphrase(account, Repo.reload!(key), "pvc-a") == {:ok, passphrase}
      assert {:ok, other} = VolumeKeys.volume_passphrase(account, key, "pvc-b")
      assert other != passphrase
    end

    test "is HKDF over the unwrapped shares, bound to the tenant", %{account: account} do
      {:ok, %TenantKey{shares: [share]} = key} = VolumeKeys.ensure_active_key(account)
      tenant_id = account.kura_tenant_id
      {:ok, secret} = TuistRootShareProvider.unwrap(share, "kura-tenant-key/v1|#{tenant_id}|1|0")

      assert VolumeKeys.volume_passphrase(account, key, "pvc-a") ==
               {:ok, HKDF.derive(secret, "kura-volume-key/v1", tenant_id <> <<0>> <> "pvc-a", 32)}
    end

    test "refuses shares moved to another tenant", %{account: account} do
      {:ok, key} = VolumeKeys.ensure_active_key(account)
      other = AccountsFixtures.account_fixture()

      assert VolumeKeys.volume_passphrase(other, %{key | account_id: other.id}, "pvc-a") ==
               {:error, :decryption_failed}
    end
  end

  describe "seal/5" do
    test "seals the passphrase to the client key, authenticated by the transport key and key version" do
      {client_public, client_private} = :crypto.generate_key(:ecdh, :x25519)
      {static_public, _} = static_key = :crypto.generate_key(:ecdh, :x25519)
      passphrase = :crypto.strong_rand_bytes(32)

      assert {:ok, %{ephemeral_public_key: ephemeral_public, nonce: nonce, ciphertext: sealed}} =
               VolumeKeys.seal(passphrase, "pvc-a", 3, client_public, static_key)

      assert byte_size(ephemeral_public) == 32
      assert byte_size(nonce) == 12
      assert byte_size(sealed) == 32 + 16
      opened = &open(sealed, nonce, ephemeral_public, &1, client_public, client_private, &2)
      assert opened.(static_public, "pvc-a\0" <> "3") == passphrase
      assert opened.(static_public, "pvc-b\0" <> "3") == :error
      assert opened.(static_public, "pvc-a\0" <> "4") == :error
      assert opened.(elem(:crypto.generate_key(:ecdh, :x25519), 0), "pvc-a\0" <> "3") == :error
    end

    test "rejects a low-order public key" do
      static_key = :crypto.generate_key(:ecdh, :x25519)

      assert VolumeKeys.seal(:crypto.strong_rand_bytes(32), "pvc-a", 1, <<0::256>>, static_key) ==
               {:error, :invalid_public_key}
    end
  end

  describe "seal/6 with an ML-KEM-768 key" do
    test "derives the sealing key from both the ML-KEM and the X25519 secrets" do
      {client_public, client_private} = :crypto.generate_key(:ecdh, :x25519)
      {static_public, _} = static_key = :crypto.generate_key(:ecdh, :x25519)
      mlkem_public_key = mlkem_public_key()
      passphrase = :crypto.strong_rand_bytes(32)
      capture_mlkem()

      assert {:ok, %{ephemeral_public_key: ephemeral_public, nonce: nonce, ciphertext: sealed, mlkem_ciphertext: ct}} =
               VolumeKeys.seal(passphrase, "pvc-a", 3, client_public, static_key, mlkem_public_key)

      assert_received {:mlkem, ^mlkem_public_key, {:ok, mlkem_shared, ^ct}}
      assert byte_size(ct) == 1088

      ephemeral_shared = :crypto.compute_key(:ecdh, ephemeral_public, client_private, :x25519)
      static_shared = :crypto.compute_key(:ecdh, static_public, client_private, :x25519)
      transcript = ephemeral_public <> client_public <> static_public
      v3 = "kura-volume-key-transport/v3"
      opened = fn ikm, salt, info -> open_with(HKDF.derive(ikm, salt, info, 32), sealed, nonce, "pvc-a\0" <> "3") end

      assert opened.(mlkem_shared <> ephemeral_shared <> static_shared, transcript <> mlkem_public_key <> ct, v3) ==
               passphrase

      # What a downgrade or a wrong combiner would derive does not open it.
      assert opened.(ephemeral_shared <> static_shared, transcript, "kura-volume-key-transport/v2") == :error
      assert opened.(ephemeral_shared <> static_shared, transcript <> mlkem_public_key <> ct, v3) == :error
      assert opened.(mlkem_shared, transcript <> mlkem_public_key <> ct, v3) == :error
      assert opened.(mlkem_shared <> ephemeral_shared <> static_shared, transcript, v3) == :error
    end

    test "refuses an ML-KEM key that is not an encapsulation key" do
      {client_public, _} = :crypto.generate_key(:ecdh, :x25519)
      static_key = :crypto.generate_key(:ecdh, :x25519)

      assert VolumeKeys.seal(:crypto.strong_rand_bytes(32), "pvc-a", 1, client_public, static_key, <<0::1183*8>>) ==
               {:error, :invalid_mlkem_public_key}
    end
  end

  describe "hybrid_sealing_key/1" do
    # The Go clients pin the same bytes (volumekeys and nodekey tests); the
    # expected key was computed with Python's hmac, independently of both.
    test "matches the vector the clients pin" do
      key =
        VolumeKeys.hybrid_sealing_key(%{
          mlkem_shared: :binary.copy(<<1>>, 32),
          ephemeral_shared: :binary.copy(<<2>>, 32),
          static_shared: :binary.copy(<<3>>, 32),
          ephemeral_public: :binary.copy(<<4>>, 32),
          client_public: :binary.copy(<<5>>, 32),
          server_public: :binary.copy(<<6>>, 32),
          mlkem_public_key: :binary.copy(<<7>>, 1184),
          mlkem_ciphertext: :binary.copy(<<8>>, 1088)
        })

      assert Base.encode16(key, case: :lower) == "0b0609895a55bfea7455172b8e4757449c757273eba04a28024053978988b847"
    end
  end

  describe "audience/1" do
    test "names the lowercase hex SHA-256 of the request key" do
      key = :crypto.strong_rand_bytes(32)

      assert VolumeKeys.audience(key) ==
               "kura-volume-keys.tuist.dev/v2/" <> Base.encode16(:crypto.hash(:sha256, key), case: :lower)
    end
  end

  describe "audience/2" do
    test "names both request keys in the hybrid transport" do
      key = :binary.copy(<<5>>, 32)
      mlkem_public_key = :binary.copy(<<7>>, 1184)

      assert VolumeKeys.audience(key, mlkem_public_key) ==
               "kura-volume-keys.tuist.dev/v2/65042b84b3b9f27bc4ac7a4d386f1becffbadbb9d3d5e293859f60ba1f399b89"

      assert VolumeKeys.audience(key, mlkem_public_key) != VolumeKeys.audience(key)
    end
  end

  defp mlkem_public_key do
    [__DIR__, "volume_keys", "fixtures", "mlkem768.json"]
    |> Path.join()
    |> File.read!()
    |> JSON.decode!()
    |> hd()
    |> Map.fetch!("ek")
    |> Base.decode16!(case: :lower)
  end

  # Hands the test the ML-KEM shared secret a client would decapsulate.
  defp capture_mlkem do
    test = self()

    expect(MLKEM768, :encapsulate, fn ek ->
      result = Mimic.call_original(MLKEM768, :encapsulate, [ek])
      send(test, {:mlkem, ek, result})
      result
    end)
  end

  defp open_with(key, sealed, nonce, aad) do
    ciphertext = binary_part(sealed, 0, byte_size(sealed) - 16)
    tag = binary_part(sealed, byte_size(sealed), -16)
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false)
  end

  # The client side of the transport, written out from the documented format.
  def open(sealed, nonce, ephemeral_public, static_public, client_public, client_private, aad) do
    ikm =
      :crypto.compute_key(:ecdh, ephemeral_public, client_private, :x25519) <>
        :crypto.compute_key(:ecdh, static_public, client_private, :x25519)

    key = HKDF.derive(ikm, ephemeral_public <> client_public <> static_public, "kura-volume-key-transport/v2", 32)
    ciphertext = binary_part(sealed, 0, byte_size(sealed) - 16)
    tag = binary_part(sealed, byte_size(sealed), -16)
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false)
  end
end
