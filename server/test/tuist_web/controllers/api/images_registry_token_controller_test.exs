defmodule TuistWeb.API.ImagesRegistryTokenControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Environment

  setup do
    key = X509.PrivateKey.new_ec(:secp256r1)
    cert = X509.Certificate.self_signed(key, "/CN=tuist-account-image-registry")

    stub(Environment, :account_image_registry_host, fn -> "images.example.com" end)
    stub(Environment, :account_image_registry_signing_key, fn -> X509.PrivateKey.to_pem(key) end)
    stub(Environment, :account_image_registry_signing_cert, fn -> X509.Certificate.to_pem(cert) end)
    stub(Environment, :account_image_registry_pull_password, fn -> "fleet-secret" end)

    %{cert: cert}
  end

  defp token_conn(conn, password, query, user \\ "fleet") do
    conn
    |> put_req_header("authorization", "Basic " <> Base.encode64(user <> ":" <> password))
    |> get("/api/images/registry/token?" <> query)
  end

  test "trades the fleet password for pull-only access to account image repositories", %{conn: conn, cert: cert} do
    query =
      "service=images.example.com&scope=repository:accounts/1/0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f:pull,push" <>
        "&scope=repository:accounts/3/0190a8a4-7c1e-7b2a-9f00-6f5e4d3c2b1a:pull+repository:accounts/3/4:pull+repository:library/alpine:pull+repository:accounts/5/0190a8a4-7c1e-7b2a-9f00-000000000000:push" <>
        "&scope=registry:catalog:*"

    body = conn |> token_conn("fleet-secret", query) |> json_response(200)

    jwk = cert |> X509.Certificate.public_key() |> JOSE.JWK.from_key()

    assert {true, %JOSE.JWT{fields: claims}, %JOSE.JWS{fields: header}} =
             JOSE.JWT.verify_strict(jwk, ["ES256"], body["token"])

    assert header["x5c"] == [cert |> X509.Certificate.to_der() |> Base.encode64()]
    assert claims["aud"] == "images.example.com"
    assert claims["iss"] == "tuist"
    assert claims["exp"] - claims["iat"] == body["expires_in"]

    assert claims["access"] == [
             %{
               "type" => "repository",
               "name" => "accounts/1/0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f",
               "actions" => ["pull"]
             },
             %{"type" => "repository", "name" => "accounts/3/0190a8a4-7c1e-7b2a-9f00-6f5e4d3c2b1a", "actions" => ["pull"]}
           ]
  end

  test "refuses a wrong or missing password", %{conn: conn} do
    assert conn |> token_conn("nope", "scope=repository:accounts/1/2:pull") |> json_response(401)

    conn = get(build_conn(), "/api/images/registry/token?scope=repository:accounts/1/2:pull")
    assert json_response(conn, 401)
    assert get_resp_header(conn, "www-authenticate") == [~s(Basic realm="tuist")]
  end

  test "refuses everyone while the registry isn't configured", %{conn: conn} do
    stub(Environment, :account_image_registry_pull_password, fn -> nil end)

    assert conn |> token_conn("", "scope=repository:accounts/1/2:pull") |> json_response(401)
  end

  describe "a source build's push token" do
    @repository "accounts/7/0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f"

    test "comes back unchanged, so the build can push only its own repository", %{conn: conn} do
      token = Tuist.Images.Registry.push_token(7, "0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f", 600)

      # The requested scope is ignored: the token never widens.
      body =
        conn
        |> token_conn(token, "scope=repository:accounts/8/0190a8a4-7c1e-7b2a-9f00-000000000000:pull,push", "token")
        |> json_response(200)

      assert body["token"] == token
      assert body["expires_in"] in 590..600
    end

    test "is refused when another key signed it or it expired", %{conn: conn} do
      other = X509.PrivateKey.new_ec(:secp256r1)

      {_, forged} =
        other
        |> X509.PrivateKey.to_pem()
        |> JOSE.JWK.from_pem()
        |> JOSE.JWT.sign(%{"alg" => "ES256"}, %{
          "iss" => "tuist",
          "aud" => "images.example.com",
          "exp" => System.system_time(:second) + 600,
          "access" => [%{"type" => "repository", "name" => @repository, "actions" => ["pull", "push"]}]
        })
        |> JOSE.JWS.compact()

      expired = Tuist.Images.Registry.push_token(7, "0190a8a4-7c1e-7b2a-9f00-1a2b3c4d5e6f", -1)

      for token <- [forged, expired, "fleet-secret"] do
        assert conn |> token_conn(token, "scope=repository:#{@repository}:push", "token") |> json_response(401)
      end
    end
  end
end
