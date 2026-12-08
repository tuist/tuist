defmodule Tuist.Accounts.SSHKeyRequestTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserSSHKey

  # Generated with ssh-keygen; the fingerprint is ssh-keygen -lf's output.
  @line "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINFEsnJya0txcg1SZkOfrSdOPrEn7tRoYodGuu10BWr+"
  @fingerprint "SHA256:HH52+fkGo3hItPL023GGn5rPwKTUyNdk1+O88DG6A20"

  setup do
    user = user_fixture(preload: [:account])
    %{user: user, session: UserMFA.issue_session(user, %{auth_provider: "password"})}
  end

  test "a member adds the waiting key with their sign-in, once", %{user: user, session: session} do
    assert {:ok, code, request} = SSHKeyRequest.start(@line, "203.0.113.7")
    assert request.fingerprint == @fingerprint
    assert code =~ ~r/\A[B-DF-HJ-NP-TV-XZ]{8}\z/
    assert SSHKeyRequest.status(code, @line) == :pending

    # The code works however the member types it.
    assert {:ok, key} = SSHKeyRequest.approve(String.downcase(SSHKeyRequest.format(code)), user, session, "MacBook")
    assert %{name: "MacBook", fingerprint: @fingerprint, auth_provider: "password"} = key
    assert key.user_id == user.id

    assert SSHKeyRequest.status(code, @line) == :added
    assert SSHKeyRequest.get(code) == nil
    assert {:error, :not_found} = SSHKeyRequest.approve(code, user, session)
  end

  test "a request needs its own key, a fresh sign-in and an unexpired code", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    other_line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6"

    # The code is the secret; another key cannot ride on it.
    assert SSHKeyRequest.status(code, other_line) == :expired

    stale = UserMFA.issue_session(user, %{auth_provider: "password"})
    now = Tuist.Time.utc_now()
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 301) end)
    assert {:error, :reauthentication_required} = SSHKeyRequest.approve(code, user, stale)
    assert SSHKeyRequest.status(code, @line) == :pending

    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, SSHKeyRequest.ttl_seconds() + 1) end)
    assert SSHKeyRequest.status(code, @line) == :expired
    assert {:error, :not_found} = SSHKeyRequest.approve(code, user, session)
  end

  test "a new request replaces the key's earlier code", %{user: user, session: session} do
    {:ok, first, _} = SSHKeyRequest.start(@line, nil)
    {:ok, second, _} = SSHKeyRequest.start(@line, nil)

    assert SSHKeyRequest.get(first) == nil
    assert {:ok, _} = SSHKeyRequest.approve(second, user, session)
    assert {:error, :already_registered} = SSHKeyRequest.start(@line, nil)
    assert {:error, :invalid_public_key} = SSHKeyRequest.start("ssh-ed25519 nope", nil)
  end

  test "ssh-key rm removes a key by fingerprint or unique name", %{user: user, session: session} do
    {:ok, _} = UserSSHKey.add(user, session, @line, "Laptop")

    {:ok, _} =
      UserSSHKey.add(
        user,
        session,
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6",
        "Laptop"
      )

    assert {:error, :ambiguous} = UserSSHKey.remove(user, "Laptop")
    assert {:error, :not_found} = UserSSHKey.remove(user_fixture(), @fingerprint)
    assert {:ok, %{fingerprint: @fingerprint}} = UserSSHKey.remove(user, String.trim_leading(@fingerprint, "SHA256:"))
    assert {:ok, _} = UserSSHKey.remove(user, "Laptop")
    assert UserSSHKey.list(user) == []
  end
end
