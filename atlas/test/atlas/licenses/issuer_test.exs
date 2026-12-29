defmodule Atlas.Licenses.IssuerTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Licenses.Config
  alias Atlas.Licenses.Issuer
  alias Atlas.Licenses.License

  test "issues an opaque online key and per-license request signing key" do
    expires_on = Date.utc_today() |> Date.add(365)

    issued = Issuer.issue(expires_on)

    assert issued.key =~ ~r/^tuist_[A-Za-z0-9_-]+$/
    assert issued.key_hash == Issuer.key_hash(issued.key)
    assert byte_size(Base.decode64!(issued.signing_key)) == 32
    assert issued.expires_on == expires_on
  end

  describe "with an ML-DSA-65 seed whose public key is pinned" do
    setup do
      seed = MLDSA.generate_seed()
      {:ok, public_key} = MLDSA.public_key(seed)
      stub(Config, :mldsa65_signing_seed, fn -> Base.encode64(seed) end)
      stub(Config, :mldsa65_verify_key, fn -> Base.encode16(public_key, case: :lower) end)
      %{mldsa65_public_key: public_key}
    end

    test "co-signs every certificate without a scope", %{mldsa65_public_key: mldsa65_public_key} do
      stub(Config, :mldsa65_scope, fn -> :all end)

      assert {:ok, certificate} = Issuer.certificate(license())
      assert Issuer.certificate_algorithm(certificate) == "base64+ed25519+mldsa65"
      envelope = decode_certificate(certificate)
      message = "license/" <> envelope["enc"]

      # Servers that predate the hybrid format verify `sig` alone, as here.
      assert ed25519_valid?(message, envelope["sig"])
      assert MLDSA.verify(message, Base.decode64!(envelope["mldsa65_sig"]), mldsa65_public_key)
    end

    test "co-signs only the licenses and accounts in the scope" do
      in_scope = license()
      account_in_scope = %{license() | account_id: Ecto.UUID.generate()}
      stub(Config, :mldsa65_scope, fn -> [in_scope.id, account_in_scope.account_id] end)

      assert {:ok, certificate} = Issuer.certificate(in_scope)
      assert Issuer.certificate_algorithm(certificate) == "base64+ed25519+mldsa65"
      assert {:ok, certificate} = Issuer.certificate(account_in_scope)
      assert Issuer.certificate_algorithm(certificate) == "base64+ed25519+mldsa65"
      assert {:ok, certificate} = Issuer.certificate(license())
      assert Issuer.certificate_algorithm(certificate) == "base64+ed25519"
    end

    test "reissues the same license as Ed25519-only once the seed is removed" do
      stub(Config, :mldsa65_scope, fn -> :all end)
      license = license()
      assert {:ok, hybrid} = Issuer.certificate(license)

      stub(Config, :mldsa65_signing_seed, fn -> nil end)
      assert {:ok, legacy} = Issuer.certificate(license)

      hybrid = decode_certificate(hybrid)
      legacy = decode_certificate(legacy)
      assert legacy["alg"] == "base64+ed25519"
      refute Map.has_key?(legacy, "mldsa65_sig")
      # Both carry the same signed license, so a server sees the same license.
      assert legacy["enc"] == hybrid["enc"]
      assert ed25519_valid?("license/" <> legacy["enc"], legacy["sig"])
    end

    test "refuses to sign with a seed whose public key is not pinned" do
      stub(Config, :mldsa65_scope, fn -> :all end)
      {:ok, other_public_key} = MLDSA.public_key(MLDSA.generate_seed())
      stub(Config, :mldsa65_verify_key, fn -> Base.encode16(other_public_key, case: :lower) end)

      assert Issuer.certificate(license()) == {:error, :mldsa65_seed_not_pinned}

      stub(Config, :mldsa65_verify_key, fn -> nil end)
      assert Issuer.certificate(license()) == {:error, :mldsa65_key_not_pinned}
    end

    test "issues Ed25519-only files under the none scope, even with a malformed seed" do
      stub(Config, :mldsa65_scope, fn -> [] end)
      stub(Config, :mldsa65_signing_seed, fn -> "not a seed" end)

      assert {:ok, certificate} = Issuer.certificate(license())
      assert Issuer.certificate_algorithm(certificate) == "base64+ed25519"
    end

    test "refuses to issue a certificate with a malformed seed" do
      stub(Config, :mldsa65_scope, fn -> :all end)
      stub(Config, :mldsa65_signing_seed, fn -> Base.encode64(<<0::248>>) end)

      assert Issuer.certificate(license()) == {:error, :invalid_mldsa65_seed}
    end
  end

  test "issues Ed25519-only certificates without a seed, whatever the scope" do
    stub(Config, :mldsa65_signing_seed, fn -> nil end)
    license = license()
    stub(Config, :mldsa65_scope, fn -> [license.id] end)

    assert {:ok, certificate} = Issuer.certificate(license)
    assert Issuer.certificate_algorithm(certificate) == "base64+ed25519"
  end

  test "creates an Ed25519 certificate in Tuist's air-gapped format" do
    stub(Config, :mldsa65_signing_seed, fn -> nil end)

    license = %License{
      id: Ecto.UUID.generate(),
      signing_key: Base.encode64(:crypto.strong_rand_bytes(32)),
      expires_on: ~D[2027-08-31]
    }

    assert {:ok, certificate} = Issuer.certificate(license)
    assert certificate =~ "BEGIN LICENSE FILE"

    envelope = decode_certificate(certificate)
    assert envelope["alg"] == "base64+ed25519"
    refute Map.has_key?(envelope, "mldsa65_sig")

    {:ok, verify_key} = Issuer.public_key()
    public_key = Base.decode16!(verify_key, case: :lower)
    signature = Base.decode64!(envelope["sig"])

    assert :crypto.verify(
             :eddsa,
             :none,
             "license/" <> envelope["enc"],
             signature,
             [public_key, :ed25519]
           )

    payload = envelope["enc"] |> Base.decode64!() |> JSON.decode!()
    assert payload["data"]["id"] == license.id
    assert payload["data"]["attributes"]["expiry"] == "2027-08-31T23:59:59Z"
    assert payload["data"]["attributes"]["metadata"]["signingKey"] == license.signing_key
  end

  test "builds the online validation response expected by Tuist" do
    license = %License{
      id: Ecto.UUID.generate(),
      signing_key: Base.encode64(:crypto.strong_rand_bytes(32)),
      expires_on: Date.utc_today() |> Date.add(1)
    }

    assert %{data: data, meta: %{valid: true}} = Issuer.validation_payload(license)
    assert data.id == license.id
    assert data.attributes.metadata.signingKey == license.signing_key
    assert Issuer.validation_payload(nil) == %{data: nil, meta: %{valid: false}}
  end

  defp ed25519_valid?(message, signature) do
    {:ok, verify_key} = Issuer.public_key()

    :crypto.verify(:eddsa, :none, message, Base.decode64!(signature), [
      Base.decode16!(verify_key, case: :lower),
      :ed25519
    ])
  end

  defp license do
    %License{
      id: Ecto.UUID.generate(),
      account_id: Ecto.UUID.generate(),
      signing_key: Base.encode64(:crypto.strong_rand_bytes(32)),
      expires_on: ~D[2027-08-31]
    }
  end

  defp decode_certificate(certificate) do
    certificate
    |> String.replace(~r/-----.*?-----/s, "")
    |> String.replace(~r/\s/, "")
    |> Base.decode64!()
    |> JSON.decode!()
  end
end
