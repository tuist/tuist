defmodule Tuist.Runners.GitLab.CredentialLifecycleTest do
  use ExUnit.Case, async: false

  import Mimic

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Repo
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.GitLab.Client
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :verify_on_exit!

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountsFixtures.user_fixture()

    {:ok, connection} = GitLab.save_connection(user.account.id, %{runner_token: "glrt-original"})

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        Repo.delete!(user.account)
        Repo.delete!(user)
      after
        Sandbox.checkin(Repo)
      end
    end)

    reject(&Req.request/1)
    %{account: user.account, connection: connection}
  end

  @tag timeout: 40_000
  test "persists a successful reset that takes longer than the default transaction deadline", %{connection: connection} do
    # Tests configure a 60s Repo default. Reproduce production's 15s default
    # without changing global configuration; preserve any explicit deadline.
    stub(Repo, :transaction, fn function ->
      Mimic.call_original(Repo, :transaction, [function, [timeout: 15_000]])
    end)

    stub(Repo, :transaction, fn function, opts ->
      Mimic.call_original(Repo, :transaction, [function, Keyword.put_new(opts, :timeout, 15_000)])
    end)

    expect(Client, :reset_runner_token, fn _ ->
      Process.sleep(16_000)
      {:ok, %{token: "glrt-successor", expires_at: nil}}
    end)

    assert {:ok, rotated} = GitLab.rotate_runner_token_if_due(connection)
    assert rotated.runner_token == "glrt-successor"
    assert GitLab.get_connection(connection.id).runner_token == "glrt-successor"
  end

  test "a credential save racing with rotation clears the previous token's timestamps", %{
    account: account,
    connection: connection
  } do
    parent = self()

    expect(Repo, :insert_or_update, fn changeset ->
      send(parent, :replacement_ready)

      receive do
        :save -> Mimic.call_original(Repo, :insert_or_update, [changeset])
      after
        10_000 -> flunk("replacement save was not released")
      end
    end)

    save =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        try do
          GitLab.save_connection(account.id, %{id: connection.id, runner_token: "glrt-replacement"})
        after
          Sandbox.checkin(Repo)
        end
      end)

    try do
      assert_receive :replacement_ready, 5_000

      expect(Client, :reset_runner_token, fn _ ->
        expiry = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(86_400)
        {:ok, %{token: "glrt-successor", expires_at: expiry}}
      end)

      assert {:ok, _} = GitLab.rotate_runner_token_if_due(connection)
      send(save.pid, :save)
      assert {:ok, _} = Task.await(save, 5_000)

      current = GitLab.get_connection(connection.id)
      assert current.runner_token == "glrt-replacement"
      assert is_nil(current.runner_token_rotated_at)
      assert is_nil(current.runner_token_expires_at)
      assert GitLab.runner_token_rotation_due?(current, DateTime.utc_now())
    after
      send(save.pid, :save)
      Task.shutdown(save, :brutal_kill)
    end
  end

  test "legacy inserts and updates cannot restore a customer API token", %{connection: connection} do
    %{rows: [[nil]]} =
      Repo.query!(
        "UPDATE runner_gitlab_connections SET api_token = $1 WHERE id = $2 RETURNING api_token",
        ["legacy-encrypted-credential", connection.id]
      )

    %{rows: [[nil]]} =
      Repo.query!(
        """
        INSERT INTO runner_gitlab_connections
          (account_id, url, runner_token, api_token, inserted_at, updated_at)
        SELECT account_id, 'https://legacy.example.com', runner_token, $1, now(), now()
        FROM runner_gitlab_connections WHERE id = $2
        RETURNING api_token
        """,
        ["legacy-encrypted-credential", connection.id]
      )

    assert GitLab.get_connection(connection.id).runner_token == "glrt-original"
  end
end
