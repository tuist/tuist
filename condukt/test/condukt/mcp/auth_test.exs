defmodule Condukt.MCP.AuthTest do
  use ExUnit.Case, async: true

  alias Condukt.MCP.Auth

  defmodule TokenEndpoint do
    def init(opts), do: opts

    def call(conn, {parent, redirect}) do
      send(parent, {:token_request, conn.request_path})

      if conn.request_path == "/redirected" do
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(parent, {:token_body, URI.decode_query(body)})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, JSON.encode!(%{"access_token" => "token"}))
      else
        # An alternate host on the same listener exercises a genuine origin
        # change while keeping the forbidden target reachable in the test.
        location = if redirect == :cross_origin, do: "http://localhost:#{conn.port}/redirected", else: redirect

        conn
        |> Plug.Conn.put_resp_header("location", location)
        |> Plug.Conn.send_resp(307, "")
      end
    end
  end

  describe "resolve/2 with a bearer token" do
    test "resolves an env-backed token through the injected fetch_env" do
      fetch_env = fn
        "MY_TOKEN" -> {:ok, "secret-value"}
        _other -> :error
      end

      assert {:ok, headers, %{kind: :bearer, value: "secret-value"}} =
               Auth.resolve({:bearer, {:env, "MY_TOKEN"}}, fetch_env: fetch_env)

      assert {"authorization", "Bearer secret-value"} in headers
    end

    test "returns a clear error when the env variable is missing" do
      fetch_env = fn _name -> :error end

      assert {:error, {:missing_env_secret, "MISSING"}} =
               Auth.resolve({:bearer, {:env, "MISSING"}}, fetch_env: fetch_env)
    end

    test "supports static tokens" do
      assert {:ok, headers, %{kind: :bearer}} =
               Auth.resolve({:bearer, {:static, "literal"}}, [])

      assert {"authorization", "Bearer literal"} in headers
    end
  end

  describe "resolve/2 with client_credentials" do
    test "does not replay a client secret to a redirected token endpoint" do
      listener =
        start_supervised!({Bandit, plug: {TokenEndpoint, {self(), :cross_origin}}, port: 0, ip: {127, 0, 0, 1}})

      {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)

      assert {:error, {:token_request_failed, {:status, 307, _}}} =
               Auth.resolve(
                 {:client_credentials,
                  token_url: "http://127.0.0.1:#{port}/token", client_id: "client", client_secret: "secret"},
                 []
               )

      assert_receive {:token_request, "/token"}
      refute_receive {:token_request, "/redirected"}
    end

    test "preserves same-origin token endpoint redirects" do
      listener =
        start_supervised!({Bandit, plug: {TokenEndpoint, {self(), "/redirected"}}, port: 0, ip: {127, 0, 0, 1}})

      {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)

      assert {:ok, headers, _state} =
               Auth.resolve(
                 {:client_credentials,
                  token_url: "http://127.0.0.1:#{port}/token", client_id: "client", client_secret: "secret"},
                 []
               )

      assert {"authorization", "Bearer token"} in headers
      assert_receive {:token_request, "/token"}
      assert_receive {:token_request, "/redirected"}
      assert_receive {:token_body, %{"client_secret" => "secret", "grant_type" => "client_credentials"}}
    end

    test "fetches a token via the injected http function" do
      token_request = fn url, "client", "secret", "read" ->
        assert url == "https://example.com/token"
        {:ok, %{"access_token" => "abc", "token_type" => "Bearer"}}
      end

      assert {:ok, headers, state} =
               Auth.resolve(
                 {:client_credentials,
                  token_url: "https://example.com/token", client_id: "client", client_secret: "secret", scope: "read"},
                 token_request: token_request
               )

      assert {"authorization", "Bearer abc"} in headers
      assert state.kind == :client_credentials
    end

    test "surfaces a missing credential" do
      assert {:error, {:missing_credential, :client_id}} =
               Auth.resolve(
                 {:client_credentials, token_url: "https://example.com/token", client_secret: "x"},
                 []
               )
    end

    test "surfaces a missing token URL without raising" do
      assert {:error, {:missing_credential, :token_url}} =
               Auth.resolve({:client_credentials, client_id: "client", client_secret: "secret"}, [])
    end
  end

  describe "resolve/2 with no auth" do
    test "returns empty headers" do
      assert {:ok, [], %{}} = Auth.resolve(nil, [])
    end
  end
end
