defmodule LuftServer.HomeConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias LuftServer.Home
  alias LuftServer.Home.State
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Tuist.Scope

  test "independent database connections coalesce simultaneous first visits into one job" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    account = 6_000_000_000 + System.unique_integer([:positive])

    {:ok, _, session} =
      Sessions.create(%{
        claims: %{"sub" => "1"},
        tokens: %{"access_token" => "unused", "refresh_token" => "unused", "expires_in" => 3600}
      })

    scope = %Scope{
      user_id: 1,
      account_id: account,
      organization_id: 10,
      people: [],
      can_create_threads: true
    }

    parent = self()
    :ok = Sandbox.checkin(Repo)

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete_all(from s in State, where: s.account_id == ^account)

      Repo.delete_all(
        from j in Oban.Job, where: fragment("?->>'account_id' = ?", j.args, ^to_string(account))
      )

      Repo.delete!(session)
      Sandbox.checkin(Repo)
    end)

    tasks =
      for _ <- 1..4 do
        Task.async(fn ->
          :ok = Sandbox.checkout(Repo, sandbox: false)
          send(parent, {:ready, self()})

          try do
            receive do
              :go -> Home.fetch(scope, session, "team", true)
            after
              5000 -> raise "race did not start"
            end
          after
            Sandbox.checkin(Repo)
          end
        end)
      end

    ready =
      for _ <- tasks do
        receive do
          {:ready, pid} -> pid
        after
          5000 -> flunk("database worker did not become ready")
        end
      end

    Enum.each(ready, &send(&1, :go))

    assert Enum.all?(
             Enum.map(tasks, &Task.await(&1, 15_000)),
             &match?({:ok, %{status: "refreshing"}}, &1)
           )

    :ok = Sandbox.checkout(Repo, sandbox: false)
    assert Repo.aggregate(from(s in State, where: s.account_id == ^account), :count) == 1

    assert Repo.aggregate(
             from(j in Oban.Job,
               where: fragment("?->>'account_id' = ?", j.args, ^to_string(account))
             ),
             :count
           ) == 1

    Sandbox.checkin(Repo)
  end
end
