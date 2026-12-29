defmodule Tuist.License do
  @moduledoc ~S"""
  Interface to check the environment licenses.

  ## Air-gapped license files

  A license file is base64 JSON with the signed license in `enc` and the
  algorithm in `alg`. Every signature covers `"license/" <> enc`.

    * `base64+ed25519`: `sig` is an Ed25519 signature. Keygen and Atlas
      issued these before post-quantum signatures, and they stay valid
      for their whole lifetime.
    * `base64+ed25519+mldsa65`: `sig` is the same Ed25519 signature and
      `mldsa65_sig` an ML-DSA-65 (FIPS 204) signature by Atlas's pinned
      ML-DSA key. Both must verify. Servers that predate the format ignore
      `alg` and `mldsa65_sig` and verify `sig` alone, so Atlas can issue
      these to every server.

  Any other `alg` is refused. `accepted_algorithms/0` lists what this server
  accepts; `TUIST_LICENSE_ALGORITHMS` (comma-separated) can only narrow it, so
  an operator can require the hybrid format today but cannot re-enable a
  format a release dropped. Release builds trust only the pinned keys, never
  one from the environment. A later release drops
  `base64+ed25519` from the default once every license in the field has been
  reissued, which is what makes forging an Ed25519 signature no longer enough.
  `docs/license-signatures.md` is the rollout and revert runbook.
  """

  alias Tuist.KeyValueStore

  require Logger

  @atlas_validation_url "https://atlas.tuist.dev/api/licenses/actions/validate-key"
  @keygen_validation_url "https://api.keygen.sh/v1/accounts/cce51171-9339-4430-8441-73bb5abd9a5c/licenses/actions/validate-key"

  @legacy_algorithm "base64+ed25519"
  @hybrid_algorithm "base64+ed25519+mldsa65"

  @enforce_keys [:id, :features, :expiration_date, :valid]
  defstruct [:id, :features, :expiration_date, :valid, :signing_key, :algorithm]

  def get_validation_url do
    @atlas_validation_url
  end

  def get_keygen_validation_url do
    @keygen_validation_url
  end

  def sign(value) when is_binary(value) do
    if Tuist.Environment.dev?() or Tuist.Environment.test?() do
      nil
    else
      {:ok, %{signing_key: key_base64}} = get_license()
      key = Base.decode64!(key_base64)
      signature = :crypto.mac(:hmac, :sha256, key, value)
      Base.encode64(signature)
    end
  end

  def get_license(opts \\ []) do
    ttl = Keyword.get(opts, :ttl, to_timeout(day: 1))

    KeyValueStore.get_or_update(
      [__MODULE__, "license"],
      [ttl: ttl, cache: :license, cache_errors: false],
      fn ->
        # Bound upstream retries during an outage without retaining failures for
        # the successful license's day-long TTL. Successful validations still
        # populate the outer cache; the short inner entry also coalesces retries.
        KeyValueStore.get_or_update(
          [__MODULE__, "validation"],
          [ttl: min(ttl, to_timeout(second: 10)), cache: :license],
          &fetch_license/0
        )
      end
    )
  end

  def get_cached_license do
    KeyValueStore.get([__MODULE__, "license"], cache: :license)
  end

  defp fetch_license do
    cond do
      encoded = Tuist.Environment.license_certificate_base64() ->
        resolve_air_gapped(certificate(encoded))

      value = Tuist.Environment.license_key() ->
        case air_gapped_certificate(value) do
          {:ok, certificate} -> resolve_air_gapped(certificate)
          :error -> resolve_license(value)
        end

      true ->
        {:error, :license_not_found}
    end
  end

  # Warns, at boot and on each daily revalidation, while the server runs on a
  # file a later release will refuse (Atlas's Ed25519-only files and every
  # Keygen certificate), so the operator replaces it before upgrading rather
  # than finding out when the upgraded server refuses to start.
  defp resolve_air_gapped(certificate) do
    with {:ok, %__MODULE__{algorithm: @legacy_algorithm} = license} <- resolve_certificate(trust(), certificate) do
      Logger.warning(
        "The license file for license #{license.id} has only an Ed25519 signature (#{@legacy_algorithm}). " <>
          "A future Tuist release will refuse it and fail to start. Ask contact@tuist.dev for a new license " <>
          "file (#{@hybrid_algorithm}) and replace this one before upgrading; every release accepts the new file."
      )

      {:ok, license}
    end
  end

  # The value behind TUIST_LICENSE_KEY, TUIST_LICENSE or the license secret is
  # either an online key or an air-gapped certificate. A certificate arrives bare
  # or PEM-armored, and either as is or wrapped in one more layer of base64, which
  # is the shape TUIST_LICENSE_CERTIFICATE_BASE64 has always carried. Anything
  # else is an online license key.
  defp air_gapped_certificate(value) when is_binary(value) do
    candidates =
      case Base.decode64(value, ignore: :whitespace) do
        {:ok, decoded} -> [value, decoded]
        :error -> [value]
      end

    Enum.find_value(candidates, :error, fn candidate ->
      if certificate?(candidate), do: {:ok, candidate}
    end)
  end

  defp air_gapped_certificate(_), do: :error

  defp certificate?(candidate) do
    if String.contains?(candidate, "-----BEGIN") do
      true
    else
      stripped =
        candidate
        |> String.replace(~r/-----.*?-----/s, "")
        |> String.replace(~r/\s/, "")
        |> String.trim()

      with {:ok, decoded} <- Base.decode64(stripped),
           {:ok, payload} <- JSON.decode(decoded) do
        match?(%{"enc" => _, "sig" => _, "alg" => _}, payload) or
          match?(%{"data" => _, "sig" => _, "alg" => _}, payload)
      else
        _ -> false
      end
    end
  end

  # Ed25519 128-bit Verify Key
  def ed25519_verify_key do
    "58f8d43c65b5a3e200e8ef6ecefa6b700432124527edf50a5b5b0577242c51fd"
  end

  # Ed25519 verify key for the air-gapped license files issued by Atlas
  def atlas_ed25519_verify_key do
    "8811b8ea16b76b3bc64bdd668d8843701ef45b7ab045d82ca2ac9ee3df5ad013"
  end

  # TUIST_LICENSE_VERIFY_KEY (or the license.verify_key secret) lets dev and
  # test builds verify files they sign themselves. Release builds ignore it:
  # trusting a key the operator configures would let them sign their own
  # license.
  def ed25519_verify_keys do
    configured =
      if Tuist.Environment.dev?() or Tuist.Environment.test?(),
        do: [Tuist.Environment.license_verify_key()],
        else: []

    (configured ++ [atlas_ed25519_verify_key(), ed25519_verify_key()])
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  # ML-DSA-65 verify key for the air-gapped license files issued by Atlas. It
  # is pinned in the release and cannot be configured, so trusting another key
  # takes a release. `mix atlas.licenses.mldsa65_key` writes it; until then the
  # file is empty and hybrid files are verified on their Ed25519 signature
  # alone, with a warning (see verify_hybrid/3).
  #
  # A malformed key never compiles. An empty one fails only self-hosted
  # production builds (TUIST_HOSTED unset or 0, the public release images),
  # which must not ship without it, and never managed builds, so it cannot
  # block a managed deploy or revert.
  @atlas_mldsa65_verify_key_path Path.expand("../../priv/license/atlas_mldsa65_verify_key.hex", __DIR__)
  @external_resource @atlas_mldsa65_verify_key_path
  @atlas_mldsa65_verify_key @atlas_mldsa65_verify_key_path |> File.read!() |> String.trim()

  case Base.decode16(@atlas_mldsa65_verify_key, case: :lower) do
    {:ok, key} when byte_size(key) == 1952 ->
      :ok

    _ ->
      self_hosted_prod_build? =
        Code.ensure_loaded?(Mix) and Mix.env() == :prod and
          System.get_env("TUIST_HOSTED", "0") in ["", "0", "false"] and
          System.get_env("TUIST_CLOUD_HOSTED", "0") in ["", "0", "false"]

      if @atlas_mldsa65_verify_key != "" or self_hosted_prod_build? do
        raise CompileError,
          description: "#{@atlas_mldsa65_verify_key_path} must hold a 1952-byte ML-DSA-65 public key in lowercase hex"
      end
  end

  def atlas_mldsa65_verify_key, do: @atlas_mldsa65_verify_key

  def mldsa65_verify_keys do
    Enum.reject([atlas_mldsa65_verify_key()], &(&1 == ""))
  end

  def legacy_algorithm, do: @legacy_algorithm
  def hybrid_algorithm, do: @hybrid_algorithm

  @default_algorithms [@legacy_algorithm, @hybrid_algorithm]

  @doc """
  The license algorithms this server accepts: the release's `default`, narrowed
  to the ones `TUIST_LICENSE_ALGORITHMS` names. The variable can only narrow,
  so it cannot bring back an algorithm a release dropped, and a list naming
  none of the defaults accepts no license at all.
  """
  def accepted_algorithms(default \\ @default_algorithms) do
    case Tuist.Environment.license_algorithms() do
      value when is_binary(value) and value != "" ->
        names = value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
        Enum.filter(default, &(&1 in names))

      _ ->
        default
    end
  end

  @doc """
  The keys and algorithms license files are verified against.
  """
  def trust do
    %{
      ed25519: ed25519_verify_keys(),
      mldsa65: mldsa65_verify_keys(),
      algorithms: accepted_algorithms(),
      mldsa65_unavailable: mldsa65_unavailable()
    }
  end

  defp mldsa65_unavailable do
    cond do
      atlas_mldsa65_verify_key() == "" -> :unpinned
      not MLDSA.available?() -> :nif_not_loaded
      true -> nil
    end
  end

  def certificate(encoded \\ Tuist.Environment.license_certificate_base64()) do
    Base.decode64!(encoded, ignore: :whitespace)
  end

  @doc """
  Resolves a license from a certificate, verifying its signatures against
  `trust`: a map shaped like `trust/0`, or Ed25519 verify keys alone, which
  are completed with this server's ML-DSA keys and accepted algorithms.

  Returns {:ok, %Tuist.License{}} if valid, {:error, reason} otherwise.
  """
  def resolve_certificate(trust \\ trust(), certificate \\ certificate()) do
    trust = normalize_trust(trust)

    cert_content =
      certificate
      |> String.replace(~r/-----.*?-----/s, "")
      |> String.replace(~r/\s/, "")
      |> String.trim()

    with {:ok, decoded} <- Base.decode64(cert_content),
         {:ok, payload} <- JSON.decode(decoded) do
      case payload do
        %{"enc" => enc_data, "sig" => _, "alg" => _} ->
          verify_and_build_license(trust, enc_data, payload)

        %{"data" => data, "sig" => _, "alg" => _} ->
          verify_and_build_license(trust, data, payload)

        _ ->
          {:error, "Invalid certificate format - missing required fields"}
      end
    else
      :error ->
        {:error, "Failed to decode base64 certificate"}

      {:error, reason} ->
        {:error, "Invalid certificate JSON: #{inspect(reason)}"}
    end
  end

  defp normalize_trust(%{} = trust) do
    Map.merge(%{ed25519: [], mldsa65: [], algorithms: [], mldsa65_unavailable: nil}, trust)
  end

  defp normalize_trust(ed25519_verify_keys) do
    %{trust() | ed25519: List.wrap(ed25519_verify_keys)}
  end

  defp verify_and_build_license(trust, enc_data, payload) do
    with :ok <- verify_license_signatures(trust, "license/" <> enc_data, payload),
         {:ok, decoded} <- decode_license_data(enc_data),
         {:ok, license_data} <- decode_license_json(decoded),
         {:ok, license} <- build_license_struct(license_data) do
      {:ok, %{license | algorithm: payload["alg"]}}
    else
      :error ->
        {:error, "Failed to decode verify key or signature"}

      {:error, :unsupported_algorithm} ->
        if payload["alg"] == @legacy_algorithm do
          {:error,
           "Unsupported license algorithm: this server does not accept license files with only an Ed25519 " <>
             "signature (#{@legacy_algorithm}). Ask contact@tuist.dev for a new license file " <>
             "(#{@hybrid_algorithm}); it works on this and every earlier release."}
        else
          {:error, "Unsupported license algorithm: #{inspect(payload["alg"])}"}
        end

      {:error, :invalid_signature} ->
        {:error, "Invalid signature"}

      {:error, :failed_to_decode_license_data} ->
        {:error, "Failed to decode license data"}

      {:error, :failed_to_parse_license_data} ->
        {:error, "Failed to parse license data"}
    end
  end

  # Verification is fail-closed: an algorithm outside `trust.algorithms`, a
  # missing or undecodable signature, and an empty key list all refuse the
  # license, and the hybrid format needs both signatures to verify.
  defp verify_license_signatures(trust, message, %{"alg" => alg} = payload) do
    cond do
      alg not in trust.algorithms -> {:error, :unsupported_algorithm}
      alg == @legacy_algorithm -> verify_ed25519(trust.ed25519, message, payload["sig"])
      alg == @hybrid_algorithm -> verify_hybrid(trust, message, payload)
      true -> {:error, :unsupported_algorithm}
    end
  end

  # A release that cannot check ML-DSA, because it was built without a pinned
  # key (the self-hosted build waiver) or its NIF failed to load, must not turn
  # away every license Atlas issues once it signs hybrid files, since that
  # fails the boot-time license check and only another release could fix it.
  # It verifies them as servers that predate the format do, on `sig` alone,
  # while it still accepts that format, so this weakens nothing: a forger can
  # already present an Ed25519-only file.
  defp verify_hybrid(%{mldsa65_unavailable: reason} = trust, message, payload) when reason != nil do
    if @legacy_algorithm in trust.algorithms do
      Logger.warning(
        "The license's post-quantum signature is not checked (#{reason}): " <>
          if(reason == :unpinned,
            do: "this release pins no ML-DSA-65 license key. Upgrade to a release that pins it.",
            else: "the ML-DSA NIF failed to load. Check the release's mldsa_nif library."
          )
      )

      verify_ed25519(trust.ed25519, message, payload["sig"])
    else
      {:error, :invalid_signature}
    end
  end

  defp verify_hybrid(trust, message, payload) do
    with :ok <- verify_ed25519(trust.ed25519, message, payload["sig"]) do
      verify_mldsa65(trust.mldsa65, message, payload["mldsa65_sig"])
    end
  end

  defp verify_ed25519(verify_keys, message, signature) when is_binary(signature) do
    with {:ok, public_keys} <- decode_verify_keys(verify_keys, :lower),
         {:ok, signature} <- Base.decode64(signature) do
      if Enum.any?(public_keys, &:crypto.verify(:eddsa, :none, message, signature, [&1, :ed25519])) do
        :ok
      else
        {:error, :invalid_signature}
      end
    end
  end

  defp verify_ed25519(_verify_keys, _message, _signature), do: {:error, :invalid_signature}

  defp verify_mldsa65(verify_keys, message, signature) when is_binary(signature) do
    with {:ok, public_keys} <- decode_verify_keys(verify_keys, :mixed),
         {:ok, signature} <- Base.decode64(signature) do
      if Enum.any?(public_keys, &MLDSA.verify(message, signature, &1)) do
        :ok
      else
        {:error, :invalid_signature}
      end
    end
  end

  defp verify_mldsa65(_verify_keys, _message, _signature), do: {:error, :invalid_signature}

  defp decode_verify_keys(verify_keys, case) do
    public_keys =
      verify_keys
      |> List.wrap()
      |> Enum.map(&Base.decode16(&1, case: case))

    if Enum.all?(public_keys, &match?({:ok, _}, &1)) do
      {:ok, Enum.map(public_keys, fn {:ok, public_key} -> public_key end)}
    else
      :error
    end
  end

  defp decode_license_data(enc_data) do
    case Base.decode64(enc_data) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :failed_to_decode_license_data}
    end
  end

  defp decode_license_json(decoded) do
    case JSON.decode(decoded) do
      {:ok, license_data} -> {:ok, license_data}
      {:error, _} -> {:error, :failed_to_parse_license_data}
    end
  end

  defp build_license_struct(license_data) do
    # Extract the main data section
    data = license_data["data"]
    attributes = data["attributes"]
    metadata = attributes["metadata"] || %{}

    # Determine validity based on expiry and status
    expiry = attributes["expiry"]

    valid =
      case DateTime.from_iso8601(expiry) do
        {:ok, exp_date, _} -> DateTime.after?(exp_date, DateTime.utc_now())
        _ -> false
      end

    {:ok,
     %__MODULE__{
       id: data["id"],
       valid: valid,
       features: [],
       expiration_date: parse_datetime(expiry),
       signing_key: metadata["signingKey"]
     }}
  end

  defp parse_datetime(nil), do: nil

  defp parse_datetime(datetime_string) do
    case DateTime.from_iso8601(datetime_string) do
      {:ok, datetime, _} -> datetime
      _ -> nil
    end
  end

  def assert_valid!(opts \\ []) do
    Logger.info("Validating the license...")

    if Tuist.Environment.dev?() or Tuist.Environment.test?() do
      :ok
    else
      case get_license(opts) do
        {:ok, %{valid: true}} ->
          :ok

        {:error, :license_not_found} ->
          raise "The license exposed through the environment variable TUIST_LICENSE (or the legacy TUIST_LICENSE_KEY / TUIST_LICENSE_CERTIFICATE_BASE64) is missing."

        {:ok, nil} ->
          raise "The license key is invalid or does not exist."

        {:ok, %{valid: false}} ->
          raise "The license key is invalid or expired. Please, contact contact@tuist.dev to get a new one."

        {:error, error} ->
          raise "The license validation failed with the following error: #{error}"
      end
    end
  end

  def resolve_license(key) when is_nil(key) do
    {:ok, nil}
  end

  def resolve_license(key) when not is_nil(key) do
    case resolve_license_from_atlas(key) do
      {:ok, license} ->
        {:ok, license}

      {:fallback, reason} ->
        Logger.warning("Atlas did not validate the license (#{inspect(reason)}); falling back to Keygen.")

        resolve_license_from_keygen(key)
    end
  end

  defp resolve_license_from_atlas(key) do
    Logger.debug("Validating the license against Atlas...")

    case validate_license(@atlas_validation_url, key) do
      {:ok, %{"data" => nil}} ->
        {:fallback, :license_not_found}

      {:ok, payload} ->
        case build_license(payload) do
          {:ok, license} -> {:ok, license}
          {:error, reason} -> {:fallback, reason}
        end

      {:error, reason} ->
        {:fallback, reason}
    end
  end

  defp resolve_license_from_keygen(key) do
    Logger.debug("Validating the license against Keygen...")

    with {:ok, payload} <- validate_license(@keygen_validation_url, key) do
      build_license(payload)
    end
  end

  defp validate_license(url, key) do
    case Req.post(url, json: %{meta: %{key: key}}) do
      {:ok, %{body: payload, status: status}} when status in 200..299 ->
        {:ok, payload}

      {:ok, %{status: status}} when status in 400..599 ->
        {:error, "The server to validate the license responded with a #{status} status code."}

      {:error, error} ->
        {:error, inspect(error)}
    end
  end

  defp build_license(%{"data" => nil}), do: {:ok, nil}

  defp build_license(%{
         "data" => %{"id" => id, "attributes" => %{"expiry" => expiry} = attributes},
         "meta" => %{"valid" => valid}
       }) do
    signing_key = (attributes["metadata"] || %{})["signingKey"]

    {:ok,
     %__MODULE__{
       valid: valid,
       id: id,
       features: [],
       expiration_date: Timex.parse!(expiry, "{RFC3339}"),
       signing_key: signing_key
     }}
  end

  defp build_license(_payload), do: {:error, :invalid_license_response}
end
