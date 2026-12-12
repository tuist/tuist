defmodule Tuist.Sandboxes.PortsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.UserToken
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  require Logger

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :sandbox_ports_domain, fn -> "ports.example.net" end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :darwin)
    token = Accounts.generate_user_session_token(user)
    session = Accounts.get_user_session(token)
    %{user: user, sandbox: sandbox, session: session}
  end

  test "exposure is idempotent and revocation gives re-exposure a different URL", %{sandbox: sandbox, session: session} do
    assert {:ok, port} = Ports.expose(sandbox, 3200)
    assert {:ok, same} = Ports.expose(sandbox, 3200)
    assert same.id == port.id
    assert Ports.url(port) == "https://#{port.id}.ports.example.net/"
    assert [^port] = Ports.list(sandbox)
    {:ok, code} = Ports.issue_code(elem(Ports.get(port.id), 1), session, challenge("browser-one"))
    assert {:ok, token} = Ports.redeem(port.id, code, "browser-one")
    assert {:ok, _} = Ports.validate(port.id, token)
    assert :ok = Ports.unexpose(sandbox, 3200)
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
    assert {:ok, replacement} = Ports.expose(sandbox, 3200)
    refute replacement.id == port.id
  end

  test "codes are one-use, nonce- and exposure-bound; logout revokes browser access", %{
    sandbox: sandbox,
    session: session
  } do
    {:ok, port} = Ports.expose(sandbox, 3200)
    {:ok, other} = Ports.expose(sandbox, 4000)
    {:ok, port} = Ports.get(port.id)
    {:ok, code} = Ports.issue_code(port, session, challenge("nonce"))
    assert {:error, :unauthorized} = Ports.redeem(port.id, code, "wrong")
    assert {:error, :unauthorized} = Ports.redeem(other.id, code, "nonce")
    assert {:ok, token} = Ports.redeem(port.id, code, "nonce")
    assert {:error, :unauthorized} = Ports.redeem(port.id, code, "nonce")
    assert {:error, :unauthorized} = Ports.validate(other.id, token)
    Repo.delete!(Repo.get!(UserToken, session.id))
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
  end

  test "foreign users cannot mint a grant; codes expire", %{sandbox: sandbox, session: session} do
    {:ok, port} = Ports.expose(sandbox, 3200)
    {:ok, port} = Ports.get(port.id)
    foreign = AccountsFixtures.user_fixture()
    foreign_session = foreign |> Accounts.generate_user_session_token() |> Accounts.get_user_session()
    assert {:error, :forbidden} = Ports.issue_code(port, foreign_session, challenge("nonce"))
    now = Tuist.Time.utc_now()
    {:ok, code} = Ports.issue_code(port, session, challenge("nonce"))
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 61) end)
    assert {:error, :unauthorized} = Ports.redeem(port.id, code, "nonce")
  end

  test "grants expire at one hour and fail closed when sandbox access is disabled", %{sandbox: sandbox, session: session} do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)
    stub(Tuist.Time, :utc_now, fn -> now end)
    {:ok, port} = Ports.expose(sandbox, 3200)
    {:ok, port} = Ports.get(port.id)
    {:ok, code} = Ports.issue_code(port, session, challenge("nonce"))
    {:ok, token} = Ports.redeem(port.id, code, "nonce")
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 3599) end)
    assert {:ok, _} = Ports.validate(port.id, token)
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> false end)
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 3600) end)
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
  end

  test "membership and current SSO/MFA policy are rechecked on existing grants", %{user: user, session: session} do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    sandbox = SandboxesFixtures.sandbox_fixture(account: organization.account, platform: :darwin)
    {:ok, port} = Ports.expose(sandbox, 3200)
    {:ok, port} = Ports.get(port.id)
    {:ok, code} = Ports.issue_code(port, session, challenge("nonce"))
    {:ok, token} = Ports.redeem(port.id, code, "nonce")
    assert {:ok, _} = Ports.validate(port.id, token)

    organization =
      organization
      |> Ecto.Changeset.change(mfa_required_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
      |> Repo.update!()

    assert {:error, :unauthorized} = Ports.validate(port.id, token)
    organization = organization |> Ecto.Changeset.change(mfa_required_at: nil, sso_enforced: true) |> Repo.update!()
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
    organization = organization |> Ecto.Changeset.change(sso_enforced: false, mfa_required_at: nil) |> Repo.update!()
    assert {:ok, _} = Ports.validate(port.id, token)
    :ok = Accounts.remove_user_from_organization(user, organization)
    assert {:error, :unauthorized} = Ports.validate(port.id, token)
  end

  test "unsupported platforms and invalid ports fail without exposing anything", %{sandbox: sandbox} do
    assert {:error, :invalid_port} = Ports.expose(sandbox, 0)
    assert {:error, :invalid_port} = Ports.expose(sandbox, 65_536)
    assert {:error, :invalid_parameters} = Ports.expose(sandbox, 80, visibility: "everyone")
    stub(Environment, :sandbox_ports_domain, fn -> nil end)
    assert {:error, :ports_unavailable} = Ports.expose(sandbox, 80)
    assert [] = Ports.list(sandbox)
  end

  test "browser admission never resumes a sandbox that paused after authorization", %{sandbox: sandbox} do
    stale = sandbox |> Ecto.Changeset.change(state: :running) |> Repo.update!()
    current = stale |> Ecto.Changeset.change(state: :paused) |> Repo.update!()
    assert {:error, :invalid_state} = Sandboxes.open_port(stale, 3200, resume: false)
    assert Repo.reload!(current).state == :paused

    current
    |> Ecto.Changeset.change(state: :running, expires_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Repo.update!()

    assert {:error, :invalid_state} = Sandboxes.open_port(stale, 3200, resume: false)
  end

  test "access tokens admit programs until rotated or unexposed; public URLs admit anyone", %{user: user} do
    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :linux)
    assert {:ok, port} = Ports.expose(sandbox, 3000, by: user)
    assert port.visibility == "members"
    token = Ports.access_token(port, user)
    assert %{access_token: ^token, access_url: access_url} = Ports.serialize(port, user)
    assert access_url == "https://#{port.id}.ports.example.net/?tuist_port_token=#{token}"

    assert {:ok, _} = Ports.validate_access(port.id, token)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, nil)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token <> "x")
    # An exposure's token never opens another exposure.
    {:ok, other} = Ports.expose(sandbox, 3001, by: user)
    assert {:error, :unauthorized} = Ports.validate_access(other.id, token)
    # The holder is signed: naming another user breaks the token.
    [_holder, mac] = String.split(token, ".")
    assert {:error, :unauthorized} = Ports.validate_access(port.id, "u#{user.id + 1}.#{mac}")

    # Exposing again keeps the token; rotating revokes it.
    assert {:ok, _same} = Ports.expose(sandbox, 3000, by: user)
    assert {:ok, _} = Ports.validate_access(port.id, token)
    assert {:ok, rotated} = Ports.expose(sandbox, 3000, rotate_token: true, by: user)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token)
    assert {:ok, _} = Ports.validate_access(port.id, Ports.access_token(rotated, user))

    assert {:ok, %{visibility: "public"}} = Ports.expose(sandbox, 3000, visibility: "public", by: user)
    assert {:ok, _} = Ports.validate_access(port.id, nil)
    # Omitting visibility keeps it.
    assert {:ok, %{visibility: "public"}} = Ports.expose(sandbox, 3000, by: user)
    assert {:ok, %{visibility: "members"}} = Ports.expose(sandbox, 3000, visibility: "members", by: user)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, nil)

    stub(FeatureFlags, :sandboxes_enabled?, fn _account -> false end)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, Ports.access_token(rotated, user))
    reject(&FeatureFlags.sandboxes_enabled?/1)
    :ok = Ports.unexpose(sandbox, 3000)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, Ports.access_token(rotated, user))
  end

  test "a member's access token stops working once they lose access to the sandbox", %{user: user} do
    owner = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: owner, preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    sandbox = SandboxesFixtures.sandbox_fixture(account: organization.account, created_by_user_id: owner.id)
    {:ok, port} = Ports.expose(sandbox, 3000, by: owner)

    # The member is allowed to list the exposure and gets its access token.
    assert :ok = Ports.authorize(user, sandbox)
    %{access_token: token} = Ports.serialize(port, user)
    assert {:ok, _} = Ports.validate_access(port.id, token)

    # Creator-only access shuts the member out of the API...
    account = organization.account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
    assert {:error, :creator_only} = Ports.authorize(user, Repo.reload!(sandbox))
    # ...and out of the port, while the creator's own token keeps working.
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token)
    assert {:ok, _} = Ports.validate_access(port.id, Ports.access_token(port, owner))

    account |> Ecto.Changeset.change(sandbox_creator_only_access: false) |> Repo.update!()
    assert {:ok, _} = Ports.validate_access(port.id, token)
    :ok = Accounts.remove_user_from_organization(user, organization)
    assert {:error, :forbidden} = Ports.authorize(user, Repo.reload!(sandbox))
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token)
  end

  test "account tokens' access tokens follow the account token; exchanged ones follow creator-only access", %{
    user: user
  } do
    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, created_by_user_id: user.id)
    {:ok, port} = Ports.expose(sandbox, 3000, by: user)
    account_token = AccountsFixtures.account_token_fixture(account: user.account, scopes: ["account:sandboxes:write"])

    holder = %AuthenticatedAccount{
      account: user.account,
      scopes: account_token.scopes,
      all_projects: true,
      token_id: account_token.id
    }

    exchanged = %AuthenticatedAccount{account: user.account, scopes: ["account:sandboxes:write"], all_projects: true}
    assert :ok = Ports.authorize(holder, sandbox)
    token = Ports.access_token(port, holder)
    exchanged_token = Ports.access_token(port, exchanged)
    assert {:ok, _} = Ports.validate_access(port.id, token)
    assert {:ok, _} = Ports.validate_access(port.id, exchanged_token)

    account = user.account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
    assert {:error, :unauthorized} = Ports.validate_access(port.id, exchanged_token)
    # The account token didn't create the sandbox either.
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token)
    account |> Ecto.Changeset.change(sandbox_creator_only_access: false) |> Repo.update!()
    assert {:ok, _} = Ports.validate_access(port.id, token)

    Repo.delete!(account_token)
    assert {:error, :unauthorized} = Ports.validate_access(port.id, token)
  end

  test "token use, visibility changes and rotations are logged with who did them, never the token", %{user: user} do
    sandbox = SandboxesFixtures.sandbox_fixture(account: user.account)
    Logger.put_module_level(Sandboxes, :info)
    on_exit(fn -> Logger.delete_module_level(Sandboxes) end)

    log =
      capture_log([level: :info], fn ->
        {:ok, port} = Ports.expose(sandbox, 3000, visibility: "public", rotate_token: true, by: user)
        token = Ports.access_token(port, user)
        {:ok, _} = Ports.validate_access(port.id, token)
        {:ok, _} = Ports.validate_access(port.id, token)
        send(self(), {:token, token})
      end)

    assert_received {:token, token}
    by = "in #{sandbox.id} of account #{sandbox.account_id} by user #{user.id}"
    assert log =~ "HTTPS port 3000 visibility public #{by}"
    assert log =~ "HTTPS port 3000 access token rotation #{by}"
    # Once per holder and exposure, not per request.
    assert [_] = Regex.scan(~r/HTTPS port 3000 access token use #{by}/, log)
    refute log =~ token
    refute log =~ token |> String.split(".") |> List.last()
  end

  defp challenge(nonce), do: Base.encode16(:crypto.hash(:sha256, nonce), case: :lower)
end
