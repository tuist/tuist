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

  test "stamps kid and runner routing checks it" do
    {private_pem, _} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    jwk = JOSE.JWK.from_pem(private_pem)
    header = fn token -> token |> JOSE.JWS.peek_protected() |> JSON.decode!() end

    with_kid = CacheGrant.mint(42, platform: :linux, site: "gra")
    assert header.(with_kid) == %{"alg" => "EdDSA", "kid" => JOSE.JWK.thumbprint(jwk), "typ" => "JWT"}
    assert {:ok, :linux, "gra"} = CacheGrant.runner_site(with_kid, 42)

    {true, %JOSE.JWT{fields: claims}, _} = JOSE.JWT.verify_strict(jwk, ["EdDSA"], with_kid)
    resign = fn h -> jwk |> JOSE.JWT.sign(h, claims) |> JOSE.JWS.compact() |> elem(1) end

    # Grants minted before the header carry no kid and stay valid until they expire.
    assert {:ok, :linux, "gra"} = CacheGrant.runner_site(resign.(%{"alg" => "EdDSA"}), 42)
    assert {:error, :invalid_runner_grant} = CacheGrant.runner_site(resign.(%{"alg" => "EdDSA", "kid" => "other"}), 42)
  end

  test "adds an ML-DSA-65 signature over the payload once a seed is configured" do
    {private_pem, _} = keypair()
    stub(Environment, :cache_grant_private_key, fn -> private_pem end)
    jwk = JOSE.JWK.from_pem(private_pem)
    seed = MLDSA.generate_seed()
    {:ok, mldsa_public} = MLDSA.public_key(seed)

    stub(Environment, :cache_grant_mldsa65_seed, fn -> nil end)
    classical = CacheGrant.mint(42, platform: :linux, site: "gra")
    refute classical |> JOSE.JWS.peek_protected() |> JSON.decode!() |> Map.has_key?("mldsa65_sig")

    stub(Environment, :cache_grant_mldsa65_seed, fn -> Base.encode64(seed) end)
    # The CLI sends the grant as a request header and the runner paths cap it at 8 KiB.
    long_site = String.duplicate("s", 200)
    token = CacheGrant.mint(42, platform: :macos, site: long_site)
    assert byte_size(token) <= 8192

    # Released CLIs and runner routing verify the Ed25519 half as before.
    assert {true, %JOSE.JWT{fields: %{"scope" => "account-42"}}, _} = JOSE.JWT.verify_strict(jwk, ["EdDSA"], token)
    assert {:ok, :macos, ^long_site} = CacheGrant.runner_site(token, 42)

    [_header, payload, _signature] = String.split(token, ".")
    header = token |> JOSE.JWS.peek_protected() |> JSON.decode!()
    {:ok, mldsa_sig} = Base.url_decode64(header["mldsa65_sig"], padding: false)

    assert header["mldsa65_kid"] == CacheGrant.mldsa65_key_id(mldsa_public)
    assert MLDSA.verify(payload, mldsa_sig, mldsa_public, "tuist-cache-grant")
    refute MLDSA.verify(payload, mldsa_sig, mldsa_public)

    [_, other_payload, _] = 43 |> CacheGrant.mint(platform: :macos, site: long_site) |> String.split(".")
    refute MLDSA.verify(other_payload, mldsa_sig, mldsa_public, "tuist-cache-grant")

    # A broken seed costs the post-quantum half, never the grant.
    for broken <- ["not base64!", Base.encode64("short")] do
      stub(Environment, :cache_grant_mldsa65_seed, fn -> broken end)
      fallback = CacheGrant.mint(42, platform: :linux, site: "gra")
      assert {:ok, :linux, "gra"} = CacheGrant.runner_site(fallback, 42)
      refute fallback |> JOSE.JWS.peek_protected() |> JSON.decode!() |> Map.has_key?("mldsa65_sig")
    end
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
