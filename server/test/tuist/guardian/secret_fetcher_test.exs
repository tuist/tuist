defmodule Tuist.Guardian.SecretFetcherTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Guardian.Token.Jwt
  alias Tuist.Guardian.SecretFetcher

  @old String.duplicate("o", 64)
  @new String.duplicate("n", 64)

  defp use_keys(current, previous, access_until \\ nil) do
    keys = %{secret_key: current, previous_secret_key: previous, previous_secret_key_access_until: access_until}
    stub(Tuist.Guardian, :config, &Map.fetch!(keys, &1))
  end

  # Signs as Guardian does: with the fetcher's key, copying its `kid` into the header.
  defp sign do
    {:ok, jwk} = SecretFetcher.fetch_signing_secret(Tuist.Guardian, [])

    {_jws, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "HS512", "kid" => jwk.fields["kid"]}, %{"sub" => "1"}) |> JOSE.JWS.compact()

    token
  end

  defp legacy_sign(key) do
    {_jws, token} =
      key |> JOSE.JWK.from_oct() |> JOSE.JWT.sign(%{"alg" => "HS512"}, %{"sub" => "1"}) |> JOSE.JWS.compact()

    token
  end

  defp verifies?(token) do
    with {:ok, jwk} <- SecretFetcher.fetch_verifying_secret(Tuist.Guardian, JOSE.JWT.peek_protected(token).fields, []),
         {true, _jwt, _jws} <- JOSE.JWT.verify_strict(jwk, ["HS512"], token) do
      true
    else
      _ -> false
    end
  end

  test "tokens stay valid across a rotation until the previous key is dropped" do
    use_keys(@old, nil)
    before_rotation = sign()
    # Issued before keys had ids.
    without_kid = legacy_sign(@old)

    use_keys(@new, @old)
    after_rotation = sign()

    assert verifies?(before_rotation)
    assert verifies?(without_kid)
    assert verifies?(after_rotation)
    refute verifies?(legacy_sign(@new))
    assert JOSE.JWT.peek_protected(after_rotation).fields["kid"] == SecretFetcher.kid(@new)

    use_keys(@new, nil)
    assert verifies?(after_rotation)
    refute verifies?(before_rotation)
    refute verifies?(without_kid)
  end

  test "Tuist.Guardian signs and verifies through the fetcher" do
    {:ok, token} = Jwt.create_token(Tuist.Guardian, %{"sub" => "1"}, [])

    assert JOSE.JWT.peek_protected(token).fields["kid"] == SecretFetcher.kid(Tuist.Guardian.config(:secret_key))
    assert {:ok, %{"sub" => "1"}} = Jwt.decode_token(Tuist.Guardian, token, [])
  end

  test "a blank previous key verifies nothing" do
    use_keys(@new, "   ")
    refute verifies?(legacy_sign("   "))
    assert verifies?(legacy_sign(@new))
  end

  describe "accepted?/3 with a time after which the previous key verifies only refresh tokens" do
    setup do
      use_keys(@old, nil)
      signed_before = sign()
      %{old: signed_before, without_kid: legacy_sign(@old)}
    end

    defp accepted?(token, typ), do: SecretFetcher.accepted?(Tuist.Guardian, token, %{"typ" => typ})

    test "ends access tokens signed with the previous key at that time", %{old: old, without_kid: without_kid} do
      use_keys(@new, @old, ~U[2026-12-28 12:00:00Z])

      stub(Tuist.Time, :utc_now, fn -> ~U[2026-12-28 11:59:59Z] end)
      assert accepted?(old, "access")

      stub(Tuist.Time, :utc_now, fn -> ~U[2026-12-28 12:00:00Z] end)
      for token <- [old, without_kid], typ <- ["access", "access_token", "cache", nil], do: refute(accepted?(token, typ))
      for token <- [old, without_kid], typ <- ["refresh", "refresh_token"], do: assert(accepted?(token, typ))
      assert accepted?(sign(), "access")
    end

    test "keeps every token without such a time, or when both keys are the same", %{old: old} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2027-01-20 12:00:00Z] end)
      use_keys(@new, @old)
      assert accepted?(old, "access")

      use_keys(@old, @old, ~U[2026-12-28 12:00:00Z])
      assert accepted?(old, "access")
    end
  end

  test "pods verify the new key before any pod signs with it" do
    use_keys(@old, @new)
    old = sign()
    use_keys(@new, @old)
    new = sign()

    for {current, previous} <- [{@old, @new}, {@new, @old}] do
      use_keys(current, previous)
      assert verifies?(old)
      assert verifies?(new)
    end
  end

  test "refuses a kid that names neither key" do
    use_keys(String.duplicate("x", 64), nil)
    token = sign()

    use_keys(@new, @old)
    refute verifies?(token)
  end
end
