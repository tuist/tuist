defmodule Tuist.Accounts.UserSSHKeyTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.Workers.SecurityNotificationWorker

  # Generated with ssh-keygen; the fingerprints are ssh-keygen -lf's output.
  @ed25519 "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8 me@laptop"
  @ed25519_fingerprint "SHA256:ZQDLkYQuR7Xa+KKfua/39yd37sg9W4H6R6HG5X0m67w"

  setup do
    user = user_fixture(preload: [:account])
    %{user: user, session: UserMFA.issue_session(user, %{auth_provider: "password"})}
  end

  test "adds a key named after its comment, fingerprinted like ssh-keygen", %{user: user, session: session} do
    assert {:ok, key} = UserSSHKey.add(user, session, "  #{@ed25519}\n")

    assert key.name == "me@laptop"
    assert key.fingerprint == @ed25519_fingerprint
    # Stored without the comment or any authorized_keys options.
    assert key.public_key == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdvj/HWTrXc4NCwAQ5nla/8g05vlXnV5/c9iCKjKIa8"
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "ssh_key_added"})
  end

  test "a key added from the lobby takes the signed-in key's sign-in", %{user: user} do
    sso_session = UserMFA.issue_session(user, %{auth_method: :google, provider_organization_id: "tuist.dev"})
    {:ok, signed_in} = UserSSHKey.add(user, sso_session, @ed25519)
    signed_in = Tuist.Repo.preload(signed_in, :user)

    assert {:ok, added} =
             UserSSHKey.add_from_key(
               signed_in,
               "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6 desk"
             )

    assert added.user_id == user.id
    assert added.name == "desk"
    # Not the lobby's own (password) sign-in: the SSO sign-in that added the
    # key the member connected with, with its second-factor time.
    assert {added.auth_provider, added.auth_provider_organization_id, added.mfa_verified_at} ==
             {"google", "tuist.dev", signed_in.mfa_verified_at}

    assert {:error, %Ecto.Changeset{}} = UserSSHKey.add_from_key(signed_in, @ed25519)
  end

  test "finds the key and its user from the key an SSH client offers", %{user: user, session: session} do
    {:ok, _} = UserSSHKey.add(user, session, @ed25519, "Laptop")
    [{offered, _}] = :ssh_file.decode(@ed25519, :auth_keys)

    assert %UserSSHKey{name: "Laptop", user: %{id: user_id}} = UserSSHKey.get_by_public_key(offered)
    assert user_id == user.id
  end

  test "a key belongs to one user", %{user: user, session: session} do
    {:ok, _} = UserSSHKey.add(user, session, @ed25519)
    other = user_fixture()
    other_session = UserMFA.issue_session(other, %{auth_provider: "password"})

    assert {:error, changeset} = UserSSHKey.add(other, other_session, @ed25519)
    assert "is already registered" in errors_on(changeset).public_key
  end

  test "rejects what is not a supported public key", %{user: user, session: session} do
    for {line, message} <- [
          {"not a key", "is not a supported OpenSSH public key"},
          {"#{@ed25519}\n#{@ed25519}", "must be a single key"},
          # A FIDO key; Erlang's :ssh cannot verify its signatures.
          {"sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIEX2 x",
           "is not a supported OpenSSH public key"},
          {rsa_line(1024), "RSA keys must have at least 2048 bits"}
        ] do
      assert {:error, changeset} = UserSSHKey.add(user, session, line)
      assert message in errors_on(changeset).public_key
      refute Map.has_key?(errors_on(changeset), :name)
    end

    assert {:ok, _} = UserSSHKey.add(user, session, rsa_line(2048))
  end

  test "adding needs the sign-in the user's organizations require", %{user: user} do
    organization = organization_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(user, organization, role: :user)

    organization
    |> Ecto.Changeset.change(mfa_required_at: DateTime.truncate(Tuist.Time.utc_now(), :second))
    |> Tuist.Repo.update!()

    password_session = user |> Tuist.Accounts.generate_user_session_token() |> Tuist.Accounts.get_user_session()
    assert {:error, :sign_in_requirement} = UserSSHKey.add(user, password_session, @ed25519)

    assert {:ok, key} = UserSSHKey.add(user, UserMFA.issue_session(user, %{auth_provider: "password"}), @ed25519)
    assert %DateTime{} = UserSSHKey.sign_in(key).mfa_verified_at
  end

  test "adding and removing need a fresh session", %{user: user, session: session} do
    {:ok, key} = UserSSHKey.add(user, session, @ed25519)

    assert UserSSHKey.add(user, nil, rsa_line(2048)) == {:error, :reauthentication_required}
    assert UserSSHKey.delete(user, nil, key.id) == {:error, :reauthentication_required}
    assert [_] = UserSSHKey.list(user)
  end

  test "only the owner removes a key", %{user: user, session: session} do
    {:ok, key} = UserSSHKey.add(user, session, @ed25519)
    other = user_fixture()
    other_session = UserMFA.issue_session(other, %{auth_provider: "password"})

    assert UserSSHKey.delete(other, other_session, key.id) == {:error, :not_found}
    assert UserSSHKey.delete(user, session, "not-a-uuid") == {:error, :not_found}
    assert {:ok, _} = UserSSHKey.delete(user, session, key.id)
    assert UserSSHKey.list(user) == []
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "ssh_key_removed"})
  end

  defp rsa_line(bits) do
    key = :public_key.generate_key({:rsa, bits, 65_537})
    public = {:RSAPublicKey, elem(key, 2), elem(key, 3)}
    [{public, []}] |> :ssh_file.encode(:auth_keys) |> String.trim()
  end
end
