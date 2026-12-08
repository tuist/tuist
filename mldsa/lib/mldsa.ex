defmodule MLDSA do
  @moduledoc """
  ML-DSA-65 signatures (FIPS 204), through a NIF over the vendored
  [mldsa-native](https://github.com/pq-code-package/mldsa-native) sources.

  Erlang's `:crypto` offers `:mldsa65` only when it is linked against
  OpenSSL 3.5 or newer, which the Debian bookworm images and the Ubuntu 24.04
  builds used in development and CI are not. This module works wherever the
  NIF compiles, and its output is interchangeable with OpenSSL's: a private
  key is the 32-byte FIPS 204 seed (OpenSSL's `{seed, Seed}`), and signatures
  are pure ML-DSA with a context string.
  """

  alias MLDSA.NIF

  @seed_bytes 32
  @public_key_bytes 1952
  @signature_bytes 3309

  def seed_bytes, do: @seed_bytes
  def public_key_bytes, do: @public_key_bytes
  def signature_bytes, do: @signature_bytes

  @doc """
  Whether the NIF loaded. When it did not, `public_key/1` and `sign/3`
  return `{:error, :nif_not_loaded}` and `verify/4` returns `false`.
  """
  def available?, do: NIF.loaded?()

  @doc "Generates a new private key: a random 32-byte seed."
  def generate_seed, do: :crypto.strong_rand_bytes(@seed_bytes)

  @doc "Derives the public key of a 32-byte seed."
  def public_key(seed) when is_binary(seed) do
    with :ok <- ensure_available(),
         {:ok, {public_key, _secret_key}} <- NIF.keypair_from_seed(seed) do
      {:ok, public_key}
    end
  end

  @doc """
  Signs `message` with the key derived from `seed`, using the hedged
  (randomized) variant of ML-DSA.Sign. `context` is the FIPS 204 context
  string, at most 255 bytes.
  """
  def sign(message, seed, context \\ "") when is_binary(message) and is_binary(context) do
    with :ok <- ensure_available(),
         {:ok, {_public_key, secret_key}} <- NIF.keypair_from_seed(seed) do
      NIF.sign_nif(secret_key, message, context, :crypto.strong_rand_bytes(32))
    end
  end

  @doc """
  Verifies `signature` over `message` and `context` with `public_key`.
  Returns `false` for anything malformed, including keys and signatures of
  the wrong length or non-binary arguments.
  """
  def verify(message, signature, public_key, context \\ "")

  def verify(message, signature, public_key, context)
      when is_binary(message) and is_binary(signature) and is_binary(public_key) and
             is_binary(context) do
    available?() and NIF.verify_nif(public_key, message, signature, context) == true
  end

  def verify(_message, _signature, _public_key, _context), do: false

  defp ensure_available, do: if(available?(), do: :ok, else: {:error, :nif_not_loaded})
end
