defmodule Tuist.Sandboxes.SSHTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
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
    %{user: user, key: key}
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

  # Finding: `connect` looked sandboxes up by bare id, without the API's
  # purpose and legacy-thread filters, so an account admin's key reached
  # remote-execution VMs the API never exposes.
  test "connect and keepalive reach only the sandboxes the API exposes", %{user: user, key: key} do
    executor = SandboxesFixtures.sandbox_fixture(account: user.account, purpose: :remote_execution, state: :running)
    reject(&Sandboxes.open_pty/1)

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

  test "organizations follow membership, integration sandboxes and the key's sign-in", %{user: user, key: key} do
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

    # The key was added with a password sign-in, so an organization that now
    # requires a second factor drops out until the member adds a key again.
    organization
    |> Ecto.Changeset.change(mfa_required_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Repo.update!()

    assert {:error, :not_found} = SSH.resolve(key, "cccc1")
    assert Enum.map(SSH.accounts(key), & &1.id) == [user.account.id]
    assert {:error, :not_found} = SSH.connect(key, outsider.id)
    assert {:error, :not_found} = SSH.keepalive(key, outsider.id)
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
