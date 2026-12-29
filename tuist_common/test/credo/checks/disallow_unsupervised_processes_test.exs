defmodule Credo.Checks.DisallowUnsupervisedProcessesTest do
  use Credo.Test.Case

  alias Credo.Checks.DisallowUnsupervisedProcesses

  test "reports Task.start and every form of spawn" do
    """
    defmodule Example do
      def run(fun) do
        Task.start(fun)
        spawn(fun)
        Kernel.spawn(fun)
        Process.spawn(fun, [])
      end
    end
    """
    |> to_source_file()
    |> run_check(DisallowUnsupervisedProcesses)
    |> assert_issues(fn issues -> assert length(issues) == 4 end)
  end

  test "allows supervised, linked and monitored processes, and functions named spawn" do
    """
    defmodule Example do
      def spawn(conn, params), do: Runners.spawn(conn, params)

      def run(fun) do
        Task.Supervisor.start_child(Example.Tasks, fun)
        Task.start_link(fun)
        Task.async(fun)
        spawn_link(fun)
        spawn_monitor(fun)
      end
    end
    """
    |> to_source_file()
    |> run_check(DisallowUnsupervisedProcesses)
    |> refute_issues()
  end
end
