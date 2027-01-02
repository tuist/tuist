defmodule Tuist.Sandboxes.SSHTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.SSHConnection
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.SSH
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  @line "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8"

  setup do
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    # A password sign-in without a second factor.
    session = user |> Accounts.generate_user_session_token() |> Accounts.get_user_session()
    {:ok, _} = UserSSHKey.add(user, session, @line)
    {:ok, key} = SSH.authenticate(@line)
    %{user: user, key: %{key | connection_token: Ecto.UUID.generate()}}
  end

  test "only an added key of an active user authenticates", %{user: user, key: key} do
    assert key.user.id == user.id
    assert key.user.account.id == user.account.id

    other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICaLxZWLon+NJbB8bawzpXbfgO67soLkia2RXJAAKvKV"
    assert {:error, :unauthorized} = SSH.authenticate(other)
    assert {:error, :unauthorized} = SSH.authenticate("not a key")

    user |> Ecto.Changeset.change(active: false) |> Repo.update!()
    assert {:error, :unauthorized} = SSH.authenticate(@line)
  end

  test "a full UUID reaches an older personal sandbox without probing a protected organization", %{user: user, key: key} do
    org = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    hidden = SandboxesFixtures.sandbox_fixture(account: org.account, state: :running)
    past = DateTime.add(Tuist.Time.utc_now(), -3600)
    %{id: id} = SandboxesFixtures.sandbox_fixture(account: user.account, state: :running, inserted_at: past)
    for _ <- 1..50, do: SandboxesFixtures.sandbox_fixture(account: user.account, state: :running)

    assert {:error, :not_found} = SSH.resolve(key, hidden.id)
    assert {:ok, %{id: ^id}} = SSH.resolve(key, String.upcase(id))
    assert {:ok, %{id: ^id}} = SSH.resolve(key, user.account.name <> "+" <> id)
    assert {:error, :not_found} = SSH.resolve(%{key | connection_token: nil}, user.account.name <> "+" <> id)
  end

  # Finding: `connect` looked sandboxes up by bare id, without the API's
  # purpose and legacy-thread filters, so an account admin's key reached
  # remote-execution VMs the API never exposes.
  test "connect and keepalive reach only the sandboxes the API exposes", %{user: user, key: key} do
    executor = SandboxesFixtures.sandbox_fixture(account: user.account, purpose: :remote_execution, state: :running)
    reject(&Sandboxes.open_pty/1)

    assert {:error, :not_found} = SSH.resolve(key, executor.id)
    assert {:error, :not_found} = SSH.connect(key, executor.id)
    assert {:error, :not_found} = SSH.keepalive(key, executor.id)
  end

  # Simulators bill per simulator, not their Mac, so a shell there would be
  # a whole Mac at a simulator's price.
  test "a simulator's Mac is neither listed nor connected to", %{user: user, key: key} do
    host =
      SandboxesFixtures.sandbox_fixture(
        account: user.account,
        platform: :darwin,
        state: :running,
        simulator_host: true
      )

    reject(&Sandboxes.open_pty/1)

    assert SSH.list(key) == []
    assert {:none, _account} = SSH.resolve(key, user.account.name)
    assert {:error, :simulator_host} = SSH.connect(key, host.id)
  end

  test "an account handle attaches to its newest running sandbox, else a paused one", %{user: user, key: key} do
    handle = user.account.name
    assert {:none, %{id: account_id}} = SSH.resolve(key, String.upcase(handle))
    assert account_id == user.account.id

    paused = SandboxesFixtures.sandbox_fixture(account: user.account, state: :paused)
    assert {:ok, %{id: id}} = SSH.resolve(key, handle)
    assert id == paused.id

    running = SandboxesFixtures.sandbox_fixture(account: user.account, state: :running)
    _newer_paused = SandboxesFixtures.sandbox_fixture(account: user.account, state: :paused)
    assert {:ok, %{id: id}} = SSH.resolve(key, handle)
    assert id == running.id

    assert :lobby = SSH.resolve(key, "")
  end

  test "an id prefix picks one reachable sandbox", %{user: user, key: key} do
    a = SandboxesFixtures.sandbox_fixture(account: user.account, id: "aaaa1111-0000-4000-8000-000000000000")
    _b = SandboxesFixtures.sandbox_fixture(account: user.account, id: "aaaa2222-0000-4000-8000-000000000000")
    SandboxesFixtures.sandbox_fixture(account: user.account, id: "bbbb1111-0000-4000-8000-000000000000", state: :deleted)

    assert {:ok, %{id: id}} = SSH.resolve(key, "aaaa1")
    assert id == a.id
    assert {:error, :ambiguous} = SSH.resolve(key, "aaaa")
    assert {:error, :not_found} = SSH.resolve(key, "bbbb1")
    # `ssh tuist.run` sends the local username: anything that is neither an
    # account nor an id prefix of at least four characters is the lobby.
    assert :lobby = SSH.resolve(key, "aaa")
    assert :lobby = SSH.resolve(key, "marek")
  end

  test "a sandbox's name picks it; a target of hex digits is only an id prefix", %{user: user, key: key} do
    named =
      SandboxesFixtures.sandbox_fixture(account: user.account, name: "brisk", id: "cccc1111-0000-4000-8000-000000000000")

    prefixed = SandboxesFixtures.sandbox_fixture(account: user.account, id: "aaaa1111-0000-4000-8000-000000000000")
    # Named before names of that form were refused.
    SandboxesFixtures.sandbox_fixture(account: user.account, name: "aaaa", id: "dddd1111-0000-4000-8000-000000000000")
    SandboxesFixtures.sandbox_fixture(account: user.account, name: "gone", state: :deleted)

    assert {:ok, %{id: id, name: "brisk"}} = SSH.resolve(key, "brisk")
    assert id == named.id
    assert %{name: "brisk"} = SSH.serialize(%{named | account: user.account})
    # Names are case-sensitive; a deleted sandbox's name is free.
    assert :lobby = SSH.resolve(key, "Brisk")
    assert :lobby = SSH.resolve(key, "gone")

    assert {:ok, %{id: prefixed_id}} = SSH.resolve(key, "aaaa")
    assert prefixed_id == prefixed.id
    assert {:ok, %{id: ^prefixed_id}} = SSH.resolve(key, "AAAA")
  end

  test "without a personal account the local login cannot select an organization or sandbox", %{user: user, key: key} do
    org = AccountsFixtures.organization_fixture(name: "northwind", preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    %{id: id} = SandboxesFixtures.sandbox_fixture(account: org.account, name: "brisk", state: :paused)
    assert {:ok, %{id: ^id}} = SSH.resolve(key, "northwind")

    Repo.delete!(user.account)
    {:ok, unlinked} = SSH.authenticate(@line)
    unlinked = %{unlinked | connection_token: key.connection_token}

    for target <- ["northwind", "brisk", String.slice(id, 0, 8)] do
      assert :lobby = SSH.resolve(unlinked, target)
      assert {:error, :not_found} = SSH.forward(unlinked, target, 8080)
    end

    assert {:ok, %{id: ^id}} = SSH.resolve(unlinked, "northwind+brisk")
    assert {:ok, %{id: ^id}} = SSH.resolve(unlinked, "northwind+" <> id)
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    assert :lobby = SSH.resolve(unlinked, "northwind")
    assert {:error, {:sign_in_required, _}} = SSH.resolve(unlinked, "northwind+brisk")
  end

  test "a protected handle cannot redirect a shell or port to another workspace's guest", %{user: user, key: key} do
    org = AccountsFixtures.organization_fixture(name: "northwind", preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    assert {:error, {:sign_in_required, _}} = SSH.resolve(key, "northwind")
    guest = SandboxesFixtures.sandbox_fixture(account: user.account, name: "northwind", state: :running)
    assert {:error, {:sign_in_required, _}} = SSH.resolve(key, "northwind")
    assert {:error, {:sign_in_required, _}} = SSH.forward(key, "northwind", 8080)
    Accounts.UserMFA.issue_session(user, %{})
    stub(FeatureFlags, :sandboxes_enabled?, fn account -> account.id != org.account.id end)
    assert :lobby = SSH.resolve(key, "northwind")
    assert {:error, :not_found} = SSH.forward(key, "northwind", 8080)
    assert {:ok, %{id: id}} = SSH.resolve(key, guest.id)
    assert id == guest.id
  end

  test "a handle matching a protected guest ID cannot capture shells or forwards", %{user: user, key: key} do
    org = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    SandboxesFixtures.sandbox_fixture(account: org.account, id: "abcd1234-0000-4000-8000-000000000000")
    other = AccountsFixtures.organization_fixture(name: "abcd1234", preload: [:account])
    :ok = Accounts.add_user_to_organization(user, other, role: :user)
    assert {:error, :ambiguous} = SSH.resolve(key, "abcd1234")
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    assert {:error, :workspace_required} = SSH.resolve(key, "abcd1234")
    SandboxesFixtures.sandbox_fixture(account: other.account, name: "other-guest", state: :running)
    assert {:error, :workspace_required} = SSH.resolve(key, "ABCD1234")
    assert {:error, :workspace_required} = SSH.forward(key, "abcd1234", 8080)
    assert {:ok, %{name: "other-guest"}} = SSH.resolve(key, "abcd1234+other-guest")
  end

  test "organization access follows only the confirmed session and original membership", %{user: user, key: key} do
    organization = AccountsFixtures.organization_fixture(preload: [:account])

    outsider =
      SandboxesFixtures.sandbox_fixture(account: organization.account, id: "cccc1111-0000-4000-8000-000000000000")

    assert {:error, :not_found} = SSH.resolve(key, "cccc1")

    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    assert {:ok, %{id: id}} = SSH.resolve(key, "cccc1")
    assert id == outsider.id

    # A sandbox serving an Amp Orb is admin-only inside.
    SandboxesFixtures.sandbox_fixture(
      account: organization.account,
      id: "dddd1111-0000-4000-8000-000000000000",
      amp_orb_id: "orb"
    )

    assert {:error, :not_found} = SSH.resolve(key, "dddd1")

    # Neither a different user's session nor a legacy key's proof counts.
    Accounts.UserMFA.issue_session(AccountsFixtures.user_fixture(), %{})

    key =
      key |> Ecto.Changeset.change(mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second)) |> Repo.update!()

    organization
    |> Ecto.Changeset.change(mfa_required_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Repo.update!()

    assert {:error, :not_found} = SSH.resolve(key, "cccc1")
    assert {:error, {:sign_in_required, _}} = SSH.resolve(key, organization.account.name <> "+cccc1")
    assert {:error, {:sign_in_required, _}} = SSH.resolve(key, organization.account.name <> "+absent")
    assert Enum.map(SSH.accounts(key), & &1.id) == [user.account.id]
    assert {:error, :not_found} = SSH.resolve(%{key | connection_token: nil}, "cccc1")
    local = SandboxesFixtures.sandbox_fixture(account: user.account, name: "work-guest", state: :running)
    local_id = local.id
    assert {:error, :workspace_required} = SSH.resolve(key, local.name)
    assert {:error, :workspace_required} = SSH.resolve(key, String.slice(local.id, 0, 12))
    assert {:ok, %{id: ^local_id}} = SSH.resolve(key, local.id)
    SandboxesFixtures.sandbox_fixture(account: organization.account, name: local.name, state: :running)
    assert {:error, :workspace_required} = SSH.resolve(key, local.name)
    assert {:error, :workspace_required} = SSH.forward(key, local.name, 8080)
    assert {:ok, %{id: local_id}} = SSH.resolve(key, user.account.name <> "+" <> local.name)
    assert local_id == local.id
    assert {:error, :sign_in_required} = SSH.connect(key, outsider.id)
    assert {:error, :sign_in_required} = SSH.keepalive(key, outsider.id)
    assert {:error, {:sign_in_required, _}} = SSH.create(key, organization.account.name, "linux")
    session = Accounts.UserMFA.issue_session(user, %{})
    {:ok, request} = SSHConnection.start(key, organization.account)
    {:ok, code} = SSHConnection.approve(request.id, organization.account.name, session)
    assert :error = SSHConnection.confirm(key, request.id, "wrong")
    assert {:error, :sign_in_required} = SSH.keepalive(key, outsider.id)
    assert :ok = SSHConnection.confirm(key, request.id, code)
    assert :error = SSHConnection.confirm(key, request.id, code)
    assert {:ok, %{id: ^id}} = SSH.resolve(key, "cccc1")
    other = Accounts.UserMFA.issue_session(user, %{})
    :ok = Accounts.delete_user_session_token(session.token)
    assert {:error, :sign_in_required} = SSH.keepalive(key, outsider.id)
    {:ok, request} = SSHConnection.start(key, organization.account)
    {:ok, code} = SSHConnection.approve(request.id, organization.account.name, other)
    :ok = SSHConnection.confirm(key, request.id, code)
    assert {:ok, %{id: ^id}} = SSH.resolve(key, "cccc1")
    :ok = Accounts.remove_user_from_organization(user, organization)
    assert {:error, :not_found} = SSH.keepalive(key, outsider.id)
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    assert {:error, :sign_in_required} = SSH.keepalive(key, outsider.id)
  end

  test "expired sessions and pending MFA challenges cannot satisfy the owner’s policy", %{user: user, key: key} do
    org = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, org, role: :user)
    {:ok, _} = Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)

    for attrs <- [
          [last_active_at: DateTime.add(now, -7, :day)],
          [inserted_at: DateTime.to_naive(DateTime.add(now, -30, :day))],
          [context: "mfa"]
        ] do
      session = user |> Accounts.UserMFA.issue_session(%{}) |> Ecto.Changeset.change(attrs) |> Repo.update!()
      {:ok, request} = SSHConnection.start(key, org.account)
      assert :error = SSHConnection.approve(request.id, org.account.name, session)
    end
  end

  test "SSO confirmation is scoped to one key, transport, tenant and time window", %{user: user, key: key} do
    line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICaLxZWLon+NJbB8bawzpXbfgO67soLkia2RXJAAKvKV"
    {:ok, added} = UserSSHKey.add(user, Accounts.UserMFA.issue_session(user, %{}), line)

    [a, b] =
      for domain <- ["first.example", "second.example"] do
        org = AccountsFixtures.organization_fixture(preload: [:account])
        :ok = Accounts.add_user_to_organization(user, org, role: :user)

        org
        |> Ecto.Changeset.change(sso_enforced: true, sso_provider: :google, sso_organization_id: domain)
        |> Repo.update!()
      end

    session = fn org ->
      user
      |> Accounts.generate_user_session_token(%{auth_method: :google, provider_organization_id: org.sso_organization_id})
      |> Accounts.get_user_session()
    end

    first = session.(a)
    {:ok, second_key} = SSH.authenticate(added.public_key)
    second_key = %{second_key | connection_token: key.connection_token}
    other = %{key | connection_token: Ecto.UUID.generate()}
    {:ok, request} = SSHConnection.start(key, a.account)
    second = session.(b)
    assert :error = SSHConnection.approve(request.id, a.account.name, second)
    assert :error = SSHConnection.approve(request.id, b.account.name, first)
    {:ok, code} = SSHConnection.approve(request.id, a.account.name, first)
    assert :error = SSHConnection.confirm(second_key, request.id, code)
    assert :error = SSHConnection.confirm(other, request.id, code)
    :ok = SSHConnection.confirm(key, request.id, code)
    assert Enum.map(SSH.accounts(key), & &1.id) == [user.account.id, a.account.id]
    assert Enum.map(SSH.accounts(other), & &1.id) == [user.account.id]
    assert SSH.accounts(second_key) == SSH.accounts(other)
    {:ok, request} = SSHConnection.start(key, b.account)
    {:ok, code} = SSHConnection.approve(request.id, b.account.name, second)
    :ok = SSHConnection.confirm(key, request.id, code)
    assert length(SSH.accounts(key)) == 3
    a |> Ecto.Changeset.change(sso_organization_id: "changed.example") |> Repo.update!()
    assert Enum.map(SSH.accounts(key), & &1.id) == [user.account.id, b.account.id]
    request |> Ecto.Changeset.change(expires_at: DateTime.truncate(Tuist.Time.utc_now(), :second)) |> Repo.update!()
    assert Enum.map(SSH.accounts(key), & &1.id) == [user.account.id]
  end

  test "connect resumes through the relay to sshd on macOS and a terminal on Linux", %{user: user, key: key} do
    mac = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :darwin, state: :paused)
    linux = SandboxesFixtures.sandbox_fixture(account: user.account, platform: :linux)

    session_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID26p2/C95kSZPOeIlqJ7uLd07wMDduIXL+u8ZDEkcE/"

    # The gateway's session key is authorized for the guest user, with an
    # expiry, before the relay to sshd opens.
    expect(Sandboxes, :exec, fn %{id: id}, ["/bin/sh", "-c", _script, "sh", expiry, ^session_key], _opts ->
      assert id == mac.id
      assert expiry =~ ~r/\A\d{12}\z/
      {:ok, %{exit_code: 0, stdout: "runner\n", stderr: ""}}
    end)

    expect(Sandboxes, :open_port, fn %{id: id}, 22 ->
      assert id == mac.id
      {:ok, %{relay_host: "relay.mac", relay_port: 7443, ticket: "t1", expires_at: nil, session: nil}}
    end)

    expect(Sandboxes, :open_pty, fn %{id: id} ->
      assert id == linux.id
      {:ok, %{relay_host: "10.0.0.9", relay_port: 7071, ticket: "t2", expires_at: nil}}
    end)

    assert {:error, :invalid_session_key} = SSH.connect(key, mac.id)
    assert {:error, :invalid_session_key} = SSH.connect(key, mac.id, session_key <> " comment")

    assert {:ok, %{kind: "ssh", relay_host: "relay.mac", relay_port: 7443, ticket: "t1", user: "runner"}} =
             SSH.connect(key, mac.id, session_key)

    # Who reached which sandbox, through what they typed, from where and
    # with their agent.
    expect(Sandboxes, :log_guest_action, fn %{id: id}, kind, %{id: user_id} ->
      assert {id, user_id} == {linux.id, user.id}
      assert kind == ~s(ssh with key #{key.fingerprint} as "brisk" from 203.0.113.7 forwarding its SSH agent)
      :ok
    end)

    assert {:ok, %{kind: "pty", relay_host: "10.0.0.9", ticket: "t2"}} =
             SSH.connect(key, linux.id, nil, target: "brisk", client_ip: "203.0.113.7", agent_forwarding: true)

    assert %{last_used_at: %DateTime{}} = Repo.get!(UserSSHKey, key.id)

    # An open session keeps its sandbox from the idle pause.
    assert :ok = SSH.keepalive(key, linux.id)
    assert %{last_active_at: %DateTime{}} = Repo.get!(Sandboxes.Sandbox, linux.id)
  end

  test "repository creation never switches billing accounts when a confirmation expires", %{user: user, key: key} do
    [a, b] =
      for name <- ["alpha-team", "beta-team"] do
        org = AccountsFixtures.organization_fixture(name: name, preload: [:account])
        :ok = Accounts.add_user_to_organization(user, org, role: :user)
        ProjectsFixtures.project_fixture(account: org.account, vcs_connection: [repository_full_handle: "acme/app"])
        SandboxesFixtures.sandbox_fixture(account: org.account, name: "taken")
        org
      end

    {:ok, _} = Accounts.update_organization_mfa_requirement(a, Tuist.Time.utc_now())
    opts = [repository: "acme/app", name: "taken"]
    assert {:error, :account_required} = SSH.create(key, nil, "macos", opts)
    assert {:error, {:sign_in_required, _}} = SSH.create(key, a.account.name, "macos", opts)
    assert {:error, {:name_taken, "taken", _}} = SSH.create(key, b.account.name, "macos", opts)
    {:ok, request} = SSHConnection.start(key, a.account)
    {:ok, code} = SSHConnection.approve(request.id, a.account.name, Accounts.UserMFA.issue_session(user, %{}))
    :ok = SSHConnection.confirm(key, request.id, code)
    assert {:error, :account_required} = SSH.create(key, nil, "macos", opts)
  end

  test "a repository picks the account that connects it, and one none connects makes no sandbox", %{user: user, key: key} do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    ProjectsFixtures.project_fixture(account: organization.account, vcs_connection: [repository_full_handle: "acme/app"])
    taken = SandboxesFixtures.sandbox_fixture(account: organization.account, name: "taken")

    # The organization's create runs (and stops at the name its sandbox
    # holds) though the personal account comes first.
    assert {:error, {:name_taken, "taken", id}} = SSH.create(key, nil, "macos", repository: "acme/app", name: "taken")
    assert id == taken.id

    assert {:error, :repository_not_connected} =
             SSH.create(key, user.account.name, "macos", repository: "acme/app")

    assert {:error, :repository_not_connected} = SSH.create(key, nil, "macos", repository: "acme/other")
    assert {:error, :repository_not_connected} = SSH.create(key, nil, "macos", repository: "not a repository")
    assert {:error, :account_required} = SSH.create(key, nil, "macos", repository: "https://gitlab.com/acme/app.git")

    Repo.delete!(user.account)
    {:ok, unlinked} = SSH.authenticate(@line)
    assert {:error, :account_required} = SSH.create(unlinked, nil, "macos", repository: "acme/app", name: "taken")

    assert {:error, {:name_taken, "taken", ^id}} =
             SSH.create(unlinked, organization.account.name, "macos", repository: "acme/app", name: "taken")
  end

  test "another member's sandbox or account named after a sandbox's id prefix does not take its place", %{
    user: user,
    key: key
  } do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    member = AccountsFixtures.user_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(member, organization, role: :user)

    mine = SandboxesFixtures.sandbox_fixture(account: user.account, created_by_user_id: user.id)
    prefix = String.slice(mine.id, 0, 8)

    # No new sandbox takes a name of that form, in any case.
    for name <- [prefix, String.upcase(prefix), mine.id, "dead-beef"] do
      assert %{errors: [name: {"must not look like a sandbox id" <> _, _}]} =
               %Sandboxes.Sandbox{}
               |> Sandboxes.Sandbox.create_changeset(%{name: name})
               |> Map.update!(:errors, &Keyword.take(&1, [:name]))
    end

    assert %{errors: errors} = Sandboxes.Sandbox.create_changeset(%Sandboxes.Sandbox{}, %{name: "dead-beef-2g"})
    refute errors[:name]

    # One named so before still does not answer to the prefix.
    _lure =
      SandboxesFixtures.sandbox_fixture(account: organization.account, name: prefix, created_by_user_id: member.id)

    assert {:ok, %{id: id}} = SSH.resolve(key, prefix)
    assert id == mine.id

    # Nor does an account whose handle is the prefix: that is ambiguous.
    organization.account |> Ecto.Changeset.change(name: prefix) |> Repo.update!()
    assert {:error, :ambiguous} = SSH.resolve(key, prefix)
  end
end
