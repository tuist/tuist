defmodule TuistTestSupport.Cases.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use TuistTestSupport.Cases.DataCase, async: true`, although
  this option is not recommended for other databases.
  """
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      use Oban.Testing, repo: Tuist.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Tuist.Ecto.Utils, only: [errors_on: 1]
      import TuistTestSupport.Cases.DataCase
      import TuistTestSupport.Utilities

      alias Tuist.Repo
    end
  end

  setup tags do
    TuistTestSupport.Cases.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    Mimic.stub(Tuist.Tasks, :run_async, fn fun -> fun.() end)
    # Object storage has no bucket in tests; code that stages objects and
    # reads them back (`Tuist.GitHistory.FileChanges`) gets one in memory.
    TuistTestSupport.ObjectStorage.stub()

    shared? = not tags[:async]
    repo_pid = Sandbox.start_owner!(Tuist.Repo, shared: shared?)

    clickhouse_pid =
      try do
        Sandbox.start_owner!(Tuist.IngestRepo, shared: shared?)
      catch
        kind, reason ->
          Sandbox.stop_owner(repo_pid)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    on_exit(fn ->
      Sandbox.stop_owner(clickhouse_pid)
      Sandbox.stop_owner(repo_pid)
    end)
  end
end
