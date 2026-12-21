defmodule MLDSATest do
  use ExUnit.Case, async: true

  # Signed by OpenSSL 3.5.9 (Erlang :crypto, hexpm/elixir debian-trixie image)
  # with `:crypto.sign(:mldsa65, :none, message, {:seed, seed})`, so these
  # check key derivation and verification against an independent ML-DSA.
  @known_seed :binary.list_to_bin(Enum.to_list(0..31))
  @known_message "license/known-answer"
  @known_public_key_sha256 "d666806e11cee19a7c989f7445f90dd419cf4d2d51db8c0fdb4c0f0a542238c9"
  @known_signature "test/fixtures/openssl_3_5_signature.b64" |> File.read!() |> Base.decode64!()

  test "derives the same public key as OpenSSL and verifies its signature" do
    assert {:ok, public_key} = MLDSA.public_key(@known_seed)

    assert Base.encode16(:crypto.hash(:sha256, public_key), case: :lower) ==
             @known_public_key_sha256

    assert MLDSA.verify(@known_message, @known_signature, public_key)
  end

  test "rejects the known signature over another message, context or key" do
    {:ok, public_key} = MLDSA.public_key(@known_seed)
    {:ok, other_key} = MLDSA.public_key(MLDSA.generate_seed())

    refute MLDSA.verify(@known_message <> "!", @known_signature, public_key)
    refute MLDSA.verify(@known_message, @known_signature, public_key, "context")
    refute MLDSA.verify(@known_message, @known_signature, other_key)
  end

  test "signs messages it verifies" do
    seed = MLDSA.generate_seed()
    {:ok, public_key} = MLDSA.public_key(seed)

    assert {:ok, signature} = MLDSA.sign("message", seed, "context")
    assert byte_size(signature) == MLDSA.signature_bytes()
    assert MLDSA.verify("message", signature, public_key, "context")
    refute MLDSA.verify("message", signature, public_key)
  end

  test "treats malformed input as a failed verification" do
    {:ok, public_key} = MLDSA.public_key(@known_seed)
    <<first, rest::binary>> = @known_signature

    refute MLDSA.verify(@known_message, <<Bitwise.bxor(first, 1)>> <> rest, public_key)
    refute MLDSA.verify(@known_message, binary_part(@known_signature, 0, 100), public_key)
    refute MLDSA.verify(@known_message, @known_signature, binary_part(public_key, 0, 32))
    refute MLDSA.verify(@known_message, @known_signature, nil)
    refute MLDSA.verify(nil, @known_signature, public_key)
  end

  test "refuses seeds of the wrong length" do
    assert MLDSA.public_key(<<0::248>>) == {:error, :invalid_seed}
    assert MLDSA.sign("message", <<0::264>>) == {:error, :invalid_seed}
  end
end
