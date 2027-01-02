defmodule TuistWeb.API.AuthControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query
  import TelemetryTest

  alias Tuist.Accounts
  alias Tuist.Accounts.DeviceCode
  alias Tuist.Authentication.RefreshReplays
  alias Tuist.OAuth.Apple
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.RateLimit.Auth

  setup [:telemetry_listen]

  setup context do
    if Map.get(context, :rate_limited, false) do
      Auth
      |> expect(:hit, fn _conn ->
        {:allow, 1}
      end)
      |> expect(:hit, fn _conn ->
        {:deny, 1}
      end)
    else
      stub(Auth, :hit, fn _conn ->
        {:allow, 1000}
      end)
    end

    :ok
  end

  test "an existing session gets the configured update reminder once without changing the login contract" do
    password = UUIDv7.generate()
    user = AccountsFixtures.user_fixture(password: password, email_verified_at: DateTime.utc_now(:second))
    conn = put_req_header(build_conn(), "content-type", "application/json")
    login = fn client -> post(client, "/api/auth", %{email: user.email, password: password}) end
    first = login.(conn)
    assert get_resp_header(first, "x-tuist-warnings") == []
    refresh = fn pair -> post(conn, "/api/auth/refresh_token", %{refresh_token: pair["refresh_token"]}) end
    stub(Tuist.Environment, :cli_update_version, fn -> Version.parse!("5.1.2") end)
    rotated = refresh.(json_response(first, 200))
    assert [warning] = get_resp_header(rotated, "x-tuist-warnings")
    assert ["Update to Tuist 5.1.2" <> _] = warning |> Base.decode64!() |> JSON.decode!()
    assert [^warning] = get_resp_header(login.(conn), "x-tuist-warnings")
    assert [] = get_resp_header(login.(put_req_header(conn, "x-tuist-identity", "user-v1")), "x-tuist-warnings")
    next = refresh.(json_response(rotated, 200))
    assert [] = get_resp_header(next, "x-tuist-warnings")
    assert %{"refresh_token" => _} = json_response(next, 200)
  end

  test "detachment after password verification refuses a legacy login before issuing a refresh" do
    password = UUIDv7.generate()
    user = AccountsFixtures.user_fixture(password: password, email_verified_at: DateTime.utc_now(:second))

    expect(Accounts, :issue_user_credential, fn linked, issue ->
      assert linked.account.id == user.account.id
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      call_original(Accounts, :issue_user_credential, [linked, issue])
    end)

    conn = put_req_header(build_conn(), "content-type", "application/json")
    response = post(conn, "/api/auth", %{email: user.email, password: password})
    assert %{"message" => "Update Tuist" <> _} = json_response(response, 400)
    refute Repo.exists?(from(t in "guardian_tokens", where: t.sub == ^to_string(user.id)))
  end

  test "Apple login signs both tokens without a stale handle when detachment wins" do
    user = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))

    expect(Apple, :verify_apple_identity_token_and_create_user, fn _, _ ->
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      {:ok, user}
    end)

    pair =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-tuist-identity", "user-v1")
      |> post("/api/auth/apple", %{identity_token: "identity-token", authorization_code: "authorization-code"})
      |> json_response(200)

    for type <- ["access_token", "refresh_token"] do
      assert {:ok, %{"user_v1" => true} = claims} = Tuist.Authentication.decode_and_verify(pair[type])
      refute Map.has_key?(claims, "preferred_username")
    end
  end

  test "detachment between token lookup and the credential lock cannot spend a legacy client's refresh" do
    user = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
    {:ok, token, _} = Tuist.Authentication.encode_and_sign(user, %{"user_v1" => true}, token_type: :refresh)

    stub(Accounts, :issue_user_credential, fn subject, issue ->
      call_original(Accounts, :issue_user_credential, [subject, issue])
    end)

    expect(Accounts, :issue_user_credential, fn linked, issue ->
      assert linked.account.id == user.account.id
      Repo.update!(Ecto.Changeset.change(user.account, user_id: nil))
      call_original(Accounts, :issue_user_credential, [linked, issue])
    end)

    conn = put_req_header(build_conn(), "content-type", "application/json")
    refresh = fn client -> post(client, "/api/auth/refresh_token", %{refresh_token: token}) end
    assert %{"message" => _} = json_response(refresh.(conn), 426)
    assert {:ok, _, _} = Tuist.Authentication.refresh_resource(token)
    capable = put_req_header(conn, "x-tuist-identity", "user-v1")
    assert %{"refresh_token" => _} = json_response(refresh.(capable), 200)
  end

  test "a linked session rotates without a stale handle after detachment, including lost responses" do
    password = UUIDv7.generate()
    user = AccountsFixtures.user_fixture(password: password, email_verified_at: DateTime.utc_now(:second))
    conn = put_req_header(build_conn(), "content-type", "application/json")
    capable = put_req_header(conn, "x-tuist-identity", "user-v1")
    login = fn client -> post(client, "/api/auth", %{email: user.email, password: password}) end
    legacy = json_response(login.(conn), 200)
    {:ok, original} = Tuist.Authentication.decode_and_verify(legacy["refresh_token"])
    assert original["preferred_username"] == user.account.name
    {1, _} = Repo.update_all(from(a in Accounts.Account, where: a.id == ^user.account.id), set: [user_id: nil])
    assert %Accounts.User{id: id, account: nil} = Tuist.Authentication.authenticated_subject(legacy["access_token"])
    assert id == user.id

    refresh = fn client -> post(client, "/api/auth/refresh_token", %{refresh_token: legacy["refresh_token"]}) end
    assert %{"message" => "Update Tuist" <> _} = json_response(login.(conn), 400)
    assert %{"message" => _} = json_response(refresh.(conn), 426)
    rotated = json_response(refresh.(capable), 200)
    assert %{"message" => _} = json_response(refresh.(conn), 426)
    assert json_response(refresh.(capable), 200) == rotated
    {:ok, claims} = Tuist.Authentication.decode_and_verify(rotated["refresh_token"])
    assert claims["auth_time"] == (original["auth_time"] || original["iat"])

    device = Accounts.create_device_code("UNLINK-#{id}")
    Accounts.authenticate_device_code(device.code, Accounts.get_user_by_id(id), nil, TuistWeb.RemoteIp.get(build_conn()))
    assert %{"message" => _} = conn |> get(~p"/api/auth/device_code/#{device.code}") |> json_response(400)
    device_tokens = capable |> get(~p"/api/auth/device_code/#{device.code}") |> json_response(:ok)

    for pair <- [rotated, json_response(login.(capable), 200), device_tokens], key <- ["access_token", "refresh_token"] do
      assert {:ok, claims} = Tuist.Authentication.decode_and_verify(pair[key])
      assert claims["user_v1"]
      assert claims["sub"] == to_string(id)
      refute Map.has_key?(claims, "preferred_username")
    end
  end

  describe "POST /api/auth/device_codes" do
    test "starts a device sign-in with a secret device code and a short user code", %{conn: conn} do
      response = conn |> post(~p"/api/auth/device_codes") |> json_response(:ok)

      assert %{"device_code" => device_code, "user_code" => user_code, "expires_in" => 300, "interval" => 1} = response
      assert response["verification_uri"] =~ ~r{/auth/device$}
      assert response["verification_uri_complete"] == response["verification_uri"] <> "?code=" <> user_code
      assert user_code =~ ~r/^[BCDFGHJKLMNPQRSTVWXZ]{4}-[BCDFGHJKLMNPQRSTVWXZ]{4}$/
      assert byte_size(device_code) >= 43
      assert Accounts.get_device_code(device_code).user_code == String.replace(user_code, "-", "")

      assert json_response(get(build_conn(), ~p"/api/auth/device_code/#{device_code}"), :accepted) == %{}
    end
  end

  describe "GET /api/auth/device_code" do
    test "returns accepted response when a device code does not exist", %{conn: conn} do
      # Given
      device_code = "AOKJ-1234"

      # When
      conn = get(conn, ~p"/api/auth/device_code/#{device_code}")

      # Then
      response = json_response(conn, :accepted)
      assert response == %{}
    end

    test "returns accepted response when a device code exists, it is not authenticated and not expired",
         %{conn: conn} do
      # Given
      device_code = Accounts.create_device_code("AOKJ-1234")

      # When
      conn = get(conn, ~p"/api/auth/device_code/#{device_code.code}")

      # Then
      response = json_response(conn, :accepted)
      assert response == %{}
    end

    test "issues nothing for a code a mailbox proof revoked while the poll ran", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      stub(Tuist.Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Tuist.Environment, :operator_email_domain, fn -> "apiauth-example.com" end)

      squatter =
        AccountsFixtures.user_fixture(email: "poll-race-#{System.unique_integer([:positive])}@apiauth-example.com")

      device_code = Accounts.create_device_code("RACE-#{squatter.id}")
      Accounts.authenticate_device_code(device_code.code, squatter, nil, TuistWeb.RemoteIp.get(conn))

      # The owner's proof commits after the poll read the code, before it reads the user.
      expect(Accounts, :get_user!, fn id, opts ->
        {:ok, _} = Accounts.record_mailbox_proof(Repo.get!(Accounts.User, id))
        call_original(Accounts, :get_user!, [id, opts])
      end)

      conn = get(conn, ~p"/api/auth/device_code/#{device_code.code}")

      refute json_response(conn, :bad_request)["access_token"]
      assert Repo.aggregate(from(t in "guardian_tokens", where: t.sub == ^to_string(squatter.id)), :count) == 0
    end

    test "returns bad request response if device code is expired", %{conn: conn} do
      # Given
      stub(Tuist.Time, :utc_now, fn -> ~U[2024-04-30 10:20:30Z] end)

      device_code =
        Accounts.create_device_code("AOKJ-1234", created_at: ~U[2024-04-30 10:14:30Z])

      # When
      conn = get(conn, ~p"/api/auth/device_code/#{device_code.code}")

      # Then
      json_response(conn, :bad_request)
    end

    test "returns user token when a device code is not expired and is authenticated", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])

      device_code =
        Accounts.create_device_code("AOKJ-1234", created_at: ~U[2024-04-30 10:14:30Z])

      stub(Tuist.Time, :utc_now, fn -> ~U[2024-04-30 10:15:32Z] end)
      Accounts.authenticate_device_code(device_code.code, user, nil, TuistWeb.RemoteIp.get(conn))

      # When
      conn = get(conn, ~p"/api/auth/device_code/#{device_code.code}")

      # Then
      response = json_response(conn, :ok)

      # The legacy user token is no longer handed out.
      refute Map.has_key?(response, "token")
      assert is_binary(response["access_token"])

      {:ok, access_token_claims} =
        Tuist.Authentication.decode_and_verify(response["access_token"], %{
          "typ" => "access"
        })

      assert access_token_claims["email"] == user.email
      assert access_token_claims["preferred_username"] == user.account.name

      {:ok, refresh_token_claims} =
        Tuist.Authentication.decode_and_verify(response["refresh_token"], %{
          "typ" => "refresh"
        })

      assert refresh_token_claims["email"] == user.email
      assert refresh_token_claims["preferred_username"] == user.account.name
    end
  end

  describe "GET /auth/device_codes/:device_code" do
    setup [:register_and_log_in_user]

    test "creates device code", %{conn: conn} do
      # Given
      device_code = "AOKJ-1234"

      # When
      conn = get(conn, ~p"/auth/device_codes/#{device_code}")

      # Then
      html_response(conn, 200)
      assert Accounts.get_device_code(device_code).code == device_code
    end

    test "does not create a new device code on a subsequent request", %{conn: conn} do
      # Given
      device_code = "AOKJ-1234"

      conn = get(conn, ~p"/auth/device_codes/#{device_code}")

      # When
      conn = get(conn, ~p"/auth/device_codes/#{device_code}")

      # Then
      html_response(conn, 200)
      assert length(Repo.all(DeviceCode)) == 1
    end
  end

  describe "POST /auth/refresh_token" do
    test "returns refreshed tokens if the refresh token is valid", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      {:ok, refresh_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})

      # Then
      response = json_response(conn, :ok)

      assert Tuist.Authentication.decode_and_verify(response["access_token"], %{
               "typ" => "access",
               "sub" => user.id
             })

      assert Tuist.Authentication.decode_and_verify(response["refresh_token"], %{
               "typ" => "refresh",
               "sub" => user.id
             })
    end

    test "stamps the refreshing request's origin, replacing the old token's", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      {:ok, refresh_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{"cache_origin" => "US-CA"},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      {:ok, unlocated_refresh_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{"cache_origin" => "US-CA"},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      stub(TuistWeb.RemoteIp, :origin, fn _ -> "DE" end)

      # When
      located =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})
        |> json_response(:ok)

      stub(TuistWeb.RemoteIp, :origin, fn _ -> nil end)

      unlocated =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: unlocated_refresh_token})
        |> json_response(:ok)

      # Then
      {:ok, access_claims} = Tuist.Authentication.decode_and_verify(located["access_token"])
      {:ok, refresh_claims} = Tuist.Authentication.decode_and_verify(located["refresh_token"])
      assert access_claims["cache_origin"] == "DE"
      assert refresh_claims["cache_origin"] == "DE"

      {:ok, unlocated_claims} = Tuist.Authentication.decode_and_verify(unlocated["access_token"])
      refute Map.has_key?(unlocated_claims, "cache_origin")
    end

    test "returns refreshed tokens when the refresh token resolves to an AuthenticatedAccount",
         %{conn: conn} do
      # Given
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      {:ok, refresh_token, _opts} =
        Tuist.Authentication.encode_and_sign(
          account,
          %{"type" => "account", "scopes" => ["preview_create"]},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})

      # Then
      response = json_response(conn, :ok)

      assert Tuist.Authentication.decode_and_verify(response["access_token"], %{
               "typ" => "access",
               "sub" => to_string(account.id)
             })

      assert Tuist.Authentication.decode_and_verify(response["refresh_token"], %{
               "typ" => "refresh",
               "sub" => to_string(account.id)
             })
    end

    test "returns bad request if the request has no body", %{conn: conn} do
      # When
      conn = post(conn, "/api/auth/refresh_token")

      # Then
      assert json_response(conn, :bad_request) == %{"message" => "Missing header: content-type"}
    end

    test "rejects a malformed refresh token", %{conn: conn} do
      assert %{"message" => "The refresh token is expired or invalid"} = refresh(conn, "refresh_token", :unauthorized)
    end

    @tag telemetry_listen: [:analytics, :authentication, :token_refresh, :error]
    test "returns bad request if the token is not a refresh token", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      cli_version = "1.2.3"

      {:ok, access_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :access,
          ttl: {4, :weeks}
        )

      # When
      conn =
        conn
        |> TuistWeb.Headers.put_cli_version(cli_version)
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: access_token})

      # Then
      assert json_response(conn, :unauthorized) == %{
               "message" => "The refresh token is invalid."
             }

      expected_metadata = %{cli_version: cli_version, reason: "invalid_token_type"}

      assert_receive {:telemetry_event,
                      %{
                        event: [:analytics, :authentication, :token_refresh, :error],
                        measurements: %{},
                        metadata: ^expected_metadata
                      }}
    end

    @tag telemetry_listen: [:analytics, :authentication, :token_refresh, :error]
    test "doesn't include the cli version with the telemetry event if it's not present in the header",
         %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      {:ok, access_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :access,
          ttl: {4, :weeks}
        )

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: access_token})

      # Then
      assert json_response(conn, :unauthorized) == %{
               "message" => "The refresh token is invalid."
             }

      expected_metadata = %{cli_version: nil, reason: "invalid_token_type"}

      assert_receive {:telemetry_event,
                      %{
                        event: [:analytics, :authentication, :token_refresh, :error],
                        measurements: %{},
                        metadata: ^expected_metadata
                      }}
    end

    test "returns bad request if the token belongs to a user that no longer exists", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      {:ok, access_token, _opts} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      Accounts.delete_user(user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: access_token})

      # Then
      assert json_response(conn, :unauthorized) == %{
               "message" => "The refresh token is expired or invalid"
             }
    end

    test "handles token_not_found error", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      # Create a token but then remove it from Guardian.
      {:ok, refresh_token, claims} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      Guardian.DB.on_revoke(claims, refresh_token)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})

      # Then
      assert json_response(conn, :unauthorized) == %{
               "message" => "The refresh token is expired or invalid"
             }
    end

    test "returns the same working tokens when a spent refresh token is replayed within the window", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)

      # When
      first = refresh(conn, refresh_token)
      replay = refresh(build_conn(), refresh_token)

      # Then
      assert %{"access_token" => access_token, "refresh_token" => new_refresh_token} = first
      assert replay == first
      assert Tuist.Authentication.authenticated_subject(access_token).id == user.id

      assert %{"refresh_token" => rotated_refresh_token} = refresh(build_conn(), new_refresh_token)
      refute rotated_refresh_token == new_refresh_token
    end

    test "replay ends on rotation, revocation or the window deadline" do
      user = AccountsFixtures.user_fixture()
      now = DateTime.utc_now(:second)
      deadline = DateTime.add(now, RefreshReplays.window_seconds())

      for event <- [:rotate, :revoke, :expire] do
        stub(Tuist.Time, :utc_now, fn -> now end)
        original = refresh_token_fixture(user)
        %{"refresh_token" => replacement} = pair = refresh(build_conn(), original)
        stub(Tuist.Time, :utc_now, fn -> DateTime.add(deadline, -1) end)
        assert refresh(build_conn(), original) == pair

        case event do
          :rotate -> refresh(build_conn(), replacement)
          :revoke -> {:ok, _} = Tuist.Authentication.revoke(replacement)
          :expire -> stub(Tuist.Time, :utc_now, fn -> deadline end)
        end

        assert %{"message" => "The refresh token is expired or invalid"} = refresh(build_conn(), original, :unauthorized)
      end
    end

    test "doesn't replay one refresh token's response for another", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      other_refresh_token = refresh_token_fixture(user)

      # When
      first = refresh(conn, refresh_token)
      other = refresh(build_conn(), other_refresh_token)

      # Then
      refute other["access_token"] == first["access_token"]
      refute other["refresh_token"] == first["refresh_token"]
      assert refresh(build_conn(), refresh_token) == first
    end

    test "concurrent exchanges of the same refresh token mint a single pair" do
      # Given
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)

      # When
      responses =
        1..4
        |> Enum.map(fn _ -> Task.async(fn -> refresh(build_conn(), refresh_token) end) end)
        |> Task.await_many()

      # Then
      assert responses |> Enum.uniq() |> length() == 1

      assert %{rows: [[1]]} =
               Repo.query!("SELECT count(*) FROM guardian_tokens WHERE sub = $1 AND typ = 'refresh'", [
                 to_string(user.id)
               ])
    end

    test "rejects an expired refresh token", %{conn: conn} do
      user = AccountsFixtures.user_fixture()

      {:ok, refresh_token, _claims} =
        Tuist.Authentication.encode_and_sign(user, %{},
          token_type: :refresh,
          ttl: {-10, :minute}
        )

      assert %{"message" => "The refresh token is expired or invalid"} = refresh(conn, refresh_token, :unauthorized)
    end

    test "rejects refresh tokens of deactivated users", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      user |> Ecto.Changeset.change(active: false) |> Repo.update!()

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})

      assert json_response(conn, :unauthorized) == %{"message" => "The refresh token is expired or invalid"}
    end

    test "a refresh racing a password reset yields no usable credentials", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      reset_token = reset_password_token(user)

      # The reset commits after the refresh verified the old token and before
      # it signs the new one, so the reset cannot see the new stored row.
      expect(Tuist.Authentication, :encode_and_sign, fn subject, claims, opts ->
        {:ok, _} = Accounts.reset_user_password(reset_token, %{password: "new valid password"})
        call_original(Tuist.Authentication, :encode_and_sign, [subject, claims, opts])
      end)

      # The refresh issues its tokens under the account's credential lock, so
      # the reset that landed meanwhile refuses them outright.
      assert conn
             |> put_req_header("content-type", "application/json")
             |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})
             |> json_response(:unauthorized)
    end
  end

  describe "link sign-in deprecation" do
    test "old clients finishing a link sign-in are told when it stops working", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      device_code = Accounts.create_device_code("LINK-#{System.unique_integer([:positive])}")
      {:ok, _} = Accounts.authenticate_device_code(device_code.code, user, nil, TuistWeb.RemoteIp.get(conn))

      conn =
        conn
        |> put_req_header("x-tuist-cli-version", "4.216.10")
        |> get(~p"/api/auth/device_code/#{device_code.code}")

      assert json_response(conn, :ok)["access_token"]
      [header] = get_resp_header(conn, "x-tuist-warnings")
      assert [warning] = header |> Base.decode64!() |> JSON.decode!()
      assert warning =~ "stops working on February 22, 2027"
    end

    test "clients on the standard device flow get no warning", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      {:ok, device_code} = Accounts.create_device_authorization()
      {:ok, _} = Accounts.approve_device_code_by_user_code(device_code.user_code, user)

      conn =
        conn
        |> put_req_header("x-tuist-cli-version", "4.217.0")
        |> get(~p"/api/auth/device_code/#{device_code.code}")

      assert json_response(conn, :ok)["access_token"]
      assert get_resp_header(conn, "x-tuist-warnings") == []
    end
  end

  describe "device codes and credential revocation" do
    test "a device code approved before a password reset grants nothing after it", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      device_code = Accounts.create_device_code("RESET-#{System.unique_integer([:positive])}")

      Accounts.authenticate_device_code(
        device_code.code,
        user,
        session(user, %{auth_method: :password}),
        TuistWeb.RemoteIp.get(conn)
      )

      {:ok, _} = Accounts.reset_user_password(reset_password_token(user), %{password: "new valid password"})

      assert conn |> get(~p"/api/auth/device_code/#{device_code.code}") |> json_response(:accepted) == %{}
    end
  end

  describe "POST /api/auth/refresh_token with SSO enforcement" do
    test "tokens from a device code approved without SSO keep refreshing for users no organization enforces it for",
         %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      :ok = Accounts.add_user_to_organization(user, organization, role: :user)

      %{"refresh_token" => refresh_token} = device_code_tokens(conn, user, session(user, %{auth_method: :password}))

      assert {:ok, claims} = Tuist.Authentication.decode_and_verify(refresh_token, %{"typ" => "refresh"})
      refute Map.has_key?(claims, "sso")
      assert %{"refresh_token" => _} = refresh(build_conn(), refresh_token)
    end

    test "tokens issued before they carried SSO proof keep refreshing for users no organization enforces it for",
         %{conn: conn} do
      user = AccountsFixtures.user_fixture()

      # The claims every CLI token had before this change.
      {:ok, refresh_token, _claims} =
        Tuist.Authentication.encode_and_sign(user, %{email: user.email, preferred_username: "legacy"},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      assert %{"refresh_token" => _} = refresh(conn, refresh_token)
    end

    test "tokens issued before they carried SSO proof take the identity the user linked through the provider",
         %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      organization = enforce_sso_for(user)

      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "apiauth-example.com"
      )

      %{"refresh_token" => refreshed_refresh_token} = refresh(conn, refresh_token)

      assert {:ok, %{"sso" => %{"provider" => "google", "provider_organization_id" => "apiauth-example.com"}} = claims} =
               Tuist.Authentication.decode_and_verify(refreshed_refresh_token)

      assert claims["sso"]["organization_id"] == organization.id
      refute Map.has_key?(claims, "sso_grace_until")
      assert %{"refresh_token" => _} = refresh(build_conn(), refreshed_refresh_token)
    end

    test "an identity linked to another provider tenant is no proof", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      enforce_sso_for(user)

      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "other.apiauth-example.com"
      )

      %{"refresh_token" => refreshed_refresh_token} = refresh(conn, refresh_token)

      assert {:ok, claims} = Tuist.Authentication.decode_and_verify(refreshed_refresh_token)
      refute Map.has_key?(claims, "sso")
      assert is_integer(claims["sso_grace_until"])
    end

    test "tokens without SSO proof refresh for a grace period that starts at their first refresh and never extends",
         %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      refresh_token = refresh_token_fixture(user)
      enforce_sso_for(user)
      now = DateTime.to_unix(DateTime.utc_now())

      %{"refresh_token" => first} = refresh(conn, refresh_token)
      assert {:ok, %{"sso_grace_until" => grace_until} = claims} = Tuist.Authentication.decode_and_verify(first)
      refute Map.has_key?(claims, "sso")
      assert_in_delta grace_until, now + 28 * 24 * 60 * 60, 60

      %{"refresh_token" => second} = refresh(build_conn(), first)
      assert {:ok, %{"sso_grace_until" => ^grace_until}} = Tuist.Authentication.decode_and_verify(second)
    end

    test "a scoped API refresh checks its issuer's SSO without spending the token", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      enforce_sso_for(user)

      claims = %{
        "type" => "account",
        "user_id" => user.id,
        "scopes" => ["mcp"],
        "sso_grace_until" => System.system_time(:second) - 1
      }

      {:ok, token, _} = Tuist.Authentication.encode_and_sign(user.account, claims, token_type: :refresh)

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/auth/refresh_token", %{refresh_token: token})
      |> json_response(:unauthorized)

      assert {:ok, %Accounts.AuthenticatedAccount{}, _} = Tuist.Authentication.refresh_resource(token)
    end

    test "tokens whose grace period ended stop refreshing, and are not spent", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      enforce_sso_for(user)

      {:ok, refresh_token, _claims} =
        Tuist.Authentication.encode_and_sign(
          user,
          %{"sso_grace_until" => DateTime.to_unix(DateTime.utc_now()) - 1},
          token_type: :refresh,
          ttl: {4, :weeks}
        )

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})

      # Existing CLIs answer 401 by removing the credentials and showing this.
      assert %{"message" => "Your organization requires single sign-on. Run `tuist auth login`" <> _} =
               json_response(conn, :unauthorized)

      # The refused token is not spent: signing in through the provider
      # links the identity that lets it refresh again.
      AccountsFixtures.oauth2_identity_fixture(
        user: user,
        provider: :google,
        provider_organization_id: "apiauth-example.com"
      )

      assert %{"refresh_token" => _} = refresh(build_conn(), refresh_token)
    end

    test "tokens from a device code approved through the organization's SSO keep its proof and keep refreshing",
         %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      enforce_sso_for(user)
      sso_session = session(user, %{auth_method: :google, provider_organization_id: "apiauth-example.com"})

      %{"access_token" => access_token, "refresh_token" => refresh_token} = device_code_tokens(conn, user, sso_session)

      for token <- [access_token, refresh_token] do
        assert {:ok, %{"sso" => %{"provider" => "google", "provider_organization_id" => "apiauth-example.com"}}} =
                 Tuist.Authentication.decode_and_verify(token)
      end

      %{"refresh_token" => refreshed_refresh_token} = refresh(build_conn(), refresh_token)

      # The proof carries over to the rotated token, so later refreshes pass too.
      assert {:ok, %{"sso" => %{"provider_organization_id" => "apiauth-example.com"}}} =
               Tuist.Authentication.decode_and_verify(refreshed_refresh_token)

      assert %{"refresh_token" => _} = refresh(build_conn(), refreshed_refresh_token)
    end

    test "tokens whose SSO proof no longer matches the organization drop it for a grace period", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      organization = enforce_sso_for(user)
      sso_session = session(user, %{auth_method: :google, provider_organization_id: "apiauth-example.com"})
      %{"refresh_token" => refresh_token} = device_code_tokens(conn, user, sso_session)

      organization |> Ecto.Changeset.change(sso_organization_id: "other.apiauth-example.com") |> Repo.update!()

      %{"refresh_token" => refreshed_refresh_token} = refresh(build_conn(), refresh_token)
      assert {:ok, claims} = Tuist.Authentication.decode_and_verify(refreshed_refresh_token)
      refute Map.has_key?(claims, "sso")
      assert is_integer(claims["sso_grace_until"])
    end
  end

  describe "POST /api/auth" do
    test "returns bad request if the request has no body", %{conn: conn} do
      # When
      conn = post(conn, "/api/auth")

      # Then
      assert json_response(conn, :bad_request) == %{"message" => "Missing header: content-type"}
    end

    test "refuses members of an organization that enforces single sign-on", %{conn: conn} do
      password = UUIDv7.generate()
      user = AccountsFixtures.user_fixture(password: password)
      enforce_sso_for(user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: password})

      assert %{"message" => "Your organization requires single sign-on." <> _} = json_response(conn, :unauthorized)
    end

    test "returns API tokens if the email and password are valid", %{conn: conn} do
      # Given
      password = UUIDv7.generate()

      user =
        [password: password] |> AccountsFixtures.user_fixture() |> Repo.preload(:account)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: password})

      # Then
      response = json_response(conn, :ok)

      {:ok, access_token_claims} =
        assert Tuist.Authentication.decode_and_verify(response["access_token"], %{
                 "typ" => "access"
               })

      assert access_token_claims["sub"] == to_string(user.id)
      assert access_token_claims["email"] == user.email
      assert access_token_claims["preferred_username"] == user.account.name

      {:ok, refresh_token_claims} =
        assert Tuist.Authentication.decode_and_verify(response["refresh_token"], %{
                 "typ" => "refresh"
               })

      assert refresh_token_claims["sub"] == to_string(user.id)
      assert refresh_token_claims["email"] == user.email
      assert refresh_token_claims["preferred_username"] == user.account.name
    end

    test "returns forbidden when email auth is disabled", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :email_auth_enabled?, fn -> false end)
      password = UUIDv7.generate()
      user = AccountsFixtures.user_fixture(password: password)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: password})

      # Then
      response = json_response(conn, :forbidden)
      assert response == %{"message" => "Email and password sign-in is disabled."}
    end

    test "returns unauthorized when the password is invalid", %{conn: conn} do
      # Given
      password = UUIDv7.generate()
      user = AccountsFixtures.user_fixture(password: password)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: "invalid_password"})

      # Then
      response = json_response(conn, :unauthorized)
      assert response == %{"message" => "Invalid email or password."}
    end

    test "returns unauthorized when the email is invalid", %{conn: conn} do
      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: "invalid_email", password: "password"})

      # Then
      response = json_response(conn, :unauthorized)
      assert response == %{"message" => "Invalid email or password."}
    end

    test "returns unauthorized when the user is not confirmed", %{conn: conn} do
      # Given
      password = UUIDv7.generate()
      user = AccountsFixtures.user_fixture(password: password, confirmed_at: nil)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: password})

      # Then
      response = json_response(conn, :unauthorized)
      assert response == %{"message" => "Please confirm your account before logging in."}
    end

    @tag :rate_limited
    test "fails the requests that go above the rate limit", %{conn: conn} do
      # Given
      password = UUIDv7.generate()

      user =
        [password: password] |> AccountsFixtures.user_fixture() |> Repo.preload(:account)

      # When
      conn = put_req_header(conn, "content-type", "application/json")

      # Then
      first_response =
        conn |> post("/api/auth", %{email: user.email, password: password}) |> json_response(:ok)

      {:ok, access_token_claims} =
        assert Tuist.Authentication.decode_and_verify(first_response["access_token"], %{
                 "typ" => "access"
               })

      assert access_token_claims["sub"] == to_string(user.id)
      assert access_token_claims["email"] == user.email
      assert access_token_claims["preferred_username"] == user.account.name

      {:ok, refresh_token_claims} =
        assert Tuist.Authentication.decode_and_verify(first_response["refresh_token"], %{
                 "typ" => "refresh"
               })

      assert refresh_token_claims["sub"] == to_string(user.id)
      assert refresh_token_claims["email"] == user.email
      assert refresh_token_claims["preferred_username"] == user.account.name

      second_response =
        conn
        |> post("/api/auth", %{email: user.email, password: "password"})
        |> json_response(:too_many_requests)

      assert second_response == %{"message" => "You've exceeded the rate limit. Try again later."}
    end
  end

  describe "POST /api/auth/apple" do
    test "returns bad request if the request has no body", %{conn: conn} do
      # When
      conn = post(conn, "/api/auth/apple")

      # Then
      assert json_response(conn, :bad_request) == %{"message" => "Missing header: content-type"}
    end

    test "refuses members of an organization that enforces single sign-on", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      enforce_sso_for(user)
      stub(Apple, :verify_apple_identity_token_and_create_user, fn _token, _code -> {:ok, user} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/apple", %{identity_token: "identity-token", authorization_code: "authorization-code"})

      assert %{"message" => "Your organization requires single sign-on." <> _} = json_response(conn, :unauthorized)
    end

    test "returns access and refresh tokens when Apple authentication succeeds", %{conn: conn} do
      # Given
      identity_token = "identity-token"
      authorization_code = "authorization-code"
      email = "my-apple@apiauth-example.com"
      user = AccountsFixtures.user_fixture(email: email)

      expect(Apple, :verify_apple_identity_token_and_create_user, fn ^identity_token, ^authorization_code ->
        {:ok, user}
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth/apple", %{
          identity_token: identity_token,
          authorization_code: authorization_code
        })

      # Then
      response = json_response(conn, :ok)

      {:ok, _access_token_claims} =
        Tuist.Authentication.decode_and_verify(response["access_token"], %{
          "typ" => "access"
        })

      {:ok, _refresh_token_claims} =
        Tuist.Authentication.decode_and_verify(response["refresh_token"], %{
          "typ" => "refresh"
        })

      {:ok, fetched_user} = Accounts.get_user_by_email(email)
      assert fetched_user.email == email
    end
  end

  defp refresh_token_fixture(user) do
    {:ok, refresh_token, _claims} =
      Tuist.Authentication.encode_and_sign(user, %{}, token_type: :refresh, ttl: {4, :weeks})

    refresh_token
  end

  defp refresh(conn, refresh_token, status \\ :ok) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/auth/refresh_token", %{refresh_token: refresh_token})
    |> json_response(status)
  end

  defp session(user, auth) do
    user |> Accounts.generate_user_session_token(auth) |> Accounts.get_user_session()
  end

  defp reset_password_token(user) do
    {token, user_token} = Accounts.UserToken.build_email_token(user, "reset_password")
    Repo.insert!(user_token)
    token
  end

  defp device_code_tokens(conn, user, session) do
    device_code = Accounts.create_device_code("SSO-#{System.unique_integer([:positive])}")
    Accounts.authenticate_device_code(device_code.code, user, session, TuistWeb.RemoteIp.get(conn))

    conn |> get(~p"/api/auth/device_code/#{device_code.code}") |> json_response(:ok)
  end

  defp enforce_sso_for(user) do
    organization = AccountsFixtures.organization_fixture()
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    # Enabling enforcement through `Accounts` also requires a verified login
    # email domain, which is not what these tests are about.
    organization
    |> Ecto.Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: "apiauth-example.com")
    |> Repo.update!()
  end
end
