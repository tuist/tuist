defmodule TuistWeb.Internal.SandboxSSHControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kubernetes.Client
  alias Tuist.Sandboxes
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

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

  test "refuses callers that are not the gateway and keys nobody added", %{conn: conn} do
    assert conn |> call(%{operation: "authenticate", public_key: @line}, "other") |> response(401)

    other = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ"
    assert conn |> recycle() |> call(%{operation: "authenticate", public_key: other}) |> response(401)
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
    {:ok, _} = SSHKeyRequest.approve(code, other, session)
    assert poll.() == %{"status" => "added"}
  end

  test "the lobby lists, adds and removes the member's keys", %{conn: conn} do
    assert %{"keys" => [%{"name" => "ssh-ed25519", "current" => true, "type" => "ssh-ed25519"}]} =
             conn |> call(%{operation: "keys", public_key: @line}) |> json_response(200)

    new_line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6 work"

    assert %{"name" => "work", "fingerprint" => "SHA256:YXbyX5OWOiAx65l4PnKtZvZfnxuDrcZuS+MTUm9FXo8"} =
             conn
             |> recycle()
             |> call(%{operation: "add_key", public_key: @line, new_public_key: new_line})
             |> json_response(200)

    # Added at once: it signs in right away.
    assert conn |> recycle() |> call(%{operation: "keys", public_key: new_line}) |> json_response(200)

    assert %{"code" => "invalid_public_key"} =
             conn
             |> recycle()
             |> call(%{operation: "add_key", public_key: @line, new_public_key: "ssh-ed25519 nope"})
             |> json_response(400)

    assert %{"code" => "already_registered"} =
             conn
             |> recycle()
             |> call(%{operation: "add_key", public_key: @line, new_public_key: @line})
             |> json_response(409)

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
