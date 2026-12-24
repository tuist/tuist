defmodule Tuist.BazelMigrations.Executor.Local do
  @moduledoc """
  Development executor: runs a migration's two workspaces in directories on
  this machine (`<TUIST_BAZEL_MIGRATIONS_LOCAL_ROOT>/<id>/{agent,validation}`,
  the root defaulting to `/tmp/tuist-bazel-migrations`).
  It is not isolated and must never be configured outside development; the
  account's repositories are cloned anonymously, so only public ones work.
  A worker stopped mid-command leaves that command running here, and `run/3`
  ignores `:deadline`: only the production executor reattaches.
  """
  @behaviour Tuist.BazelMigrations.Executor

  alias Tuist.BazelMigrations.Executor

  @impl true
  def authorize(_account, _user, repository, _level) do
    if Regex.match?(~r/\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/, repository), do: :ok, else: {:error, :invalid_repository}
  end

  @impl true
  def prepare(migration, role, _opts) do
    root = Path.join([root(), migration.id, Atom.to_string(role)])
    workspace = %{repo: Path.join(root, "repo"), work: Path.join(root, "work"), skill: Path.join(root, "skill")}
    File.mkdir_p!(workspace.work)

    with :ok <- ensure_skill(workspace.skill),
         :ok <- ensure_checkout(workspace.repo, migration),
         {sha, 0} <- System.cmd("git", ["rev-parse", "HEAD"], cd: workspace.repo) do
      File.cp!(Executor.pipeline_source(), Path.join(workspace.work, "pipeline.py"))
      {:ok, workspace, String.trim(sha)}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :checkout_failed}
    end
  end

  defp ensure_skill(dir) do
    if File.exists?(Path.join(dir, "SKILL.md")) do
      :ok
    else
      with {_, 0} <- MuonTrap.cmd("git", ["clone", "-q", Executor.skill_repository(), dir], stderr_to_stdout: true),
           {_, 0} <- MuonTrap.cmd("git", ["checkout", "-q", Executor.skill_commit()], cd: dir, stderr_to_stdout: true) do
        :ok
      else
        _ -> {:error, :skill_unavailable}
      end
    end
  end

  defp ensure_checkout(dir, migration) do
    if File.exists?(Path.join(dir, ".git")) do
      :ok
    else
      # `TUIST_BAZEL_MIGRATIONS_MIRRORS/<name>` stands in for GitHub: its
      # checked-out commit is the branch's head.
      mirror =
        Path.join(
          System.get_env("TUIST_BAZEL_MIGRATIONS_MIRRORS", "/nonexistent"),
          migration.repository |> Path.basename() |> String.downcase()
        )

      {url, ref} =
        if File.dir?(mirror),
          do: {mirror, migration.base_sha || mirror_head(mirror)},
          else: {"https://github.com/#{migration.repository}.git", migration.base_sha || migration.base_branch}

      with {_, 0} <- MuonTrap.cmd("git", ["clone", "-q", url, dir], stderr_to_stdout: true),
           {_, 0} <- MuonTrap.cmd("git", ["checkout", "-q", ref], cd: dir, stderr_to_stdout: true) do
        :ok
      else
        _ -> {:error, :checkout_failed}
      end
    end
  end

  @impl true
  def run(workspace, [command | args], opts) do
    on_line = Keyword.get(opts, :on_line, fn _ -> :ok end)
    env = opts |> Keyword.get(:env, []) |> Enum.map(fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    port =
      Port.open({:spawn_executable, System.find_executable(command)}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        {:line, 16_384},
        args: args,
        cd: Keyword.get(opts, :cd, workspace.repo),
        env: env
      ])

    collect(port, on_line, "", System.monotonic_time(:millisecond) + Keyword.get(opts, :timeout_ms, to_timeout(hour: 1)))
  end

  defp collect(port, on_line, partial, deadline) do
    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        collect(port, on_line, partial <> chunk, deadline)

      {^port, {:data, {:eol, line}}} ->
        on_line.(partial <> line)
        collect(port, on_line, "", deadline)

      {^port, {:exit_status, status}} ->
        {:ok, status}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        Port.close(port)
        {:error, :timeout}
    end
  end

  @impl true
  def read_file(workspace, path) do
    File.read(Path.expand(path, workspace.repo))
  end

  @impl true
  def write_file(_workspace, path, content) do
    File.mkdir_p!(Path.dirname(path))
    File.write(path, content)
  end

  @impl true
  def cleanup(migration), do: remove(Path.join(root(), migration.id))

  @impl true
  def release(migration, role), do: remove(Path.join([root(), migration.id, Atom.to_string(role)]))

  defp remove(root) do
    MuonTrap.cmd("chmod", ["-R", "u+w", root])
    File.rm_rf(root)
    :ok
  end

  defp mirror_head(mirror) do
    {sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: mirror)
    String.trim(sha)
  end

  defp root, do: System.get_env("TUIST_BAZEL_MIGRATIONS_LOCAL_ROOT", "/tmp/tuist-bazel-migrations")
end
