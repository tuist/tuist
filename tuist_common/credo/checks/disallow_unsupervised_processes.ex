defmodule Credo.Checks.DisallowUnsupervisedProcesses do
  @moduledoc """
  Ensure that work runs under a supervisor instead of `Task.start` or `spawn`.
  """

  use Credo.Check,
    category: :warning,
    explanations: [
      check: """
      `Task.start` and `spawn` start processes that no supervisor stops, so
      they outlive the application's shutdown and keep running after the
      services they call, such as Oban, have stopped. Start them under a
      `Task.Supervisor` placed in the supervision tree after what they use.

      A process that monitors its caller and stops with it, such as a
      heartbeat, may disable this check on that line with the reason.

      Examples:

          # Disallowed
          Task.start(fn -> deliver(message) end)
          spawn(fn -> deliver(message) end)

          # Preferred
          Task.Supervisor.start_child(MyApp.Tasks, fn -> deliver(message) end)
      """
    ]

  @spawns [:spawn]

  def run(source_file, params \\ []) do
    issue_meta = IssueMeta.for(source_file, params)

    Credo.Code.prewalk(source_file, &traverse(&1, &2, issue_meta))
  end

  # A function named `spawn` is a definition, not a call.
  defp traverse({op, meta, [_head | body]}, issues, _issue_meta) when op in [:def, :defp] do
    {{op, meta, [nil | body]}, issues}
  end

  defp traverse(
         {{:., _, [{:__aliases__, meta, [:Task]}, :start]}, _, _} = ast,
         issues,
         issue_meta
       ) do
    {ast, issues ++ [issue_for(meta, issue_meta, "Task.start")]}
  end

  defp traverse({{:., _, [{:__aliases__, meta, [module]}, fun]}, _, _} = ast, issues, issue_meta)
       when module in [:Kernel, :Process] and fun in @spawns do
    {ast, issues ++ [issue_for(meta, issue_meta, "#{module}.#{fun}")]}
  end

  defp traverse({fun, meta, args} = ast, issues, issue_meta)
       when fun in @spawns and is_list(args) do
    {ast, issues ++ [issue_for(meta, issue_meta, to_string(fun))]}
  end

  defp traverse(ast, issues, _issue_meta) do
    {ast, issues}
  end

  defp issue_for(meta, issue_meta, call) do
    format_issue(
      issue_meta,
      message: "Start `#{call}` work under a Task.Supervisor so a shutdown stops it.",
      trigger: call,
      line_no: meta[:line],
      column: meta[:column]
    )
  end
end
