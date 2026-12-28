defmodule Tuist.AccountKeys.AEAD do
  @moduledoc "AES-256-GCM as `nonce || ciphertext || tag`, with a random 12-byte nonce and a 16-byte tag."

  @nonce_bytes 12
  @tag_bytes 16

  def seal(<<_::256>> = key, plaintext, aad) do
    nonce = :crypto.strong_rand_bytes(@nonce_bytes)
    {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, plaintext, aad, @tag_bytes, true)
    nonce <> ciphertext <> tag
  end

  def open(<<_::256>> = key, <<nonce::binary-size(@nonce_bytes), sealed::binary>>, aad)
      when byte_size(sealed) >= @tag_bytes do
    ciphertext = binary_part(sealed, 0, byte_size(sealed) - @tag_bytes)
    tag = binary_part(sealed, byte_size(sealed), -@tag_bytes)

    case :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> {:error, :decryption_failed}
    end
  end

  def open(_key, _sealed, _aad), do: {:error, :malformed}
end
