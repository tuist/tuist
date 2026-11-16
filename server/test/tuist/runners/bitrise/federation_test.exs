defmodule Tuist.Runners.Bitrise.FederationTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Runners.Bitrise.Federation
  alias Tuist.Sandboxes.Anthropic.Federation, as: AnthropicFederation

  setup :verify_on_exit!

  defp verify(token) do
    [key] = Enum.map(Federation.public_keys(), &JOSE.JWK.from_map/1)
    {true, %JOSE.JWT{fields: claims}, _jws} = JOSE.JWT.verify_strict(key, ["ES256"], token)
    claims
  end

  test "signs for the account's own issuer and subject with a key of its own" do
    claims = 42 |> Federation.sign() |> verify()

    assert claims["iss"] == Federation.issuer(42)
    assert claims["iss"] == AnthropicFederation.issuer(42)
    assert claims["sub"] == "account:42:bitrise-runners"
    assert claims["aud"] == "app.bitrise.io"
    assert claims["exp"] - claims["iat"] == 300

    [key] = Federation.public_keys()
    refute Map.has_key?(key, "d")
    refute key["kid"] in Enum.map(AnthropicFederation.jwks()["keys"], & &1["kid"])
  end

  test "exchanges a fresh identity token under the policy and caches the access token until near expiry" do
    account_id = System.unique_integer([:positive])
    now = ~U[2026-11-16 12:00:00Z]
    test_pid = self()
    stub(Tuist.Time, :utc_now, fn -> now end)

    expect(Req, :post, fn "https://app.bitrise.io/oidc/token", opts ->
      form = Map.new(opts[:form])
      assert form.grant_type == "urn:ietf:params:oauth:grant-type:token-exchange"
      assert form.subject_token_type == "id_token"
      assert form.policy_id == "policy-1"
      send(test_pid, {:subject_token, form.subject_token})
      {:ok, %Req.Response{status: 200, body: %{"access_token" => "first", "expires_in" => 900}}}
    end)

    assert {:ok, "first"} = Federation.token(account_id, "policy-1")
    assert_received {:subject_token, first}
    assert verify(first)["sub"] == "account:#{account_id}:bitrise-runners"

    # Just under ten minutes into a 15-minute token: still cached.
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 599) end)
    assert {:ok, "first"} = Federation.token(account_id, "policy-1")

    # Inside the last five minutes: exchanged again, with a new identity token.
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 601) end)

    expect(Req, :post, fn _url, opts ->
      send(test_pid, {:subject_token, Map.new(opts[:form]).subject_token})
      {:ok, %Req.Response{status: 200, body: %{"access_token" => "second", "expires_in" => 900}}}
    end)

    assert {:ok, "second"} = Federation.token(account_id, "policy-1")
    assert_received {:subject_token, second}
    assert verify(first)["jti"] != verify(second)["jti"]
  end

  test "a rejected exchange is an error and caches nothing" do
    account_id = System.unique_integer([:positive])
    expect(Req, :post, 2, fn _url, _opts -> {:ok, %Req.Response{status: 401, body: %{"error" => "invalid_token"}}} end)

    assert {:error, :federation_rejected} = Federation.token(account_id, "policy-1")
    assert {:error, :federation_rejected} = Federation.token(account_id, "policy-1")
  end
end
