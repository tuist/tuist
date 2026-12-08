defmodule Tuist.Kura.VolumeKeys.MLKEM768Test do
  use ExUnit.Case, async: true

  import Bitwise

  alias Tuist.Kura.VolumeKeys.MLKEM768

  # Generated with Go 1.26's crypto/mlkem, the clients' implementation: for each
  # vector, mlkem.NewDecapsulationKey768(seed), mlkemtest.Encapsulate768(ek, m),
  # and a check that Decapsulate(ct) returns ss.
  @vectors [__DIR__, "fixtures", "mlkem768.json"]
           |> Path.join()
           |> File.read!()
           |> JSON.decode!()
           |> Enum.map(fn vector -> Map.new(vector, fn {name, hex} -> {name, Base.decode16!(hex, case: :lower)} end) end)

  test "encapsulates exactly as Go's crypto/mlkem does" do
    for %{"ek" => ek, "m" => m, "ct" => ct, "ss" => ss} <- @vectors do
      assert MLKEM768.encapsulate(ek, m) == {:ok, ss, ct}
    end
  end

  test "draws fresh randomness for every encapsulation" do
    ek = hd(@vectors)["ek"]
    assert {:ok, first_key, first} = MLKEM768.encapsulate(ek)
    assert {:ok, second_key, second} = MLKEM768.encapsulate(ek)
    assert byte_size(first) == MLKEM768.ciphertext_bytes()
    assert first != second
    assert first_key != second_key
  end

  test "accepts coefficients up to q - 1 and refuses q and above, and any other length" do
    <<_, second_byte, rest::binary>> = ek = hd(@vectors)["ek"]
    # The first coefficient is the low 12 bits of the first two bytes.
    with_first = fn coefficient ->
      <<coefficient &&& 0xFF, coefficient >>> 8 ||| (second_byte &&& 0xF0)>> <> rest
    end

    assert MLKEM768.validate(with_first.(3328)) == :ok
    assert MLKEM768.validate(with_first.(3329)) == {:error, :invalid_mlkem_public_key}
    assert MLKEM768.validate(with_first.(4095)) == {:error, :invalid_mlkem_public_key}
    assert MLKEM768.encapsulate(with_first.(3329)) == {:error, :invalid_mlkem_public_key}

    for key <- [binary_part(ek, 0, 1183), ek <> <<0>>, <<>>] do
      assert MLKEM768.validate(key) == {:error, :invalid_mlkem_public_key}
    end
  end
end
