defmodule Tuist.Runners.CacheGrantTest do
  use ExUnit.Case, async: true

  import Mimic

  alias Tuist.Environment
  alias Tuist.Runners.CacheGrant

  setup :verify_on_exit!

  # Normalises JOSE's to_pem result (binary in current versions, {modules,
  # binary} in older ones) to a raw PEM string.
  defp pem(binary) when is_binary(binary), do: binary
  defp pem({_modules, binary}) when is_binary(binary), do: binary

  defp keypair do
    jwk = JOSE.JWK.generate_key({:okp, :Ed25519})
    private_pem = pem(JOSE.JWK.to_pem(jwk))
    public_pem = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_pem() |> pem()
    {private_pem, public_pem}
  end

  test "mint/1 returns nil when no signing key is configured" do
    stub(Environment, :cache_grant_private_key, fn -> nil end)
    assert CacheGrant.mint(42) == nil
  end

  test "runner routing verifies lifetime, issuer, audience, platform, site, account and signature" do
    {private_pem, _} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    token = CacheGrant.mint(42, platform: :linux, site: "gra")
    assert {:ok, :linux, "gra"} = CacheGrant.runner_site(token, 42)
    assert {:ok, :macos, "larch"} = CacheGrant.runner_site(CacheGrant.mint(42, platform: :macos, site: "larch"), 42)
    assert {:error, :invalid_runner_grant} = CacheGrant.runner_site(token, 43)
    jwk = JOSE.JWK.from_pem(private_pem)
    {true, %JOSE.JWT{fields: claims}, _} = JOSE.JWT.verify_strict(jwk, ["EdDSA"], token)
    now = System.system_time(:second)

    for override <- [
          %{"exp" => now},
          %{"iat" => now + 60},
          %{"exp" => "forever"},
          %{"iss" => "other"},
          %{"aud" => "other"},
          %{"site" => nil},
          %{"platform" => nil},
          %{"platform" => "windows"}
        ] do
      {_, invalid} = jwk |> JOSE.JWT.sign(%{"alg" => "EdDSA"}, Map.merge(claims, override)) |> JOSE.JWS.compact()
      assert {:error, :invalid_runner_grant} = CacheGrant.runner_site(invalid, 42)
    end

    {other_private, _} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> other_private end)
    assert {:error, :invalid_runner_grant} = CacheGrant.runner_site(token, 42)
    assert {:error, :invalid_runner_grant} = CacheGrant.runner_site("malformed", 42)
  end

  test "stamps kid only when enabled and runner routing checks it" do
    {private_pem, _} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    jwk = JOSE.JWK.from_pem(private_pem)
    header = fn token -> token |> JOSE.JWS.peek_protected() |> JSON.decode!() end

    stub(Environment, :cache_grant_key_id_enabled?, fn -> false end)
    without = CacheGrant.mint(42, platform: :linux, site: "gra")
    assert header.(without) == %{"alg" => "EdDSA", "typ" => "JWT"}

    stub(Environment, :cache_grant_key_id_enabled?, fn -> true end)
    with_kid = CacheGrant.mint(42, platform: :linux, site: "gra")
    assert header.(with_kid)["kid"] == JOSE.JWK.thumbprint(jwk)

    assert {:ok, :linux, "gra"} = CacheGrant.runner_site(without, 42)
    assert {:ok, :linux, "gra"} = CacheGrant.runner_site(with_kid, 42)

    {true, %JOSE.JWT{fields: claims}, _} = JOSE.JWT.verify_strict(jwk, ["EdDSA"], with_kid)
    {_, wrong_kid} = jwk |> JOSE.JWT.sign(%{"alg" => "EdDSA", "kid" => "other"}, claims) |> JOSE.JWS.compact()
    assert {:error, :invalid_runner_grant} = CacheGrant.runner_site(wrong_kid, 42)
  end

  test "mint/1 returns nil for a non-integer account id" do
    assert CacheGrant.mint("42") == nil
    assert CacheGrant.mint(nil) == nil
  end

  test "mint/1 signs a verifiable, account-scoped, expiring grant" do
    {private_pem, public_pem} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    stub(Environment, :cache_grant_audience, fn -> "tuist-runner-cache" end)
    stub(Environment, :cache_grant_ttl_seconds, fn -> 25_200 end)

    token = CacheGrant.mint(123)
    assert is_binary(token)

    public_jwk = JOSE.JWK.from_pem(public_pem)

    # EdDSA-strict verification — the same trust root the EE binary uses.
    assert {true, %JOSE.JWT{fields: fields}, _jws} =
             JOSE.JWT.verify_strict(public_jwk, ["EdDSA"], token)

    assert fields["scope"] == "account-123"
    assert fields["aud"] == "tuist-runner-cache"
    assert fields["iss"] == "tuist-runners"
    assert fields["exp"] - fields["iat"] == 25_200
    # Not expired.
    assert fields["exp"] > System.system_time(:second)
  end

  test "mint/1 refuses to verify under a different key (tamper/foreign key)" do
    {private_pem, _public_pem} = keypair()
    {_other_private, other_public_pem} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    stub(Environment, :cache_grant_audience, fn -> "tuist-runner-cache" end)
    stub(Environment, :cache_grant_ttl_seconds, fn -> 25_200 end)

    token = CacheGrant.mint(7)
    foreign_jwk = JOSE.JWK.from_pem(other_public_pem)

    refute match?({true, _, _}, JOSE.JWT.verify_strict(foreign_jwk, ["EdDSA"], token))
  end
end
