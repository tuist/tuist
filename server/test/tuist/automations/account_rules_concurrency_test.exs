defmodule Tuist.Automations.AccountRulesConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  test "an insert racing an uncommitted all-project rule sees it exactly once after the lock releases" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountsFixtures.user_fixture()

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from p in Projects.Project, where: p.account_id == ^user.account.id)
        Repo.delete!(user.account)
        Repo.delete!(user)
      end)
    end)

    parent = self()

    insert =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:ready, pid})
          assert_receive :insert, 5000
          Projects.create_project!(%{account: user.account, name: "concurrent"})
        end)
      end)

    try do
      assert_receive {:ready, pid}, 5000
      attrs = nil |> Automations.default_alert_attrs() |> Map.delete(:project_id) |> Map.put(:name, "Shared")

      {:ok, rule} =
        Repo.transaction(fn ->
          {:ok, rule} = AccountRules.create(user.account.id, :all, attrs)
          send(insert.pid, :insert)

          assert Enum.any?(1..500, fn _ ->
                   %{rows: [[blocked]]} = Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid])
                   if not blocked, do: Process.sleep(10)
                   blocked
                 end)

          rule
        end)

      project = Task.await(insert, 5000)
      assert [%{alerts: [alert]}] = AccountRules.list(user.account.id)
      assert alert.project_id == project.id
      assert alert.account_rule_id == rule.id
    after
      Task.shutdown(insert, :brutal_kill)
    end
  end
end
