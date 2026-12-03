defmodule Atlas.Licenses.Config do
  @moduledoc """
  Runtime configuration for licenses.

  Exists as a seam so code and tests read license settings through a function
  rather than reaching into the application environment directly.
  """

  @doc """
  The Base64-encoded Ed25519 private key used to sign air-gapped license files.

  Returns `nil` when signing is not configured, which is the normal state for
  environments that only serve online validation.
  """
  def signing_private_key do
    case Application.get_env(:atlas, :licenses, [])[:signing_private_key] do
      key when is_binary(key) and key != "" -> key
      _key -> nil
    end
  end

  @doc """
  The Base64-encoded 32-byte ML-DSA-65 seed that co-signs air-gapped license
  files. Returns `nil` when unset, in which case files carry Ed25519 alone.
  """
  def mldsa65_signing_seed do
    case Application.get_env(:atlas, :licenses, [])[:mldsa65_signing_seed] do
      seed when is_binary(seed) and seed != "" -> seed
      _seed -> nil
    end
  end

  @doc """
  The license and account IDs whose files are co-signed with ML-DSA-65, or
  `:all`. Only applies while a seed is configured. `none` (or `off`) is the
  kill switch: no license matches, and the seed isn't even read.
  """
  def mldsa65_scope(value \\ Application.get_env(:atlas, :licenses, [])[:mldsa65_scope]) do
    case String.trim(value || "") do
      "" -> :all
      scope when scope in ["none", "off"] -> []
      scope -> scope |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    end
  end

  @mldsa65_verify_key_path Path.expand("../../../priv/licenses/mldsa65_verify_key.hex", __DIR__)
  @external_resource @mldsa65_verify_key_path
  @mldsa65_verify_key @mldsa65_verify_key_path |> File.read!() |> String.trim()

  @doc """
  The hex ML-DSA-65 public key that Tuist servers pin, from
  `priv/licenses/mldsa65_verify_key.hex`, or `nil` before a key is pinned.
  The configured seed must derive it; see `Atlas.Licenses.Issuer`.
  """
  def mldsa65_verify_key do
    if @mldsa65_verify_key != "", do: @mldsa65_verify_key
  end
end
