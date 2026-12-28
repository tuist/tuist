Code.require_file("../../../../priv/repo/migrations/20261231274000_create_secret_vaults.exs", __DIR__)

defmodule Tuist.Repo.Migrations.CreateSecretVaultsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import ExUnit.CaptureLog

  alias Tuist.Repo
  alias Tuist.Repo.Migrations.CreateSecretVaults
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "existing secrets keep reaching an administrator's builds, and an unreadable or refused one is skipped" do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    without = AccountsFixtures.account_fixture()
    now = DateTime.utc_now(:second)

    row = fn name, value ->
      %{id: Ecto.UUID.bingenerate(), account_id: account.id, name: name, value: value, inserted_at: now, updated_at: now}
    end

    Repo.insert_all("runner_secrets", [
      row.("NPM_TOKEN", Tuist.Vault.encrypt!("first")),
      row.("KEY", Tuist.Vault.encrypt!("second\nline")),
      row.("LOST", "not a ciphertext the vault can read"),
      row.("Bash_Env", Tuist.Vault.encrypt!("planted"))
    ])

    log = capture_log(fn -> CreateSecretVaults.move_runner_secrets(Repo) end)

    assert log =~ "can't be decrypted and was not copied"
    assert log =~ "was not copied, because Bash_Env can change what a build runs"
    refute log =~ "first"
    refute log =~ "planted"
    assert [%{name: "default", connections: [%{everywhere: true}]}] = Secrets.list_vaults(account)
    assert Secrets.list_vaults(without) == []

    build = %RemoteBuild{
      account_id: account.id,
      project_id: project.id,
      created_by_user_id: admin.id,
      receives_secrets: true
    }

    job = %{workflow_job_id: System.unique_integer([:positive]), repository: "acme/app", commit_sha: "abc123"}
    assert Secrets.deliver(build, job) == {:ok, %{"NPM_TOKEN" => "first", "KEY" => "second\nline"}, false}
  end
end
