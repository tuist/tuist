defmodule Tuist.Sandboxes.RepositorySetups do
  @moduledoc """
  A repository's sandbox setup, committed to it: the `[sandbox.macos]` table
  of the `tuist.toml` at its root, on its default branch.

  ```toml
  [sandbox.macos]
  prebuild = "scripts/sandbox-prebuild"
  boot = "scripts/sandbox-boot"
  ```

  Both are paths of executables in the repository, relative to its root.
  `prebuild` prepares the repository's ready Mac: the snapshot builds of
  `Tuist.Sandboxes.ClaudeCodeSnapshots` clone the default branch to
  `$HOME/work/<name>`, run it there with `TUIST_SANDBOX_SNAPSHOT=1` and save
  the disks, so the Macs created for the repository through the sandbox API
  (`create_sandbox` with `repository`, the Tuist Mac plugin,
  `tuist sandbox create --repository`) boot with the build products in
  place. A Mac that finds no snapshot runs it itself
  (`Tuist.Sandboxes.RepositoryBoot`). `boot` runs on each Mac, as the
  person using it, before its first command after every cold boot.

  The server reads the file through the account's GitHub installation and
  keeps what `prebuild` names as an agent environment of kind
  `:repository_setup` (`sync/2`), whose `macos_setup_script` is the command
  that runs it: the snapshots, their builds, their history and their refresh
  are keyed to that row as they are to a Linux Claude Code environment's
  `macos_setup_script`, which it replaces for its repository. Nothing that
  runs Claude Code or Managed Agents reads it.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.GitHub.App
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.VCS

  @config_path "tuist.toml"
  @script_path ~r"\A[A-Za-z0-9_.][A-Za-z0-9_./-]*\z"
  @config_ttl to_timeout(minute: 1)

  @doc """
  The account's repositories with a committed `prebuild`, as the server
  last read them: each with `repository`, `prebuild` (its path) and
  `commit_sha`, the default branch commit of its newest ready snapshot, or
  nil before one is saved.
  """
  def list(%Account{id: account_id}) do
    from(e in AgentEnvironment,
      as: :setup,
      where: e.account_id == ^account_id and e.kind == :repository_setup,
      left_lateral_join:
        s in subquery(
          from(s in DiskSnapshot,
            where: s.agent_environment_id == parent_as(:setup).id and s.state == :ready,
            order_by: [desc: s.inserted_at],
            limit: 1,
            select: %{commit_sha: s.commit_sha}
          )
        ),
      on: true,
      order_by: [asc: e.repository],
      select: {e, s.commit_sha}
    )
    |> Repo.all()
    |> Enum.map(fn {setup, commit_sha} ->
      %{repository: setup.repository, prebuild: prebuild_path(setup), commit_sha: commit_sha}
    end)
  end

  def get(%Account{id: account_id}, repository) when is_binary(repository) do
    case Repo.one(
           from(e in AgentEnvironment,
             where: e.account_id == ^account_id and e.kind == :repository_setup,
             where: fragment("lower(?)", e.repository) == ^String.downcase(repository)
           )
         ) do
      nil -> {:error, :not_found}
      setup -> {:ok, setup}
    end
  end

  @doc """
  The `[sandbox.macos]` setup of `repository` (its connected `owner/name`)
  on its default branch: `{:ok, %{prebuild: path | nil, boot: path | nil}}`,
  `{:ok, nil}` when its `tuist.toml` has none, or `{:error, reason}` when
  GitHub could not be read or the table is malformed. Cached for a minute.
  """
  def config(%Account{id: account_id}, repository) do
    KeyValueStore.get_or_update(
      [__MODULE__, :config, account_id, repository],
      [ttl: @config_ttl, cache_errors: false],
      fn ->
        read_config(account_id, repository)
      end
    )
  end

  defp read_config(account_id, repository) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         {:ok, %{token: token}} <- App.get_installation_token(installation) do
      case GitHubClient.get_repository_content(%{repository_full_handle: repository, token: token},
             path: @config_path,
             reference: "HEAD"
           ) do
        {:ok, %{content: content}} when is_binary(content) -> parse(content)
        {:ok, _directory} -> {:ok, nil}
        {:error, :not_found} -> {:ok, nil}
        {:error, _reason} -> {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc false
  def parse(content) do
    case Toml.decode(content) do
      {:ok, %{"sandbox" => %{"macos" => %{} = macos}}} ->
        with {:ok, prebuild} <- script_path(macos["prebuild"]),
             {:ok, boot} <- script_path(macos["boot"]) do
          if prebuild || boot, do: {:ok, %{prebuild: prebuild, boot: boot}}, else: {:ok, nil}
        end

      {:ok, _config} ->
        {:ok, nil}

      {:error, _reason} ->
        {:error, :invalid_repository_config}
    end
  end

  defp script_path(nil), do: {:ok, nil}

  defp script_path(path) when is_binary(path) do
    path = String.trim_leading(path, "./")

    if Regex.match?(@script_path, path) and ".." not in Path.split(path),
      do: {:ok, path},
      else: {:error, :invalid_repository_config}
  end

  defp script_path(_path), do: {:error, :invalid_repository_config}

  @doc """
  The command a snapshot build runs for `prebuild`, from the clone's root.
  """
  def prebuild_command(path), do: "export TUIST_SANDBOX_SNAPSHOT=1\nexec ./#{path}\n"

  @doc """
  Brings the `:repository_setup` row of `repository` in line with `config`
  (from `config/2`): created or updated when it names a `prebuild`, deleted
  with its snapshots when it does not. A changed `prebuild` makes the
  snapshots of the old one unused: the next Mac of each Xcode has its own
  built. Answers the row, or nil.
  """
  def sync(%Account{} = account, repository, config) do
    existing =
      case get(account, repository) do
        {:ok, setup} -> setup
        {:error, :not_found} -> nil
      end

    case {config, existing} do
      {%{prebuild: path}, _existing} when is_binary(path) ->
        put(account, repository, existing, prebuild_command(path))

      {_none, nil} ->
        nil

      {_none, existing} ->
        delete(existing)
        nil
    end
  end

  defp put(_account, _repository, %AgentEnvironment{macos_setup_script: script} = existing, script), do: existing

  defp put(account, repository, existing, script) do
    (existing || %AgentEnvironment{account_id: account.id})
    |> AgentEnvironment.repository_setup_changeset(%{
      account_id: account.id,
      repository: repository,
      macos_setup_script: script
    })
    |> Repo.insert_or_update()
    |> case do
      {:ok, setup} -> setup
      {:error, _changeset} -> existing
    end
  end

  @doc """
  Deletes the setup row, its builders and its snapshots.
  """
  def delete(%AgentEnvironment{kind: :repository_setup, id: id} = setup) do
    from(s in DiskSnapshot, where: s.agent_environment_id == ^id)
    |> Repo.all()
    |> Enum.each(&DiskSnapshots.delete/1)

    Sandboxes.delete_agent_environment(setup)
  end

  @doc """
  The `prebuild` path a setup row runs, read back from its command.
  """
  def prebuild_path(%AgentEnvironment{macos_setup_script: script}) when is_binary(script) do
    case Regex.run(~r"^exec \./(.+)$"m, script) do
      [_, path] -> path
      _ -> nil
    end
  end

  def prebuild_path(_setup), do: nil
end
