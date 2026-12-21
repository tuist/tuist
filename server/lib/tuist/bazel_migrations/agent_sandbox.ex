defmodule Tuist.BazelMigrations.AgentSandbox do
  @moduledoc """
  The `Condukt.Sandbox` the migration agent's tools run in: every file read,
  write and command goes to the run's agent workspace through its executor
  (`Tuist.BazelMigrations.Executor`), so the repository stays in the
  executor while the model is called from the server with the user's key,
  which never enters the workspace.
  """
  @behaviour Condukt.Sandbox

  @impl true
  def init(opts), do: {:ok, %{executor: Keyword.fetch!(opts, :executor), workspace: Keyword.fetch!(opts, :workspace)}}

  @impl true
  def shutdown(_state), do: :ok

  @impl true
  def cwd(%{workspace: workspace}), do: workspace.repo

  @impl true
  def read_file(%{executor: executor, workspace: workspace}, path),
    do: executor.read_file(workspace, resolve(workspace, path))

  @impl true
  def write_file(%{executor: executor, workspace: workspace}, path, content),
    do: executor.write_file(workspace, resolve(workspace, path), content)

  @impl true
  def edit_file(state, path, old_text, new_text) do
    with {:ok, content} <- read_file(state, path) do
      case length(:binary.matches(content, old_text)) do
        1 ->
          new_content = String.replace(content, old_text, new_text, global: false)
          with :ok <- write_file(state, path, new_content), do: {:ok, %{occurrences: 1, content: new_content}}

        n ->
          {:ok, %{occurrences: n, content: content}}
      end
    end
  end

  # Each call gets its own command id, so the production executor never
  # reattaches a later identical command to an earlier one.
  @impl true
  def exec(%{executor: executor, workspace: workspace}, command, opts) do
    {:ok, lines} = Agent.start_link(fn -> [] end)

    try do
      result =
        executor.run(workspace, ["bash", "-c", command],
          cd: resolve(workspace, Keyword.get(opts, :cwd) || workspace.repo),
          env: [{"SKILL_DIR", workspace.skill} | Keyword.get(opts, :env, [])],
          timeout_ms: Keyword.get(opts, :timeout, 120_000),
          id_salt: Ecto.UUID.generate(),
          on_line: fn line -> Agent.update(lines, &[line | &1]) end
        )

      case result do
        {:ok, exit_code} ->
          {:ok, %{output: lines |> Agent.get(& &1) |> Enum.reverse() |> Enum.join("\n"), exit_code: exit_code}}

        {:error, :timeout} ->
          {:error, :timeout}

        {:error, reason} ->
          {:error, reason}
      end
    after
      Agent.stop(lines)
    end
  end

  defp resolve(workspace, path), do: Path.expand(path, workspace.repo)
end
