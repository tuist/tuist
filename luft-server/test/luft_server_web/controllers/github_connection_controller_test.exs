defmodule LuftServerWeb.GitHubConnectionControllerTest do
  use LuftServerWeb.ConnCase, async: false

  import Phoenix.ConnTest

  alias LuftServer.NativeAuth

  @endpoint LuftServerWeb.Endpoint

  setup do
    Req.Test.set_req_test_to_shared()
    pid = self()

    Req.Test.stub(LuftServer.Tuist, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        pid,
        {:tuist, conn.method, conn.request_path, body,
         Plug.Conn.get_req_header(conn, "authorization")}
      )

      case {conn.method, conn.request_path} do
        {"GET", "/api/accounts/one/luft-context"} ->
          Req.Test.json(conn, %{
            user_id: 1,
            account_id: 1,
            organization_id: nil,
            can_create_threads: true,
            people: []
          })

        {"POST", "/api/me/github-connection/attempts"} ->
          Req.Test.json(conn, %{url: "https://tuist.test/integrations/github/connect?attempt=a"})

        {"POST", "/api/me/github-connection"} ->
          if JSON.decode!(body)["code"] == "good",
            do: Req.Test.json(conn, %{connected: true, login: "ana"}),
            else: conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{code: "invalid_code"})

        {"GET", "/api/me/github-connection"} ->
          Req.Test.json(conn, %{connected: false, login: nil})
      end
    end)

    %{bearer: bearer()}
  end

  test "the app starts and finishes a connection with Tuist as the session's person", %{
    bearer: bearer
  } do
    params = %{
      code_challenge: String.duplicate("c", 43),
      redirect_uri: "luft://oauth-callback",
      state: "s",
      extra: "x"
    }

    assert %{"url" => "https://tuist.test/integrations/github/connect?attempt=a"} =
             bearer
             |> authorized()
             |> post("/api/me/github-connection/attempts", params)
             |> json_response(200)

    assert_received {:tuist, "POST", "/api/me/github-connection/attempts", body,
                     ["Bearer upstream-secret"]}

    # Only the attempt's own fields reach Tuist.
    assert JSON.decode!(body) == %{
             "code_challenge" => params.code_challenge,
             "redirect_uri" => params.redirect_uri,
             "state" => "s"
           }

    assert %{"connected" => true, "login" => "ana"} =
             bearer
             |> authorized()
             |> post("/api/me/github-connection", %{code: "good", code_verifier: "v"})
             |> json_response(200)

    assert bearer
           |> authorized()
           |> post("/api/me/github-connection", %{code: "bad", code_verifier: "v"})
           |> json_response(422)

    assert %{"connected" => false} =
             bearer |> authorized() |> get("/api/me/github-connection") |> json_response(200)
  end

  defp authorized(bearer) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("accept", "application/json")
  end

  defp bearer do
    verifier = String.duplicate("v", 43)

    request = %{
      "client_id" => NativeAuth.client_id(),
      "response_type" => "code",
      "redirect_uri" => "luft://oauth-callback",
      "state" => "state",
      "code_challenge_method" => "S256",
      "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)
    }

    {:ok, callback, _session} =
      NativeAuth.complete(
        %{
          claims: %{"sub" => "1", "preferred_username" => "one"},
          tokens: %{
            "access_token" => "upstream-secret",
            "refresh_token" => "refresh",
            "expires_in" => 3600
          }
        },
        request
      )

    params = callback |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    {:ok, credentials} =
      NativeAuth.exchange(%{
        "grant_type" => "authorization_code",
        "client_id" => NativeAuth.client_id(),
        "redirect_uri" => "luft://oauth-callback",
        "code" => params["code"],
        "code_verifier" => verifier
      })

    credentials.access_token
  end
end
