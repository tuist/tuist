defmodule Tuist.VCS.GitHubAppRotationConcurrencyTest do
  use ExUnit.Case, async: false
  use Mimic

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.GitHub.App
  alias Tuist.Repo
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures

  test "a competing emergency retry recovers the committed target after its sender dies" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountsFixtures.user_fixture()

    installation =
      VCSFixtures.github_app_installation_fixture(
        account: user,
        client_url: "https://github.example.com",
        app_id: "555",
        private_key: "pem",
        webhook_secret: "old"
      )

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete!(user.account)
      Repo.delete!(user)
      Sandbox.checkin(Repo)
    end)

    owner = self()

    stub(App, :update_webhook_secret, fn _, _, secret ->
      send(owner, {:sending, self(), secret})

      receive do
        :confirm -> :ok
      after
        10_000 -> {:error, :timeout}
      end
    end)

    first = database_task(owner, fn -> VCS.rotate_github_app_webhook_secret(installation) end)

    try do
      assert_receive {:sending, first_pid, target}, 5_000
      assert first_pid == first.pid
      stored = Repo.reload!(installation)
      assert stored.webhook_secret == target
      assert stored.webhook_secret_rotation_pending

      second =
        database_task(owner, fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(owner, {:competing, pid})
          VCS.rotate_github_app_webhook_secret(installation, revoke_previous: true)
        end)

      try do
        assert_receive {:competing, pid}, 5_000
        assert wait_for_lock(pid, 500)
        Task.shutdown(first, :brutal_kill)
        assert_receive {:sending, second_pid, ^target}, 5_000
        assert second_pid == second.pid
        assert GitHubAppInstallation.accepted_webhook_secrets(Repo.reload!(installation)) == [target]
        send(second.pid, :confirm)
        assert {:ok, recovered} = Task.await(second, 5_000)
        refute recovered.webhook_secret_rotation_pending
      after
        Task.shutdown(second, :brutal_kill)
      end
    after
      Task.shutdown(first, :brutal_kill)
    end
  end

  defp database_task(owner, function) do
    Task.async(fn ->
      Mimic.allow(App, owner, self())
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        function.()
      after
        Sandbox.checkin(Repo)
      end
    end)
  end

  defp wait_for_lock(_pid, 0), do: false

  defp wait_for_lock(pid, attempts) do
    case Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [pid]).rows do
      [["Lock"]] ->
        true

      _ ->
        Process.sleep(10)
        wait_for_lock(pid, attempts - 1)
    end
  end
end
