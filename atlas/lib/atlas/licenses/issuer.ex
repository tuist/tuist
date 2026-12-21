defmodule Atlas.Licenses.Issuer do
  @moduledoc """
  Issues online license credentials and signs files in Tuist's air-gapped license format.

  ## Signature formats

    * `base64+ed25519`: an Ed25519 signature in `sig`. Every server release
      accepts it.
    * `base64+ed25519+mldsa65`: the same Ed25519 `sig` plus an ML-DSA-65
      signature in `mldsa65_sig`, both over `"license/" <> enc`. Servers that
      know the format require both; releases before it ignore `alg` and
      `mldsa65_sig` and verify `sig` alone, so they accept it too.
      `Tuist.License` documents verification.

  ## Choosing the format

  Atlas issues `base64+ed25519` unless `ATLAS_LICENSE_MLDSA65_SIGNING_SEED`
  is set, so deploying this code changes nothing. With the seed set, files
  for the licenses in `ATLAS_LICENSE_MLDSA65_SCOPE` (comma-separated license
  or account IDs; unset means every license, `none` means no license) are
  hybrid and the rest stay Ed25519-only. The format is chosen at each checkout, so a customer gets the
  current format by checking their license out again.

  Atlas refuses to check out a hybrid file, rather than issue one servers
  would reject, when the seed is malformed or its public key differs from the
  one pinned in `priv/licenses/mldsa65_verify_key.hex`, which must equal the
  server's `server/priv/license/atlas_mldsa65_verify_key.hex`.
  `mix atlas.licenses.mldsa65_key` generates a key and pins it in both files.

  `server/docs/license-signatures.md` is the rollout and revert runbook.
  """

  alias Atlas.Licenses.Config
  alias Atlas.Licenses.License

  @certificate_header "-----BEGIN LICENSE FILE-----"
  @certificate_footer "-----END LICENSE FILE-----"

  def issue(%Date{} = expires_on) do
    key = "tuist_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    %{
      key: key,
      key_hash: key_hash(key),
      signing_key: Base.encode64(:crypto.strong_rand_bytes(32)),
      expires_on: expires_on
    }
  end

  def key_hash(key) when is_binary(key), do: :crypto.hash(:sha256, key)

  def validation_payload(nil), do: %{data: nil, meta: %{valid: false}}

  def validation_payload(%License{} = license) do
    %{
      data: license_data(license),
      meta: %{valid: active?(license)}
    }
  end

  def certificate(%License{} = license) do
    with {:ok, private_key} <- private_key() do
      encoded_data = license |> license_payload() |> JSON.encode!() |> Base.encode64()

      message = "license/" <> encoded_data
      signature = :crypto.sign(:eddsa, :none, message, [private_key, :ed25519])
      envelope = %{enc: encoded_data, sig: Base.encode64(signature), alg: "base64+ed25519"}

      with {:ok, envelope} <- add_mldsa65_signature(envelope, message, license) do
        encoded_certificate =
          envelope
          |> JSON.encode!()
          |> Base.encode64()
          |> wrap_lines()

        {:ok, Enum.join([@certificate_header, encoded_certificate, @certificate_footer], "\n")}
      end
    end
  end

  defp add_mldsa65_signature(envelope, message, license) do
    if mldsa65_in_scope?(license) do
      with {:ok, seed} <- pinned_mldsa65_seed(),
           {:ok, signature} <- MLDSA.sign(message, seed) do
        {:ok, envelope |> Map.put(:alg, "base64+ed25519+mldsa65") |> Map.put(:mldsa65_sig, Base.encode64(signature))}
      end
    else
      {:ok, envelope}
    end
  end

  defp mldsa65_in_scope?(license) do
    case {Config.mldsa65_signing_seed(), Config.mldsa65_scope()} do
      {nil, _scope} -> false
      {_seed, :all} -> true
      {_seed, ids} -> license.id in ids or license.account_id in ids
    end
  end

  defp pinned_mldsa65_seed do
    with {:ok, seed} <- mldsa65_seed(),
         {:ok, public_key} <- MLDSA.public_key(seed) do
      case Config.mldsa65_verify_key() do
        nil ->
          {:error, :mldsa65_key_not_pinned}

        pinned ->
          if Base.encode16(public_key, case: :lower) == pinned,
            do: {:ok, seed},
            else: {:error, :mldsa65_seed_not_pinned}
      end
    end
  end

  @doc """
  The `alg` of a certificate this module issued, which audits record so the
  switch to the hybrid format can be tracked.
  """
  def certificate_algorithm(certificate) do
    certificate
    |> String.replace(~r/-----.*?-----/s, "")
    |> String.replace(~r/\s/, "")
    |> Base.decode64!()
    |> JSON.decode!()
    |> Map.fetch!("alg")
  end

  @doc """
  The hex-encoded ML-DSA-65 public key of the configured seed, to compare
  with the pinned key.
  """
  def mldsa65_public_key do
    with {:ok, seed} <- mldsa65_seed(),
         {:ok, public_key} <- MLDSA.public_key(seed) do
      {:ok, Base.encode16(public_key, case: :lower)}
    end
  end

  defp mldsa65_seed do
    case Config.mldsa65_signing_seed() do
      nil ->
        {:error, :mldsa65_seed_not_configured}

      encoded ->
        case Base.decode64(encoded) do
          {:ok, seed} when byte_size(seed) == 32 -> {:ok, seed}
          _other -> {:error, :invalid_mldsa65_seed}
        end
    end
  end

  def public_key do
    with {:ok, private_key} <- private_key() do
      {public_key, _private_key} = :crypto.generate_key(:eddsa, :ed25519, private_key)
      {:ok, Base.encode16(public_key, case: :lower)}
    end
  end

  defp private_key do
    Config.signing_private_key() |> decode_private_key()
  end

  defp decode_private_key(nil), do: {:error, :signing_key_not_configured}

  defp decode_private_key(encoded_key) when is_binary(encoded_key) do
    case Base.decode64(encoded_key) do
      {:ok, key} when byte_size(key) == 32 -> {:ok, key}
      _other -> {:error, :invalid_signing_key}
    end
  end

  defp license_payload(license), do: %{data: license_data(license)}

  defp license_data(license) do
    %{
      id: license.id,
      type: "licenses",
      attributes: %{
        expiry: expiration_datetime(license.expires_on),
        metadata: %{signingKey: license.signing_key}
      }
    }
  end

  defp expiration_datetime(expires_on) do
    expires_on
    |> DateTime.new!(~T[23:59:59], "Etc/UTC")
    |> DateTime.to_iso8601()
  end

  defp active?(license), do: not Date.before?(license.expires_on, Date.utc_today())

  defp wrap_lines(contents) do
    contents
    |> String.codepoints()
    |> Enum.chunk_every(64)
    |> Enum.map_join("\n", &Enum.join/1)
  end
end
