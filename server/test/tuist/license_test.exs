defmodule Tuist.LicenseTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.License

  setup :set_mimic_from_context

  describe "resolve_license/1" do
    test "returns a valid license when API returns valid data" do
      validation_url = License.get_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: 1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Req, :post, fn ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
        {:ok,
         %{
           status: 200,
           body: %{
             "data" => %{
               "id" => "1234",
               "attributes" => %{
                 "expiry" => expiry,
                 "metadata" => %{"signingKey" => "test-key"}
               }
             },
             "meta" => %{
               "valid" => true
             }
           }
         }}
      end)

      {:ok, license} = License.resolve_license(license_key)

      assert license.valid == true
      assert license.id == "1234"
      assert license.signing_key == "test-key"
    end

    test "returns nil when the license key is nil" do
      result = License.resolve_license(nil)

      assert result == {:ok, nil}
    end

    test "returns nil when API returns nil data" do
      validation_url = License.get_validation_url()
      keygen_validation_url = License.get_keygen_validation_url()
      license_key = UUIDv7.generate()

      stub(Req, :post, fn
        ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 200, body: %{"data" => nil}}}

        ^keygen_validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 200, body: %{"data" => nil}}}
      end)

      result = License.resolve_license(license_key)

      assert result == {:ok, nil}
    end

    test "returns invalid license when API returns valid: false" do
      validation_url = License.get_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: -1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Req, :post, fn ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
        {:ok,
         %{
           status: 200,
           body: %{
             "data" => %{
               "id" => "1234",
               "attributes" => %{
                 "expiry" => expiry
               }
             },
             "meta" => %{
               "valid" => false
             }
           }
         }}
      end)

      {:ok, license} = License.resolve_license(license_key)

      assert license.valid == false
      assert license.id == "1234"
    end

    test "falls back to Keygen when Atlas does not recognize the license" do
      validation_url = License.get_validation_url()
      keygen_validation_url = License.get_keygen_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: 1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Req, :post, fn
        ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 200, body: %{"data" => nil}}}

        ^keygen_validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok,
           %{
             status: 200,
             body: %{
               "data" => %{
                 "id" => "1234",
                 "attributes" => %{"expiry" => expiry}
               },
               "meta" => %{"valid" => true}
             }
           }}
      end)

      {:ok, license} = License.resolve_license(license_key)

      assert license.valid == true
      assert license.id == "1234"
    end

    test "falls back to Keygen when Atlas responds with an error status" do
      validation_url = License.get_validation_url()
      keygen_validation_url = License.get_keygen_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: 1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Req, :post, fn
        ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 500}}

        ^keygen_validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok,
           %{
             status: 200,
             body: %{
               "data" => %{
                 "id" => "1234",
                 "attributes" => %{"expiry" => expiry}
               },
               "meta" => %{"valid" => true}
             }
           }}
      end)

      {:ok, license} = License.resolve_license(license_key)

      assert license.valid == true
      assert license.id == "1234"
    end

    test "returns an error when Keygen also responds with an error status" do
      validation_url = License.get_validation_url()
      keygen_validation_url = License.get_keygen_validation_url()
      license_key = UUIDv7.generate()

      stub(Req, :post, fn
        ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 500}}

        ^keygen_validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok, %{status: 500}}
      end)

      result = License.resolve_license(license_key)

      assert {:error, "The server to validate the license responded with a 500 status code."} =
               result
    end

    test "falls back to Keygen when the Atlas request errors" do
      validation_url = License.get_validation_url()
      keygen_validation_url = License.get_keygen_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: 1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Req, :post, fn
        ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:error, "atlas error"}

        ^keygen_validation_url, [json: %{meta: %{key: ^license_key}}] ->
          {:ok,
           %{
             status: 200,
             body: %{
               "data" => %{
                 "id" => "1234",
                 "attributes" => %{"expiry" => expiry}
               },
               "meta" => %{"valid" => true}
             }
           }}
      end)

      {:ok, license} = License.resolve_license(license_key)

      assert license.valid == true
      assert license.id == "1234"
    end
  end

  describe "resolve_certificate/2" do
    test "decodes an environment certificate containing whitespace" do
      encoded = Base.encode64("certificate")
      wrapped = String.slice(encoded, 0, 4) <> "\n  " <> String.slice(encoded, 4..-1//1)

      assert License.certificate(wrapped) == "certificate"
    end

    test "returns valid license when certificate is valid with real signed data" do
      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      verify_key = Base.encode16(public_key, case: :lower)

      license_payload = %{
        "data" => %{
          "id" => "test-license-id",
          "type" => "licenses",
          "attributes" => %{
            "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
            "metadata" => %{
              "signingKey" => "test-signing-key-base64"
            }
          }
        }
      }

      encoded_data = license_payload |> JSON.encode!() |> Base.encode64()
      data_to_sign = "license/" <> encoded_data
      signature = :crypto.sign(:eddsa, :none, data_to_sign, [private_key, :ed25519])
      signature_base64 = Base.encode64(signature)

      certificate =
        %{
          "enc" => encoded_data,
          "sig" => signature_base64,
          "alg" => "base64+ed25519"
        }
        |> JSON.encode!()
        |> Base.encode64()

      result = License.resolve_certificate(verify_key, certificate)

      assert {:ok, license} = result
      assert license.id == "test-license-id"
      assert license.valid == true
      assert license.signing_key == "test-signing-key-base64"
    end

    test "returns valid license when certificate is signed by one of the trusted verify keys" do
      {trusted_public_key, _trusted_private_key} = :crypto.generate_key(:eddsa, :ed25519)
      {atlas_public_key, atlas_private_key} = :crypto.generate_key(:eddsa, :ed25519)

      verify_keys = [
        Base.encode16(atlas_public_key, case: :lower),
        Base.encode16(trusted_public_key, case: :lower)
      ]

      license_payload = %{
        "data" => %{
          "id" => "test-license-id",
          "attributes" => %{
            "expiry" => DateTime.utc_now() |> DateTime.shift(day: 1) |> DateTime.to_iso8601(),
            "metadata" => %{"signingKey" => "test-signing-key-base64"}
          }
        }
      }

      encoded_data = license_payload |> JSON.encode!() |> Base.encode64()

      signature =
        :crypto.sign(:eddsa, :none, "license/" <> encoded_data, [atlas_private_key, :ed25519])

      certificate =
        %{"enc" => encoded_data, "sig" => Base.encode64(signature), "alg" => "base64+ed25519"}
        |> JSON.encode!()
        |> Base.encode64()

      assert {:ok, license} = License.resolve_certificate(verify_keys, certificate)
      assert license.id == "test-license-id"
    end

    test "returns error when signature is invalid" do
      {public_key, _private_key} = :crypto.generate_key(:eddsa, :ed25519)
      {_other_public, other_private} = :crypto.generate_key(:eddsa, :ed25519)
      verify_key = Base.encode16(public_key, case: :lower)

      license_payload = %{
        "data" => %{
          "id" => "test-license-id",
          "type" => "licenses",
          "attributes" => %{
            "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
            "metadata" => %{}
          }
        }
      }

      encoded_data = license_payload |> JSON.encode!() |> Base.encode64()
      data_to_sign = "license/" <> encoded_data
      signature = :crypto.sign(:eddsa, :none, data_to_sign, [other_private, :ed25519])
      signature_base64 = Base.encode64(signature)

      certificate =
        %{
          "enc" => encoded_data,
          "sig" => signature_base64,
          "alg" => "base64+ed25519"
        }
        |> JSON.encode!()
        |> Base.encode64()

      result = License.resolve_certificate(verify_key, certificate)

      assert {:error, "Invalid signature"} = result
    end

    test "returns error when certificate has invalid format" do
      verify_key = "58f8d43c65b5a3e200e8ef6ecefa6b700432124527edf50a5b5b0577242c51fd"

      certificate =
        %{
          "data" => "some data"
        }
        |> JSON.encode!()
        |> Base.encode64()

      result = License.resolve_certificate(verify_key, certificate)

      assert {:error, "Invalid certificate format - missing required fields"} = result
    end

    test "returns error when certificate is not valid base64" do
      verify_key = "58f8d43c65b5a3e200e8ef6ecefa6b700432124527edf50a5b5b0577242c51fd"
      certificate = "not-valid-base64!!!"

      result = License.resolve_certificate(verify_key, certificate)

      assert {:error, "Failed to decode base64 certificate"} = result
    end

    test "returns error when certificate contains invalid JSON" do
      verify_key = "58f8d43c65b5a3e200e8ef6ecefa6b700432124527edf50a5b5b0577242c51fd"
      certificate = Base.encode64("not json at all")

      result = License.resolve_certificate(verify_key, certificate)

      assert {:error, _} = result
    end
  end

  describe "resolve_certificate/2 with the hybrid ed25519+mldsa65 format" do
    setup do
      {ed_public, ed_private} = :crypto.generate_key(:eddsa, :ed25519)
      mldsa_seed = MLDSA.generate_seed()
      {:ok, mldsa_public} = MLDSA.public_key(mldsa_seed)

      trust = %{
        ed25519: [Base.encode16(ed_public, case: :lower)],
        mldsa65: [Base.encode16(mldsa_public, case: :lower)],
        algorithms: [License.legacy_algorithm(), License.hybrid_algorithm()]
      }

      %{trust: trust, ed_private: ed_private, mldsa_seed: mldsa_seed}
    end

    test "accepts a license with both signatures", %{trust: trust} = keys do
      assert {:ok, license} = License.resolve_certificate(trust, hybrid_certificate(keys))
      assert license.id == "hybrid-license-id"
      assert license.valid == true
    end

    test "refuses a valid Ed25519 signature without a valid ML-DSA signature", %{trust: trust} = keys do
      {:ok, other_seed_signature} = MLDSA.sign("license/" <> encoded_license(), MLDSA.generate_seed())

      for mldsa_sig <- [:omit, "", "not base64!", Base.encode64(other_seed_signature)] do
        certificate = hybrid_certificate(keys, mldsa_sig: mldsa_sig)
        assert {:error, _} = License.resolve_certificate(trust, certificate), inspect(mldsa_sig)
      end
    end

    test "refuses a valid ML-DSA signature without a valid Ed25519 signature", %{trust: trust} = keys do
      {_public, other_private} = :crypto.generate_key(:eddsa, :ed25519)
      forged = :crypto.sign(:eddsa, :none, "license/" <> encoded_license(), [other_private, :ed25519])

      for ed_sig <- [:omit, Base.encode64(forged)] do
        certificate = hybrid_certificate(keys, ed_sig: ed_sig)
        assert {:error, _} = License.resolve_certificate(trust, certificate), inspect(ed_sig)
      end
    end

    test "refuses signatures over another license", %{trust: trust} = keys do
      valid = keys |> hybrid_certificate() |> decode_envelope()
      tampered = %{valid | "enc" => encoded_license("another-license-id")}

      assert {:error, "Invalid signature"} = License.resolve_certificate(trust, encode_envelope(tampered))
    end

    test "refuses a hybrid license when no ML-DSA key is trusted", %{trust: trust} = keys do
      assert {:error, "Invalid signature"} =
               License.resolve_certificate(%{trust | mldsa65: []}, hybrid_certificate(keys))
    end

    # A release that cannot check ML-DSA (no pinned key, or the NIF failed to
    # load) must keep booting once Atlas issues hybrid files, as releases from
    # before the format do.
    test "verifies hybrid files on Ed25519 alone in a release that cannot check ML-DSA", %{trust: trust} = keys do
      {_public, other_private} = :crypto.generate_key(:eddsa, :ed25519)
      forged = :crypto.sign(:eddsa, :none, "license/" <> encoded_license(), [other_private, :ed25519])

      for reason <- [:unpinned, :nif_not_loaded] do
        unchecked = Map.put(%{trust | mldsa65: []}, :mldsa65_unavailable, reason)

        assert {:ok, %{id: "hybrid-license-id"}} = License.resolve_certificate(unchecked, hybrid_certificate(keys))
        assert {:ok, _} = License.resolve_certificate(unchecked, hybrid_certificate(keys, mldsa_sig: :omit))

        assert {:error, "Invalid signature"} =
                 License.resolve_certificate(unchecked, hybrid_certificate(keys, ed_sig: Base.encode64(forged)))

        assert {:error, "Invalid signature"} =
                 License.resolve_certificate(
                   %{unchecked | algorithms: [License.hybrid_algorithm()]},
                   hybrid_certificate(keys)
                 )
      end
    end

    test "refuses algorithms outside the accepted list", %{trust: trust} = keys do
      legacy = keys |> hybrid_certificate() |> decode_envelope() |> Map.put("alg", "base64+ed25519")

      assert {:ok, _} = License.resolve_certificate(trust, encode_envelope(legacy))

      assert {:error, "Unsupported license algorithm" <> message} =
               License.resolve_certificate(%{trust | algorithms: [License.hybrid_algorithm()]}, encode_envelope(legacy))

      assert message =~ "Ask contact@tuist.dev for a new license file"

      for alg <- ["base64+mldsa65", "none", "BASE64+ED25519"] do
        certificate = legacy |> Map.put("alg", alg) |> encode_envelope()
        assert {:error, "Unsupported license algorithm" <> _} = License.resolve_certificate(trust, certificate)
      end
    end

    test "applies TUIST_LICENSE_ALGORITHMS when given Ed25519 keys alone", %{trust: trust} = keys do
      legacy = keys |> hybrid_certificate() |> decode_envelope() |> Map.put("alg", "base64+ed25519") |> encode_envelope()

      stub(Tuist.Environment, :license_algorithms, fn -> nil end)
      assert {:ok, _} = License.resolve_certificate(trust.ed25519, legacy)

      stub(Tuist.Environment, :license_algorithms, fn -> "base64+ed25519+mldsa65" end)
      assert {:error, "Unsupported license algorithm" <> _} = License.resolve_certificate(trust.ed25519, legacy)
    end

    test "requires both signatures in the legacy data-shaped envelope", %{trust: trust} = keys do
      envelope = keys |> hybrid_certificate() |> decode_envelope()
      {enc, envelope} = Map.pop(envelope, "enc")
      data_shaped = Map.put(envelope, "data", enc)

      assert {:ok, _} = License.resolve_certificate(trust, encode_envelope(data_shaped))

      assert {:error, "Invalid signature"} =
               License.resolve_certificate(trust, data_shaped |> Map.delete("mldsa65_sig") |> encode_envelope())
    end

    # Reissuing a license in the other format, as when Atlas turns hybrid
    # issuance on or off, must give the same license either way.
    test "resolves a license reissued in either format to the same license", %{trust: trust} = keys do
      hybrid = hybrid_certificate(keys)
      legacy = hybrid |> decode_envelope() |> Map.delete("mldsa65_sig") |> Map.put("alg", "base64+ed25519")

      assert {:ok, from_hybrid} = License.resolve_certificate(trust, hybrid)
      assert {:ok, from_legacy} = License.resolve_certificate(trust, encode_envelope(legacy))
      assert from_hybrid.algorithm == "base64+ed25519+mldsa65"
      assert from_legacy.algorithm == "base64+ed25519"
      assert %{from_hybrid | algorithm: nil} == %{from_legacy | algorithm: nil}

      # An operator who required the hybrid format refuses a reissued Ed25519-only file.
      assert {:error, "Unsupported license algorithm" <> _} =
               License.resolve_certificate(%{trust | algorithms: [License.hybrid_algorithm()]}, encode_envelope(legacy))
    end
  end

  describe "accepted_algorithms/0" do
    test "accepts both formats by default" do
      stub(Tuist.Environment, :license_algorithms, fn -> nil end)

      assert License.accepted_algorithms() == ["base64+ed25519", "base64+ed25519+mldsa65"]
    end

    test "narrows to the algorithms TUIST_LICENSE_ALGORITHMS names" do
      stub(Tuist.Environment, :license_algorithms, fn -> " base64+ed25519+mldsa65 , made-up " end)

      assert License.accepted_algorithms() == ["base64+ed25519+mldsa65"]
    end

    test "accepts nothing when it names no known algorithm" do
      stub(Tuist.Environment, :license_algorithms, fn -> "made-up" end)

      assert License.accepted_algorithms() == []
    end

    # Once a release drops base64+ed25519 from its default, the variable must
    # not bring Ed25519-only files back.
    test "never widens the release default" do
      stub(Tuist.Environment, :license_algorithms, fn -> "base64+ed25519,base64+ed25519+mldsa65" end)

      assert License.accepted_algorithms(["base64+ed25519+mldsa65"]) == ["base64+ed25519+mldsa65"]
    end
  end

  defp encoded_license(id \\ "hybrid-license-id") do
    %{
      "data" => %{
        "id" => id,
        "attributes" => %{
          "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
          "metadata" => %{"signingKey" => "signing-key"}
        }
      }
    }
    |> JSON.encode!()
    |> Base.encode64()
  end

  defp hybrid_certificate(%{ed_private: ed_private, mldsa_seed: mldsa_seed}, overrides \\ []) do
    enc = encoded_license()
    message = "license/" <> enc
    {:ok, mldsa_signature} = MLDSA.sign(message, mldsa_seed)

    signatures = %{
      "sig" =>
        Keyword.get(overrides, :ed_sig, Base.encode64(:crypto.sign(:eddsa, :none, message, [ed_private, :ed25519]))),
      "mldsa65_sig" => Keyword.get(overrides, :mldsa_sig, Base.encode64(mldsa_signature))
    }

    signatures
    |> Map.reject(fn {_field, value} -> value == :omit end)
    |> Map.merge(%{"enc" => enc, "alg" => "base64+ed25519+mldsa65"})
    |> encode_envelope()
  end

  defp encode_envelope(envelope), do: envelope |> JSON.encode!() |> Base.encode64()
  defp decode_envelope(certificate), do: certificate |> Base.decode64!() |> JSON.decode!()

  describe "get_license/1 dispatching on TUIST_LICENSE" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      stub(Tuist.Environment, :license_key, fn -> nil end)
      stub(Tuist.Environment, :license_certificate_base64, fn -> nil end)
      stub(Tuist.Environment, :license_verify_key, fn -> nil end)

      :ok
    end

    test "treats a plain license key value as an online license" do
      validation_url = License.get_validation_url()
      expiry = DateTime.utc_now() |> DateTime.shift(day: 1) |> Timex.format!("{RFC3339}")
      license_key = UUIDv7.generate()

      stub(Tuist.Environment, :license_key, fn -> license_key end)

      stub(Req, :post, fn ^validation_url, [json: %{meta: %{key: ^license_key}}] ->
        {:ok,
         %{
           status: 200,
           body: %{
             "data" => %{
               "id" => "1234",
               "attributes" => %{
                 "expiry" => expiry,
                 "metadata" => %{"signingKey" => "test-key"}
               }
             },
             "meta" => %{"valid" => true}
           }
         }}
      end)

      assert {:ok, license} = License.get_license()
      assert license.id == "1234"
      assert license.valid == true
    end

    test "treats a base64-encoded certificate value as an air-gapped license" do
      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      verify_key = Base.encode16(public_key, case: :lower)
      stub(Tuist.Environment, :license_verify_key, fn -> verify_key end)

      license_payload = %{
        "data" => %{
          "id" => "air-gapped-id",
          "attributes" => %{
            "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
            "metadata" => %{"signingKey" => "signing-key"}
          }
        }
      }

      encoded_data = license_payload |> JSON.encode!() |> Base.encode64()

      signature =
        :crypto.sign(:eddsa, :none, "license/" <> encoded_data, [private_key, :ed25519])

      certificate =
        %{"enc" => encoded_data, "sig" => Base.encode64(signature), "alg" => "base64+ed25519"}
        |> JSON.encode!()
        |> Base.encode64()

      stub(Tuist.Environment, :license_key, fn -> certificate end)

      {result, log} = with_log(fn -> License.get_license() end)

      assert {:ok, license} = result
      assert license.id == "air-gapped-id"
      assert license.valid == true
      # A later release refuses Ed25519-only files, so the operator must hear
      # about it while this one still runs.
      assert log =~ "license air-gapped-id has only an Ed25519 signature"
    end

    test "treats a PEM-wrapped certificate value as an air-gapped license" do
      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      verify_key = Base.encode16(public_key, case: :lower)
      stub(Tuist.Environment, :license_verify_key, fn -> verify_key end)

      license_payload = %{
        "data" => %{
          "id" => "pem-wrapped-id",
          "attributes" => %{
            "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
            "metadata" => %{"signingKey" => "signing-key"}
          }
        }
      }

      encoded_data = license_payload |> JSON.encode!() |> Base.encode64()

      signature =
        :crypto.sign(:eddsa, :none, "license/" <> encoded_data, [private_key, :ed25519])

      certificate_body =
        %{"enc" => encoded_data, "sig" => Base.encode64(signature), "alg" => "base64+ed25519"}
        |> JSON.encode!()
        |> Base.encode64()

      wrapped =
        "-----BEGIN LICENSE FILE-----\n" <>
          certificate_body <> "\n-----END LICENSE FILE-----\n"

      stub(Tuist.Environment, :license_key, fn -> wrapped end)

      assert {:ok, license} = License.get_license()
      assert license.id == "pem-wrapped-id"
    end
  end

  # The deployed `TUIST_LICENSE_CERTIFICATE_BASE64` secret is base64 wrapped
  # around a PEM-armored certificate whose body is itself base64 JSON, which
  # is why `certificate/1` decodes once before `resolve_certificate/2`
  # strips the armor and decodes again. Reading it as a single layer sent
  # canary, the registry sync and the processor into a boot crash loop.
  describe "get_license/1 and assert_valid!/1 with the doubly encoded certificate secret" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      stub(Tuist.Environment, :license_key, fn -> nil end)
      stub(Tuist.Environment, :license_certificate_base64, fn -> nil end)

      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      verify_key = Base.encode16(public_key, case: :lower)
      stub(Tuist.Environment, :license_verify_key, fn -> verify_key end)

      %{env_value: doubly_encoded_certificate(private_key)}
    end

    test "resolves the value of TUIST_LICENSE_CERTIFICATE_BASE64", %{env_value: env_value} do
      stub(Tuist.Environment, :license_certificate_base64, fn -> env_value end)

      assert {:ok, license} = License.get_license()
      assert license.id == "doubly-encoded-id"
      assert license.valid == true
    end

    test "resolves the same value when it arrives as TUIST_LICENSE", %{env_value: env_value} do
      stub(Tuist.Environment, :license_key, fn -> env_value end)

      assert {:ok, license} = License.get_license()
      assert license.id == "doubly-encoded-id"
      assert license.valid == true
    end

    test "boots with TUIST_LICENSE_CERTIFICATE_BASE64 set", %{env_value: env_value} do
      validate_on_boot()
      stub(Tuist.Environment, :license_certificate_base64, fn -> env_value end)

      assert License.assert_valid!() == :ok
    end

    test "boots with only TUIST_LICENSE set", %{env_value: env_value} do
      validate_on_boot()
      stub(Tuist.Environment, :license_key, fn -> env_value end)

      assert License.assert_valid!() == :ok
    end
  end

  # assert_valid!/1 skips validation in dev and test builds, and only those
  # builds trust the throwaway key these files are signed with. Report a
  # release build to assert_valid!/1's own check, its first test?/0 call, and
  # a test build to the verify-key lookup after it.
  defp validate_on_boot do
    stub(Tuist.Environment, :dev?, fn -> false end)
    stub(Tuist.Environment, :test?, fn -> true end)
    expect(Tuist.Environment, :test?, fn -> false end)
  end

  defp doubly_encoded_certificate(private_key) do
    license_payload = %{
      "data" => %{
        "id" => "doubly-encoded-id",
        "attributes" => %{
          "expiry" => DateTime.utc_now() |> DateTime.shift(day: 30) |> DateTime.to_iso8601(),
          "metadata" => %{"signingKey" => "signing-key"}
        }
      }
    }

    encoded_data = license_payload |> JSON.encode!() |> Base.encode64()
    signature = :crypto.sign(:eddsa, :none, "license/" <> encoded_data, [private_key, :ed25519])

    certificate_body =
      %{"enc" => encoded_data, "sig" => Base.encode64(signature), "alg" => "base64+ed25519"}
      |> JSON.encode!()
      |> Base.encode64()

    Base.encode64("-----BEGIN LICENSE FILE-----\n" <> certificate_body <> "\n-----END LICENSE FILE-----\n")
  end

  describe "ed25519_verify_keys/0" do
    test "trusts the Atlas and Keygen verify keys without extra configuration" do
      stub(Tuist.Environment, :license_verify_key, fn -> nil end)

      assert License.ed25519_verify_keys() == [
               License.atlas_ed25519_verify_key(),
               License.ed25519_verify_key()
             ]
    end

    test "trusts an additional verify key from the environment" do
      verify_key = Base.encode16(:crypto.strong_rand_bytes(32), case: :lower)
      stub(Tuist.Environment, :license_verify_key, fn -> verify_key end)

      assert License.ed25519_verify_keys() == [
               verify_key,
               License.atlas_ed25519_verify_key(),
               License.ed25519_verify_key()
             ]
    end

    # An operator who could add a trusted key could sign their own license.
    test "a release build refuses a license signed by a key from the environment" do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :license_certificate_base64, fn -> nil end)

      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      stub(Tuist.Environment, :license_verify_key, fn -> Base.encode16(public_key, case: :lower) end)
      stub(Tuist.Environment, :license_key, fn -> doubly_encoded_certificate(private_key) end)

      assert License.ed25519_verify_keys() == [License.atlas_ed25519_verify_key(), License.ed25519_verify_key()]

      assert_raise RuntimeError, ~r/Invalid signature/, fn -> License.assert_valid!() end
    end
  end
end
