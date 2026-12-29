defmodule Tuist.ImagesConcurrencyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Images
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountsFixtures.user_fixture()

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        Repo.delete!(user.account)
        Repo.delete!(user)
      after
        Sandbox.checkin(Repo)
      end
    end)

    %{account: user.account}
  end

  test "independent database sessions cannot register past the account cap", %{account: account} do
    source = "docker.io/library/ubuntu@sha256:#{String.duplicate("a", 64)}"

    for index <- 1..19 do
      assert {:ok, _} = Images.register(account, %{name: "image-#{index}", source: source})
    end

    parent = self()

    first =
      database_task(fn ->
        Repo.transaction(fn ->
          {:ok, image} = Images.register(account, %{name: "twentieth", source: source})
          send(parent, :twentieth_uncommitted)

          receive do
            :commit -> image
          after
            10_000 -> Repo.rollback(:commit_timeout)
          end
        end)
      end)

    try do
      assert_receive :twentieth_uncommitted, 5_000

      second =
        database_task(fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:competing_registration, pid})
          Images.register(account, %{name: "overflow", source: source})
        end)

      try do
        assert_receive {:competing_registration, pid}, 5_000
        assert wait_until_blocked(pid, 500)
        send(first.pid, :commit)
        assert {:ok, image} = Task.await(first, 5_000)
        assert image.name == "twentieth"
        assert {:error, changeset} = Task.await(second, 5_000)
        assert {"cannot exceed 20 images per account", _} = changeset.errors[:name]
        assert length(Images.list(account)) == 20
      after
        Task.shutdown(second, :brutal_kill)
      end
    after
      send(first.pid, :commit)
      Task.shutdown(first, :brutal_kill)
    end
  end

  defp database_task(function) do
    Task.async(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        function.()
      after
        Sandbox.checkin(Repo)
      end
    end)
  end

  defp wait_until_blocked(_pid, 0), do: false

  defp wait_until_blocked(pid, attempts) do
    case Repo.query!("SELECT cardinality(pg_blocking_pids($1)) > 0", [pid]) do
      %{rows: [[true]]} ->
        true

      %{rows: [[false]]} ->
        Process.sleep(10)
        wait_until_blocked(pid, attempts - 1)
    end
  end
end
