defmodule Tuist.BazelMigrations.Executor.Sandbox do
  @moduledoc """
  Production executor: two Tuist Linux sandboxes per migration, owned by the
  migration's account, one for the agent and one for validation. The agent's
  sandbox takes the migration's id and the validation sandbox an id derived
  from it, and each command an id derived from its sandbox and argv, so a
  worker resumed after a deploy finds the same sandboxes and reattaches to a
  command still running instead of starting it again.

  Each checkout uses a contents-read token of Zero to Bazel's own GitHub App
  (`Tuist.BazelMigrations.GitHubApp`), scoped to the one repository and
  passed to that one command only. No write credential ever enters a
  sandbox.

  The sandboxes record their run (`bazel_migration_id`), which keeps every
  account member, administrators included, from listing them or reaching
  inside them (`Tuist.Sandboxes.creator_access?/2`): the agent's holds the
  requester's ChatGPT token and the validation's their cache credential.

  Not yet exercised end to end: it assumes the sandbox image provides git,
  CMake, Python 3 and Bazelisk.
  """
  @behaviour Tuist.BazelMigrations.Executor

  alias Tuist.Accounts
  alias Tuist.BazelMigrations.Executor
  alias Tuist.BazelMigrations.GitHubApp
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.VCS.RepositoryBroker

  require Logger

  @root "/var/tmp/tuist-bazel"

  # The user's own GitHub permission comes from the main Tuist app; code
  # access comes from Zero to Bazel's app, which must be installed on the
  # repository.
  @impl true
  def authorize(account, user, repository, level) do
    case RepositoryBroker.authorize(account, user, repository, level) do
      {:ok, _} ->
        if level == :write or GitHubApp.installed?(repository), do: :ok, else: {:error, :app_not_installed}

      {:error, :repository_not_authorized} ->
        {:error, :repository_not_authorized}

      {:error, _} ->
        {:error, :repository_access_denied}
    end
  end

  @impl true
  def prepare(migration, role, opts) do
    {:ok, account} = Accounts.get_account_by_id(migration.account_id)

    with {:ok, sandbox} <- sandbox(account, migration, role) do
      workspace = %{sandbox: sandbox, repo: "#{@root}/repo", work: "#{@root}/work", skill: "#{@root}/skill"}

      with :ok <- checkout(migration, workspace, opts),
           :ok <- write_file(workspace, "#{workspace.work}/pipeline.py", File.read!(Executor.pipeline_source())),
           {:ok, %{exit_code: 0, stdout: sha}} <-
             Sandboxes.exec(sandbox, ["git", "-C", workspace.repo, "rev-parse", "HEAD"]) do
        {:ok, workspace, String.trim(sha)}
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :checkout_failed}
      end
    end
  end

  defp sandbox_id(migration, :agent), do: migration.id

  defp sandbox_id(migration, :validation) do
    <<raw::binary-size(16), _::binary>> = :crypto.hash(:sha256, ["validation:", migration.id])
    {:ok, id} = Ecto.UUID.load(raw)
    id
  end

  defp sandbox(account, migration, role) do
    id = sandbox_id(migration, role)

    case Sandboxes.get_sandbox_by_id(id) do
      nil ->
        # The sandbox row says which run it serves; this line says whose.
        Logger.info(
          "bazel migrations: #{role} sandbox #{id} of account #{account.id} for migration #{migration.id} requested by user #{migration.user_id}"
        )

        Sandboxes.create_sandbox(account, %{platform: :linux},
          id: id,
          bazel_migration_id: migration.id,
          capacity_wait_ms: to_timeout(minute: 5)
        )

      sandbox ->
        {:ok, sandbox}
    end
  end

  defp checkout(migration, workspace, opts) do
    with {:ok, git_env} <- GitHubApp.git_env(migration.repository) do
      script = """
      set -e
      mkdir -p #{workspace.work}
      if [ ! -f #{workspace.skill}/SKILL.md ]; then
        git clone -q #{Executor.skill_repository()} #{workspace.skill}
        git -C #{workspace.skill} checkout -q #{Executor.skill_commit()}
      fi
      if [ ! -d #{workspace.repo}/.git ]; then
        git clone -q "https://github.com/$REPOSITORY.git" #{workspace.repo}
        git -C #{workspace.repo} checkout -q "$REF"
      fi
      """

      env =
        Map.merge(git_env, %{"REPOSITORY" => migration.repository, "REF" => migration.base_sha || migration.base_branch})

      # The checkout doesn't exist yet, so it can't be the working directory.
      case run(workspace, ["sh", "-c", script], env: env, id_salt: migration.id, cd: "/", deadline: opts[:deadline]) do
        {:ok, 0} -> :ok
        {:error, :still_running} -> {:error, :still_running}
        _ -> {:error, :checkout_failed}
      end
    end
  end

  @impl true
  def write_file(workspace, path, content) do
    case Commands.start(workspace.sandbox, %{
           command: "sh",
           args: ["-c", ~s|mkdir -p "$(dirname "$1")" && cat > "$1"|, "_", path],
           stdin: true
         }) do
      {:ok, %{id: id}} ->
        with {:ok, _} <- Commands.write_stdin(workspace.sandbox, id, content, true),
             {:ok, %{exit_code: 0}} <- Commands.wait(workspace.sandbox, id, 30) do
          :ok
        else
          _ -> {:error, :write_failed}
        end

      _ ->
        {:error, :write_failed}
    end
  end

  @impl true
  def run(workspace, argv, opts) do
    on_line = Keyword.get(opts, :on_line, fn _ -> :ok end)
    [command | args] = argv

    params = %{
      id: command_id(workspace, argv, Keyword.get(opts, :id_salt, "")),
      command: command,
      args: args,
      env: Map.new(Keyword.get(opts, :env, [])),
      cwd: Keyword.get(opts, :cd, workspace.repo),
      timeout_ms: Keyword.get(opts, :timeout_ms, to_timeout(hour: 1))
    }

    with {:ok, %{id: id}} <- Commands.start(workspace.sandbox, params) do
      follow(workspace.sandbox, id, 0, "", on_line, Keyword.get(opts, :deadline))
    end
  end

  # The same migration and argv always get the same command id, which
  # `Commands.start/2` answers with the command already started. Output is
  # read again from the start, so the worker replays its ZTB lines, which
  # are idempotent step states.
  defp command_id(workspace, argv, salt) do
    <<raw::binary-size(16), _::binary>> = :crypto.hash(:sha256, [workspace.sandbox.id, salt | argv])
    {:ok, id} = Ecto.UUID.load(raw)
    id
  end

  defp follow(sandbox, id, offset, buffer, on_line, deadline) do
    if deadline && System.monotonic_time(:millisecond) >= deadline do
      {:error, :still_running}
    else
      read(sandbox, id, offset, buffer, on_line, deadline)
    end
  end

  defp read(sandbox, id, offset, buffer, on_line, deadline) do
    case Commands.read(sandbox, id, stdout_offset: offset, wait_seconds: 30) do
      {:ok, read} ->
        [rest | lines] = (buffer <> read.stdout) |> String.split("\n") |> Enum.reverse()
        lines |> Enum.reverse() |> Enum.each(on_line)

        if read.complete do
          if rest != "", do: on_line.(rest)
          {:ok, read.exit_code || 1}
        else
          follow(sandbox, id, read.stdout_offset, rest, on_line, deadline)
        end

      error ->
        error
    end
  end

  @impl true
  def read_file(workspace, path) do
    case Sandboxes.exec(workspace.sandbox, ["cat", Path.expand(path, workspace.repo)]) do
      {:ok, %{exit_code: 0, stdout: content}} -> {:ok, content}
      _ -> {:error, :not_found}
    end
  end

  @impl true
  def cleanup(migration) do
    Enum.each([:agent, :validation], &release(migration, &1))
  end

  # A delete that fails leaves the row `error`, which the 14-day retention
  # removes; the log is what says a run's credentials outlived it.
  @impl true
  def release(migration, role) do
    with %{} = sandbox <- Sandboxes.get_sandbox_by_id(sandbox_id(migration, role)),
         {:error, reason} <- Sandboxes.delete(sandbox) do
      Logger.warning("bazel migrations: couldn't delete #{role} sandbox #{sandbox.id}: #{inspect(reason)}")
    end

    :ok
  end
end
