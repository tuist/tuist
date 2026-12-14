defmodule Tuist.Kura.VolumeKeys.MLKEM768 do
  @moduledoc """
  ML-KEM-768 encapsulation (FIPS 203), the post-quantum half of the hybrid
  key transport (`Tuist.Kura.VolumeKeys.seal/6`).

  OTP 29's `:crypto.encapsulate_key/2` needs OpenSSL 3.5, and the server image
  links Debian bookworm's OpenSSL 3.0, which offers no KEM, so this is written
  out from the standard. Only encapsulation: the server never holds an ML-KEM
  decapsulation key, the client makes a fresh one per request. Its output is
  checked byte for byte against Go's `crypto/mlkem` (the clients' side) in
  `mlkem768_test.exs`.

  Not constant time, and the BEAM offers no way to make it so: `Integer.mod/2`
  branches on the sign of the secret noise coefficients, and `rem`/`div` on
  secret values (the NTT, and `compress/2` before rounding, the operation
  KyberSlash timed) may compile to divisions whose latency depends on their
  operands. What limits the harm: every secret here (`m`, `r` and the noise
  derived from it) is fresh per request and used once, so a timing attack has
  a single trace to work with, unlike KyberSlash's thousands of decapsulations
  under one key; and the sealing key also takes both X25519 secrets, so even
  a recovered ML-KEM shared secret leaves the transport as strong as v2.
  Replace it with `:crypto.encapsulate_key/2` once the runtime image links
  OpenSSL 3.5 (Debian trixie), or a NIF over a constant-time implementation.
  """
  import Bitwise

  @q 3329
  @k 3
  @du 10
  @dv 4
  @encapsulation_key_bytes 384 * @k + 32
  @ciphertext_bytes 32 * (@du * @k + @dv)

  bitrev7 = fn i -> Enum.reduce(0..6, 0, fn bit, acc -> acc ||| (i >>> bit &&& 1) <<< (6 - bit) end) end
  @zetas List.to_tuple(for i <- 0..127, do: rem(Integer.pow(17, bitrev7.(i)), 3329))
  @gammas for i <- 0..127, do: rem(Integer.pow(17, 2 * bitrev7.(i) + 1), 3329)

  def encapsulation_key_bytes, do: @encapsulation_key_bytes
  def ciphertext_bytes, do: @ciphertext_bytes

  @doc "Checks the length and the modulus of an encapsulation key (FIPS 203, 7.2)."
  def validate(encapsulation_key) do
    case parse(encapsulation_key) do
      {:ok, _t_hat, _rho} -> :ok
      :error -> {:error, :invalid_mlkem_public_key}
    end
  end

  @doc "Returns `{:ok, shared_key, ciphertext}` for `encapsulation_key`."
  def encapsulate(encapsulation_key), do: encapsulate(encapsulation_key, :crypto.strong_rand_bytes(32))

  @doc false
  # The derandomized form (ML-KEM.Encaps_internal), for test vectors.
  def encapsulate(encapsulation_key, <<_::binary-size(32)>> = m) do
    case parse(encapsulation_key) do
      {:ok, t_hat, rho} ->
        <<key::binary-size(32), r::binary-size(32)>> =
          :crypto.hash(:sha3_512, m <> :crypto.hash(:sha3_256, encapsulation_key))

        {:ok, key, encrypt(t_hat, rho, m, r)}

      :error ->
        {:error, :invalid_mlkem_public_key}
    end
  end

  defp parse(<<encoded::binary-size(384 * @k), rho::binary-size(32)>>) do
    t_hat = for <<chunk::binary-size(384) <- encoded>>, do: decode(chunk, 12)
    if Enum.all?(t_hat, fn poly -> Enum.all?(poly, &(&1 < @q)) end), do: {:ok, t_hat, rho}, else: :error
  end

  defp parse(_encapsulation_key), do: :error

  # K-PKE.Encrypt (FIPS 203, Algorithm 14). Row i of Â^T is SampleNTT(ρ‖i‖j)
  # over j, since Â[i,j] = SampleNTT(ρ‖j‖i).
  defp encrypt(t_hat, rho, m, r) do
    y_hat = for n <- 0..(@k - 1), do: ntt(cbd(prf(r, n)))
    e1 = for n <- @k..(2 * @k - 1), do: cbd(prf(r, n))
    e2 = cbd(prf(r, 2 * @k))
    mu = for <<byte <- m>>, bit <- 0..7, do: (byte >>> bit &&& 1) * 1665

    u =
      for {e1_i, i} <- Enum.with_index(e1) do
        0..(@k - 1)
        |> Enum.map(fn j -> multiply(sample_ntt(rho <> <<i, j>>), Enum.at(y_hat, j)) end)
        |> Enum.reduce(&add/2)
        |> inverse_ntt()
        |> add(e1_i)
      end

    v =
      t_hat
      |> Enum.zip_with(y_hat, &multiply/2)
      |> Enum.reduce(&add/2)
      |> inverse_ntt()
      |> add(e2)
      |> add(mu)

    IO.iodata_to_binary([Enum.map(u, &encode(compress(&1, @du), @du)), encode(compress(v, @dv), @dv)])
  end

  # SampleNTT (Algorithm 7): rejection sampling from SHAKE128. A longer
  # output extends the shorter one, so a seed that needs more is resampled
  # with twice the bytes.
  defp sample_ntt(seed, bytes \\ 840) do
    case uniform(:crypto.hash_xof(:shake128, seed, bytes * 8), [], 0) do
      {:ok, coefficients} -> coefficients
      :more -> sample_ntt(seed, bytes * 2)
    end
  end

  defp uniform(_stream, acc, 256), do: {:ok, Enum.reverse(acc)}

  defp uniform(<<c0, c1, c2, rest::binary>>, acc, count) do
    {acc, count} = take(c0 + 256 * (c1 &&& 15), acc, count)

    if count == 256 do
      uniform(rest, acc, count)
    else
      {acc, count} = take((c1 >>> 4) + 16 * c2, acc, count)
      uniform(rest, acc, count)
    end
  end

  defp uniform(_stream, _acc, _count), do: :more

  defp take(d, acc, count) when d < @q, do: {[d | acc], count + 1}
  defp take(_d, acc, count), do: {acc, count}

  # PRF_η with η = 2 (64·η bytes of SHAKE256) and SamplePolyCBD_2: each
  # nibble, low bits first, is (b0 + b1) - (b2 + b3).
  defp prf(r, n), do: :crypto.hash_xof(:shake256, r <> <<n>>, 128 * 8)

  defp cbd(bytes) do
    for <<byte <- bytes>>, nibble <- [byte &&& 15, byte >>> 4] do
      Integer.mod((nibble &&& 1) + (nibble >>> 1 &&& 1) - (nibble >>> 2 &&& 1) - (nibble >>> 3 &&& 1), @q)
    end
  end

  # NTT and NTT^-1 (Algorithms 9 and 10), one layer at a time: block b of a
  # layer with half-length len uses zeta 128/len + b going forward and
  # 256/len - 1 - b going back.
  defp ntt(f) do
    Enum.reduce([128, 64, 32, 16, 8, 4, 2], f, fn len, f ->
      f
      |> Enum.chunk_every(2 * len)
      |> Enum.with_index()
      |> Enum.flat_map(fn {block, b} ->
        zeta = elem(@zetas, div(128, len) + b)
        {low, high} = Enum.split(block, len)
        t = Enum.map(high, &rem(zeta * &1, @q))
        Enum.zip_with(low, t, &rem(&1 + &2, @q)) ++ Enum.zip_with(low, t, &Integer.mod(&1 - &2, @q))
      end)
    end)
  end

  defp inverse_ntt(f) do
    [2, 4, 8, 16, 32, 64, 128]
    |> Enum.reduce(f, fn len, f ->
      f
      |> Enum.chunk_every(2 * len)
      |> Enum.with_index()
      |> Enum.flat_map(fn {block, b} ->
        zeta = elem(@zetas, div(256, len) - 1 - b)
        {low, high} = Enum.split(block, len)

        Enum.zip_with(low, high, &rem(&1 + &2, @q)) ++
          Enum.zip_with(low, high, fn l, h -> rem(zeta * Integer.mod(h - l, @q), @q) end)
      end)
    end)
    |> Enum.map(&rem(&1 * 3303, @q))
  end

  # MultiplyNTTs (Algorithm 11): pairs multiplied modulo X^2 - γ.
  defp multiply(f, g) do
    [Enum.chunk_every(f, 2), Enum.chunk_every(g, 2), @gammas]
    |> Enum.zip()
    |> Enum.flat_map(fn {[a0, a1], [b0, b1], gamma} ->
      [rem(a0 * b0 + rem(a1 * b1, @q) * gamma, @q), rem(a0 * b1 + a1 * b0, @q)]
    end)
  end

  defp add(f, g), do: Enum.zip_with(f, g, &rem(&1 + &2, @q))

  # round(2^d / q · x) mod 2^d, in integers.
  defp compress(f, d), do: Enum.map(f, &rem(div((&1 <<< (d + 1)) + @q, 2 * @q), 1 <<< d))

  # ByteEncode_d / ByteDecode_d: coefficient i takes bits d·i to d·i + d - 1
  # of the little-endian integer the bytes spell.
  defp encode(f, d) do
    value = f |> Enum.with_index() |> Enum.reduce(0, fn {a, i}, acc -> acc ||| a <<< (d * i) end)
    bytes = :binary.encode_unsigned(value, :little)
    bytes <> :binary.copy(<<0>>, 32 * d - byte_size(bytes))
  end

  defp decode(bytes, d) do
    value = :binary.decode_unsigned(bytes, :little)
    for i <- 0..255, do: value >>> (d * i) &&& (1 <<< d) - 1
  end
end
