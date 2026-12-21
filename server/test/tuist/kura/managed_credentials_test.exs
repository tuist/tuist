defmodule Tuist.Kura.ManagedCredentialsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Kura.ManagedCredentials
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(Environment, :kura_control_plane_configured?, fn -> true end)
    stub(Environment, :kura_control_plane_client_secret, fn -> "fleet-secret" end)
    :ok
  end

  # The kura-controller's managed_credential_test.go asserts the same vector,
  # computed independently with Python's hmac module.
  test "derives the credential the kura-controller hands the pod" do
    assert ManagedCredentials.client_id("acme") == "managed_acme"
    assert ManagedCredentials.secret("acme") == "iYcWrdsCz-L-ocTis0UtmEKhz5obfBMgGNRAbskcHyA"
  end

  test "verifies a credential as its own tenant's account only" do
    account = AccountsFixtures.organization_fixture(name: "acme").account
    AccountsFixtures.organization_fixture(name: "victim")

    assert {:ok, %{id: id}} = ManagedCredentials.verify("managed_acme", ManagedCredentials.secret("acme"))
    assert id == account.id
    assert ManagedCredentials.verify("managed_victim", ManagedCredentials.secret("acme")) == :error
    assert ManagedCredentials.verify("managed_unknown", ManagedCredentials.secret("unknown")) == :error

    stub(Environment, :kura_control_plane_configured?, fn -> false end)
    assert ManagedCredentials.verify("managed_acme", ManagedCredentials.secret("acme")) == :error
  end
end
