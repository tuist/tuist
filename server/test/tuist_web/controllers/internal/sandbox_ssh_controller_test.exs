defmodule TuistWeb.Internal.SandboxSSHControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.SSHConnection
  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures
  alias TuistWeb.RateLimit

  @username "system:serviceaccount:tuist:tuist-sandbox-ssh"
  @line "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8"

  setup do
    stub(Environment, :sandbox_ssh_service_account_username, fn -> @username end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> true end)

    stub(Client, :create_bound_token_review, fn
      "gateway-token", "tuist-sandbox-ssh", _opts -> {:ok, %{username: @username}}
      _token, _audience, _opts -> {:error, :unauthenticated}
    end)

    user = AccountsFixtures.user_fixture(preload: [:account])
    session = user |> Accounts.generate_user_session_token() |> Accounts.get_user_session()
    {:ok, _} = UserSSHKey.add(user, session, @line)
    %{user: user}
  end

  defp call(conn, body, token \\ "gateway-token") do
    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> post("/_internal/sandboxes/ssh", body)
  end

  test "a protected SSH connection needs the owner's browser and the original terminal", %{conn: conn, user: user} do
    # Module log levels are shared with other tests, so run synchronously.
    modules = [SSHConnection, Sandboxes]
    previous = Logger.get_module_level(modules)
    Logger.put_module_level(modules, :info)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {module, level} <- previous, do: Logger.put_module_level(module, level)
    end)

    [key] = UserSSHKey.list(user)
    org = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    sandbox = SandboxesFixtures.sandbox_fixture(account: org.account, state: :running)
    base = %{public_key: @line, connection_token: Ecto.UUID.generate()}
    resolve = Map.merge(base, %{operation: "resolve", target: org.account.name})

    # A key registered before the upgrade may carry valid MFA proof, but
    # a gateway without a connection token must not be able to use it.
    key
    |> Ecto.Changeset.change(mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Repo.update!()

    legacy = json_response(call(conn, Map.delete(resolve, :connection_token)), 403)
    refute legacy["message"] =~ "login <handle>"
    refute Map.has_key?(json_response(call(conn, resolve), 403), "url")

    {%{"id" => id, "url" => url}, started} =
      with_log([level: :info], fn -> json_response(call(conn, Map.put(resolve, :interactive, "true")), 403) end)

    path = URI.parse(url).path
    assert redirected_to(get(log_in_user(conn, user), path)) =~ "mfa"
    {:ok, _, denied} = conn |> log_in_user(AccountsFixtures.user_fixture()) |> live(path)
    refute denied =~ "Get confirmation code"
    browser = log_in_user(conn, user, %{mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second)})
    session = Accounts.get_user_session(get_session(browser, :user_token))
    {:ok, view, _} = live(%{browser | remote_ip: {203, 0, 113, 42}}, path)
    {html, approved} = with_log([level: :info], fn -> view |> element("#confirm-ssh") |> render_click() end)
    code = html |> Floki.parse_document!() |> Floki.find("#ssh-code") |> Floki.text() |> String.trim()
    assert byte_size(code) == 12
    assert response(call(conn, resolve), 403)
    confirm = Map.merge(base, %{operation: "confirm", id: id, confirmation_token: code})
    assert response(call(conn, %{confirm | connection_token: Ecto.UUID.generate()}), 403)

    rejected =
      capture_log([level: :info], fn ->
        assert response(call(conn, %{confirm | confirmation_token: "wrong-code"}), 403)
      end)

    confirmed = capture_log([level: :info], fn -> assert response(call(conn, confirm), 200) end)
    assert response(call(conn, confirm), 403)
    assert json_response(call(conn, resolve), 200)["sandbox"]["id"] == sandbox.id
    assert response(call(conn, Map.put(resolve, :expected_account, to_string(user.account.id))), 404)
    assert response(call(conn, Map.put(resolve, :expected_account, to_string(org.account.id))), 200)
    assert response(call(conn, %{resolve | connection_token: Ecto.UUID.generate()}), 403)

    relay = %{relay_host: "10.0.0.9", relay_port: 7071, ticket: "t"}
    expect(Sandboxes, :open_pty, fn _ -> {:ok, relay} end)
    expect(Sandboxes, :open_port, fn _, 8080 -> {:ok, relay} end)
    connect = Map.merge(base, %{operation: "connect", id: sandbox.id, client_ip: "192.0.2.7"})
    forward = Map.merge(base, %{operation: "forward", target: org.account.name, port: "8080"})
    connected = capture_log([level: :info], fn -> assert response(call(conn, connect), 200) end)
    forwarded = capture_log([level: :info], fn -> assert response(call(conn, forward), 200) end)

    events = [
      {started, "ssh connection started: #{id}"},
      {approved,
       "ssh connection approved: #{id}, user #{user.id}, key #{key.fingerprint}, account #{org.account.id}, session #{session.id}, from 203.0.113.42"},
      {rejected, "ssh connection rejected: #{id}"},
      {confirmed, "ssh connection confirmed: #{id}, session #{session.id}"},
      {connected, "from 192.0.2.7 via ssh connection #{id}"},
      {forwarded, "via ssh connection #{id}"}
    ]

    for {log, _} <- events do
      refute log =~ base.connection_token
      refute log =~ code
      refute log =~ "wrong-code"
    end

    assert Enum.reject(events, fn {log, expected} -> log =~ expected end) == []
  end

  test "refuses callers that are not the gateway and keys nobody added", %{conn: conn} do
    assert conn |> call(%{operation: "authenticate", public_key: @line}, "other") |> response(401)

    other = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ"
    assert conn |> recycle() |> call(%{operation: "authenticate", public_key: other}) |> response(401)
  end

  # The gateway ends the member's session on a 401 but not on a 5xx.
  test "a token review Kubernetes could not do is not a refusal", %{conn: conn} do
    keepalive = %{operation: "keepalive", public_key: @line, id: Ecto.UUID.generate()}

    for reason <- [%Req.TransportError{reason: :timeout}, "Kubernetes API post returned 500", :not_found] do
      stub(Client, :create_bound_token_review, fn _token, _audience, _opts -> {:error, reason} end)
      assert conn |> call(keepalive) |> response(503)
    end
  end

  test "an existing key follows the person through rename and loss of their account", %{conn: conn, user: user} do
    auth = %{operation: "authenticate", public_key: @line}
    old = "old-#{user.id}"
    {:ok, first} = Accounts.update_account(user.account, %{name: old})
    {:ok, renamed} = Accounts.update_account(first, %{name: "renamed-#{user.id}"})
    assert conn |> call(auth) |> json_response(200) |> Map.fetch!("handle") == renamed.name

    org = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    assert {:error, changeset} = Accounts.update_account(org.account, %{name: old})
    assert changeset.errors[:name]
    create = %{operation: "create", public_key: @line, platform: "linux", account: old}
    assert %{"code" => "not_found"} = conn |> call(create) |> json_response(404)

    Repo.delete!(renamed)
    handle = org.account.name
    assert %{"handle" => "", "accounts" => [^handle]} = conn |> call(auth) |> json_response(200)
    explicit = %{create | account: handle}
    missing = Map.put(explicit, :account, "")
    assert %{"code" => "account_required"} = conn |> call(missing) |> json_response(422)
    assert %{"code" => "account_required"} = conn |> call(Map.put(missing, :repository, "acme/app")) |> json_response(422)

    assert %{"result" => "none"} =
             conn |> call(%{operation: "resolve", public_key: @line, target: handle}) |> json_response(200)

    Accounts.remove_user_from_organization(user, org)
    assert %{"handle" => "", "accounts" => []} = conn |> call(auth) |> json_response(200)
    assert %{"code" => "not_found"} = conn |> call(explicit) |> json_response(404)
  end

  test "names the member and resolves a target to a connection", %{conn: conn, user: user} do
    handle = user.account.name

    assert %{"handle" => ^handle, "accounts" => [^handle]} =
             conn |> call(%{operation: "authenticate", public_key: @line}) |> json_response(200)

    assert %{"result" => "none", "account" => ^handle} =
             conn |> recycle() |> call(%{operation: "resolve", public_key: @line, target: handle}) |> json_response(200)

    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :linux, state: :paused)
    id = sandbox.id

    assert %{"sandboxes" => [%{"id" => ^id, "platform" => "linux", "state" => "paused", "account" => ^handle}]} =
             conn |> recycle() |> call(%{operation: "list", public_key: @line}) |> json_response(200)

    expect(Sandboxes, :open_pty, fn %{id: ^id} -> {:ok, %{relay_host: "10.0.0.9", relay_port: 7071, ticket: "t"}} end)

    assert %{
             "kind" => "pty",
             "relay_host" => "10.0.0.9",
             "relay_port" => 7071,
             "ticket" => "t",
             "sandbox" => %{"id" => ^id}
           } =
             conn |> recycle() |> call(%{operation: "connect", public_key: @line, id: id}) |> json_response(200)

    assert %{"code" => "not_found"} =
             conn |> recycle() |> call(%{operation: "resolve", public_key: @line, target: "ffff9"}) |> json_response(404)
  end

  test "admits a port forward to a sandbox the member reaches, and to no other", %{conn: conn, user: user} do
    %{id: id} =
      SandboxesFixtures.sandbox_fixture(account: user.account, platform: :linux, state: :paused, name: "my-app")

    theirs = SandboxesFixtures.sandbox_fixture(account: AccountsFixtures.user_fixture(preload: [:account]).account)

    expect(Sandboxes, :open_port, 1, fn %{id: ^id}, 3773 ->
      {:ok, %{relay_host: "10.0.0.9", relay_port: 5910, ticket: "t", expires_at: nil, session: nil}}
    end)

    forward = %{operation: "forward", public_key: @line, target: "my-app", port: "3773"}

    assert %{"relay_host" => "10.0.0.9", "relay_port" => 5910, "ticket" => "t", "sandbox" => %{"id" => ^id}} =
             conn |> call(forward) |> json_response(200)

    for target <- [theirs.id, "nobody", ""] do
      assert %{"code" => "not_found"} =
               conn |> recycle() |> call(%{forward | target: target}) |> json_response(404)
    end

    assert conn |> recycle() |> call(%{forward | port: "ssh"}) |> response(400)
  end

  describe "rate limits" do
    # The real limits, small enough to reach. The day-long window keeps their
    # counters apart from the other tests' and from a minute boundary.
    setup do
      stub(RateLimit, :hit, fn key, opts ->
        call_original(RateLimit, :hit, [key, Keyword.merge(opts, limit: 3, window: to_timeout(day: 1))])
      end)

      user = AccountsFixtures.user_fixture(preload: [:account])
      session = user |> Accounts.generate_user_session_token() |> Accounts.get_user_session()
      line = random_key()
      {:ok, _} = UserSSHKey.add(user, session, line)
      %{key: line}
    end

    test "one member's calls use up only their own limit", %{conn: conn, key: line} do
      forward = %{operation: "forward", public_key: @line, target: "nobody", port: "3773"}
      for _ <- 1..3, do: assert(conn |> call(forward) |> response(404))
      assert %{"code" => "rate_limited"} = conn |> call(forward) |> json_response(429)

      # Same gateway Pod address, another member.
      assert conn |> call(%{forward | public_key: line}) |> response(404)
    end

    test "a member over their limit still has their access checked", %{conn: conn, key: line} do
      for _ <- 1..4, do: call(conn, %{operation: "list", public_key: line})
      assert conn |> call(%{operation: "list", public_key: line}) |> response(429)

      # The gateway keeps the session on a 429, so this must be the refusal.
      assert conn |> call(%{operation: "keepalive", public_key: line, id: Ecto.UUID.generate()}) |> response(404)
    end

    test "sign-ins count per client address, whichever keys it offers", %{conn: conn, key: line} do
      sign_in = fn key, ip -> call(conn, %{operation: "authenticate", public_key: key, client_ip: ip}) end
      flooding = random_ip()

      for _ <- 1..3, do: assert(random_key() |> sign_in.(flooding) |> response(401))
      assert random_key() |> sign_in.(flooding) |> response(429)
      assert line |> sign_in.(random_ip()) |> response(200)
    end

    test "callers that are not the gateway are limited before a token review", %{conn: conn, key: line} do
      conn = %{conn | remote_ip: List.to_tuple(for _ <- 1..4, do: :rand.uniform(254))}
      body = %{operation: "authenticate", public_key: line}
      for _ <- 1..4, do: assert(conn |> call(body, "other") |> response(401))

      reject(&Client.create_bound_token_review/3)
      assert conn |> call(body, "other") |> response(429)
    end

    defp random_key do
      blob = <<11::32, "ssh-ed25519", 32::32, :crypto.strong_rand_bytes(32)::binary>>
      "ssh-ed25519 " <> Base.encode64(blob)
    end

    defp random_ip, do: Enum.map_join(1..4, ".", fn _ -> :rand.uniform(254) end)
  end

  test "an unknown key gets a link and the session learns when it's added", %{conn: conn} do
    new_line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINFEsnJya0txcg1SZkOfrSdOPrEn7tRoYodGuu10BWr+"

    assert %{"status" => "pending", "code" => code, "url" => url, "fingerprint" => "SHA256:" <> _} =
             conn
             |> call(%{operation: "link_start", public_key: new_line, client_ip: "203.0.113.7"})
             |> json_response(200)

    assert url =~ ~r"/auth/ssh/[A-Z]{8}\z"
    assert %{remote_ip: "203.0.113.7"} = SSHKeyRequest.get(code)

    poll = fn ->
      conn |> recycle() |> call(%{operation: "link_status", public_key: new_line, code: code}) |> json_response(200)
    end

    assert poll.() == %{"status" => "pending"}

    other = AccountsFixtures.user_fixture()
    session = other |> Accounts.generate_user_session_token() |> Accounts.get_user_session()
    {:ok, confirmation} = SSHKeyRequest.approve(code, other, session)
    assert poll.() == %{"status" => "approved"}

    confirm = fn typed ->
      conn
      |> recycle()
      |> call(%{operation: "link_confirm", public_key: new_line, code: code, confirmation: typed})
    end

    wrong = if confirmation == "BBBBBB", do: "CCCCCC", else: "BBBBBB"
    assert %{"code" => "invalid_confirmation"} = wrong |> confirm.() |> json_response(422)
    assert %{"status" => "added"} = confirmation |> confirm.() |> json_response(200)
    assert %{"code" => "expired"} = confirmation |> confirm.() |> json_response(404)
    assert poll.() == %{"status" => "added"}
  end

  # Finding: `ssh-key add` from a session added keys without a browser
  # sign-in, so a key added through a phished link could add more keys that
  # outlive its removal.
  test "the lobby cannot add keys without a browser sign-in", %{conn: conn, user: user} do
    new_line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6 work"

    assert %{"code" => "browser_required"} =
             conn
             |> call(%{operation: "add_key", public_key: @line, new_public_key: new_line})
             |> json_response(403)

    assert [_only_the_original] = UserSSHKey.list(user)
  end

  test "the lobby lists and removes the member's keys", %{conn: conn} do
    assert %{"keys" => [%{"name" => "ssh-ed25519", "current" => true, "type" => "ssh-ed25519"}]} =
             conn |> call(%{operation: "keys", public_key: @line}) |> json_response(200)

    assert %{"code" => "not_found"} =
             conn |> recycle() |> call(%{operation: "remove_key", public_key: @line, key: "nope"}) |> json_response(404)

    assert %{"name" => "ssh-ed25519"} =
             conn
             |> recycle()
             |> call(%{operation: "remove_key", public_key: @line, key: "ssh-ed25519"})
             |> json_response(200)

    # The removed key no longer signs anyone in.
    assert conn |> recycle() |> call(%{operation: "keys", public_key: @line}) |> response(401)
  end
end
