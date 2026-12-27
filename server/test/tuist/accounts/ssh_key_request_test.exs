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

  test "a member adds the waiting key once without meeting organization MFA", %{user: user} do
    session = user |> Tuist.Accounts.generate_user_session_token() |> Tuist.Accounts.get_user_session()
    org = organization_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(user, org, role: :user)
    {:ok, _} = Tuist.Accounts.update_organization_mfa_requirement(org, Tuist.Time.utc_now())
    assert {:ok, code, request} = SSHKeyRequest.start(@line, "203.0.113.7")
    assert request.fingerprint == @fingerprint
    assert code =~ ~r/\A[B-DF-HJ-NP-TV-XZ]{8}\z/
    assert SSHKeyRequest.status(code, @line) == :pending

    # The code works however the member types it.
    assert {:ok, confirmation} =
             SSHKeyRequest.approve(String.downcase(SSHKeyRequest.format(code)), user, session, "MacBook")

    assert {:ok, key} =
             SSHKeyRequest.confirm(code, @line, String.downcase(SSHKeyRequest.format_confirmation(confirmation)))

    assert %{name: "MacBook", fingerprint: @fingerprint, auth_provider: nil, mfa_verified_at: nil} = key
    assert key.user_id == user.id

    assert SSHKeyRequest.status(code, @line) == :added
    assert SSHKeyRequest.get(code) == nil
    assert {:error, :not_found} = SSHKeyRequest.approve(code, user, session)
    assert {:error, :not_found} = SSHKeyRequest.confirm(code, @line, confirmation)
  end

  test "a pending approval from an older server does not copy its proof on confirmation", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    {:ok, confirmation} = SSHKeyRequest.approve(code, user, session)

    code
    |> SSHKeyRequest.get()
    |> Ecto.Changeset.change(auth_provider: "password", mfa_verified_at: session.mfa_verified_at)
    |> Tuist.Repo.update!()

    assert {:ok, key} = SSHKeyRequest.confirm(code, @line, confirmation)
    assert is_nil(key.mfa_verified_at)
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

  test "a sign-in revoked before the approval approves nothing", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    UserMFA.revoke_sessions(user)
    assert {:error, :reauthentication_required} = SSHKeyRequest.approve(code, user, session)
    assert SSHKeyRequest.status(code, @line) == :pending
  end

  test "a new request replaces the key's earlier code", %{user: user, session: session} do
    {:ok, first, _} = SSHKeyRequest.start(@line, nil)
    {:ok, second, _} = SSHKeyRequest.start(@line, nil)

    assert SSHKeyRequest.get(first) == nil
    assert {:ok, confirmation} = SSHKeyRequest.approve(second, user, session)
    assert {:ok, _} = SSHKeyRequest.confirm(second, @line, confirmation)
    assert {:error, :already_registered} = SSHKeyRequest.start(@line, nil)
    assert {:error, :invalid_public_key} = SSHKeyRequest.start("ssh-ed25519 nope", nil)
  end

  # Finding: an attacker runs `ssh tuist.run` with their own key and sends
  # the link to a victim. The victim's approval alone must not put the
  # attacker's key on the victim's profile: only the terminal that started the
  # request may complete it, with the confirmation code the victim's page shows.
  test "an approval alone does not add the key; the requesting terminal confirms it", %{user: victim, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, "198.51.100.66")

    assert {:ok, confirmation} = SSHKeyRequest.approve(code, victim, session, "MacBook")
    assert is_binary(confirmation)
    assert UserSSHKey.list(victim) == []
    assert SSHKeyRequest.status(code, @line) == :approved

    # The attacker's terminal polls but cannot guess the code the page shows.
    assert {:error, :invalid_confirmation} = SSHKeyRequest.confirm(code, @line, "BBBBBB")
    assert UserSSHKey.list(victim) == []

    # Another key cannot redeem the confirmation either.
    other_line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM14XR8MGVyLBy+ll7yUvkDrbwOx1KYD2DY1f9grkk+6"
    assert {:error, :not_found} = SSHKeyRequest.confirm(code, other_line, confirmation)

    assert {:ok, %{name: "MacBook", fingerprint: @fingerprint}} = SSHKeyRequest.confirm(code, @line, confirmation)
    assert SSHKeyRequest.status(code, @line) == :added
  end

  test "wrong confirmations end the request", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    {:ok, confirmation} = SSHKeyRequest.approve(code, user, session)
    wrong = if confirmation == "BBBBBB", do: "CCCCCC", else: "BBBBBB"

    for _ <- 1..(SSHKeyRequest.max_confirmation_attempts() - 1) do
      assert {:error, :invalid_confirmation} = SSHKeyRequest.confirm(code, @line, wrong)
    end

    # The last wrong code ends the request and says so.
    assert {:error, :not_found} = SSHKeyRequest.confirm(code, @line, wrong)
    assert {:error, :not_found} = SSHKeyRequest.confirm(code, @line, confirmation)
    assert SSHKeyRequest.status(code, @line) == :expired
    assert UserSSHKey.list(user) == []
  end

  test "approving again replaces the earlier confirmation code", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    {:ok, first} = SSHKeyRequest.approve(code, user, session)
    {:ok, second} = SSHKeyRequest.approve(code, user, session)
    # 20^6 codes: two approvals giving the same one is not worth a retry loop.
    refute second == first

    assert {:error, :invalid_confirmation} = SSHKeyRequest.confirm(code, @line, first)
    assert {:ok, _} = SSHKeyRequest.confirm(code, @line, second)
  end

  test "a name longer than a key's is refused before approving", %{user: user, session: session} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)

    assert {:error, :invalid_name} = SSHKeyRequest.approve(code, user, session, String.duplicate("a", 101))
    assert SSHKeyRequest.status(code, @line) == :pending
    assert {:ok, _} = SSHKeyRequest.approve(code, user, session, String.duplicate("a", 100))
  end

  test "a late approval leaves the terminal time to confirm", %{user: user} do
    {:ok, code, _} = SSHKeyRequest.start(@line, nil)
    now = Tuist.Time.utc_now()
    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, SSHKeyRequest.ttl_seconds() - 1) end)
    late = UserMFA.issue_session(user, %{auth_provider: "password"})
    {:ok, confirmation} = SSHKeyRequest.approve(code, user, late)

    stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, SSHKeyRequest.ttl_seconds() + 60) end)
    assert {:ok, _} = SSHKeyRequest.confirm(code, @line, confirmation)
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
