defmodule TuistWeb.API.GitHubConnectionControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Boruta.Ecto.Token
  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.TokenGenerator
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, client} = Clients.create_client(%{redirect_uris: ["https://luft.invalid/callback"], name: "luft-server"})
    stub(Clients, :luft_server_client_id, fn -> client.id end)
    %{user: user, client: client}
  end

  @attempt %{"code_challenge" => String.duplicate("c", 43), "redirect_uri" => "luft://oauth-callback"}

  test "only the configured Luft server's grant with repository write reaches the connection", c do
    conn = request(oauth(c, c.client, "luft:app account:repositories:write"), :post, "/attempts", @attempt)
    assert %{"url" => url} = json_response(conn, 200)
    assert url =~ "/integrations/github/connect?attempt="
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    assert request(oauth(c, c.client, "luft:app account:repositories:read"), :post, "/attempts", @attempt).status == 403
    assert request(oauth(c, c.client, "account:repositories:write"), :post, "/attempts", @attempt).status == 403
    {:ok, other} = Clients.create_client(%{redirect_uris: ["https://other.invalid/callback"], name: "other"})
    assert request(oauth(c, other, "luft:app account:repositories:write"), :post, "/attempts", @attempt).status == 403

    # The CLI's own user token is not a Luft app grant.
    {:ok, jwt, _} = Tuist.Authentication.encode_and_sign(c.user, %{}, token_type: :access)
    assert request(jwt, :get, "", nil).status == 403
  end

  test "the app redeems the browser's code with its verifier, then sees and disconnects it", c do
    bearer = oauth(c, c.client, "luft:app account:repositories:write")
    verifier = String.duplicate("v", 43)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

    {:ok, token} =
      UserGitHubConnection.start_attempt(c.user, %{
        "code_challenge" => challenge,
        "redirect_uri" => "luft://oauth-callback"
      })

    {:ok, attempt} = UserGitHubConnection.verify_attempt(token)
    code = attempt |> UserGitHubConnection.issue_code(%{id: "42", login: "ana"}) |> URI.parse() |> Map.fetch!(:query)
    code = URI.decode_query(code)["code"]

    assert request(bearer, :post, "", %{"code" => code, "code_verifier" => String.duplicate("w", 43)}).status == 400
    assert is_nil(UserGitHubConnection.get(c.user))

    assert %{"connected" => true, "login" => "ana"} =
             bearer |> request(:post, "", %{"code" => code, "code_verifier" => verifier}) |> json_response(200)

    assert %{"connected" => true, "login" => "ana"} = bearer |> request(:get, "", nil) |> json_response(200)
    assert %{"connected" => false} = bearer |> request(:delete, "", nil) |> json_response(200)
    assert is_nil(UserGitHubConnection.get(c.user))
  end

  defp request(bearer, method, path, body) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, "/api/me/github-connection" <> path, body && JSON.encode!(body))
  end

  defp oauth(c, client, scope) do
    bearer = TokenGenerator.generate(:access_token, %Token{sub: to_string(c.user.id), client_id: client.id})

    Repo.insert!(%Token{
      type: "access_token",
      value: bearer,
      refresh_token: Ecto.UUID.generate(),
      client_id: client.id,
      sub: to_string(c.user.id),
      scope: scope
    })

    bearer
  end
end
