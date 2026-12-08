defmodule Tuist.Sandboxes.RepositorySetups do
  @moduledoc """
  A repository's sandbox setup, committed to it: the `[sandbox.macos]` table
  of the `tuist.toml` at its root, on its default branch.

  ```toml
  [sandbox.macos]
  prebuild = "scripts/sandbox-prebuild"
  boot = "scripts/sandbox-boot"
  xcode = "27.2"
  os = "macos-27"
  ```

  `prebuild` and `boot` are paths of executables in the repository, relative
  to its root.
  `prebuild` prepares the repository's ready Mac: the prebuilds (snapshot builds) of
  `Tuist.Sandboxes.ClaudeCodeSnapshots` clone the default branch to
  `$HOME/work/<name>`, run it there with `TUIST_SANDBOX_SNAPSHOT=1` and save
  the disks, so the Macs created for the repository through the sandbox API
  (`create_sandbox` with `repository`, the Tuist Mac plugin,
  `tuist sandbox create --repository`) boot with the build products in
  place. A Mac that finds no snapshot runs it itself
  (`Tuist.Sandboxes.RepositoryBoot`). `boot` runs on each Mac, as the
  person using it, before its first command after every cold boot.

  `xcode` and `os` pin the Xcode and the macOS release (the values a sandbox's
  `xcode_version` and `os_version` take) of the repository's Macs: a Mac
  created for the repository without naming an Xcode, a macOS or a template
  boots that pair, and so does a prebuild started without one
  (`ClaudeCodeSnapshots.mac_source/3`). Either can be left out: a missing
  `xcode` is the default Xcode, a missing `os` whichever release the Xcode's
  image runs. A pair the server does not serve refuses those creates and
  prebuilds with the served ones, rather than booting another toolchain.

  The file holds the scripts and the toolchain only. How often the snapshot is rebuilt on its
  own is an account decision, since every build is billed as macOS sandbox
  minutes: a project connected to the repository sets it in its settings
  (`rebuild_interval_hours/2`), off unless set, so a committed `prebuild`
  opts into its first build and nothing recurring.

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
  alias Tuist.Projects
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
  on its default branch: `{:ok, %{prebuild: path | nil, boot: path | nil,
  xcode: version | nil, os: release | nil}}` (a `[sandbox.linux]` one has no
  `xcode` or `os`), `{:ok, nil}` when its `tuist.toml` has none, or
  `{:error, reason}` when GitHub could not be read or the table is
  malformed. Cached for a minute.
  """
  def config(%Account{id: account_id}, repository, platform \\ :macos) do
    KeyValueStore.get_or_update(
      [__MODULE__, :config, account_id, repository, platform],
      [ttl: @config_ttl, cache_errors: false],
      fn ->
        read_config(account_id, repository, platform)
      end
    )
  end

  defp read_config(account_id, repository, platform) do
    case read_file(account_id, repository, @config_path, "HEAD") do
      {:ok, content} when is_binary(content) -> parse(content, platform)
      {:ok, nil} -> {:ok, nil}
      {:error, _reason} = error -> error
    end
  end

  # `path` at `reference` of the repository: `{:ok, content}`, `{:ok, nil}`
  # when it is missing or a directory, or `{:error, :unavailable}`.
  defp read_file(account_id, repository, path, reference) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         {:ok, %{token: token}} <- App.get_installation_token(installation) do
      case GitHubClient.get_repository_content(%{repository_full_handle: repository, token: token},
             path: path,
             reference: reference
           ) do
        {:ok, %{content: content}} when is_binary(content) -> {:ok, content}
        {:ok, _directory} -> {:ok, nil}
        {:error, :not_found} -> {:ok, nil}
        {:error, _reason} -> {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc """
  Whether the `prebuild` script at `path` differs between `commit_sha` (what
  a snapshot was built from) and the default branch's head. The snapshot's
  key hashes the path, not the script, so an edited script needs this to be
  rebuilt. Only the named file is compared, not what it calls. Unreadable
  GitHub answers false.
  """
  def prebuild_changed?(%Account{id: account_id}, repository, path, commit_sha)
      when is_binary(path) and is_binary(commit_sha) do
    with {:ok, built} <- read_file(account_id, repository, path, commit_sha),
         {:ok, head} <- read_file(account_id, repository, path, "HEAD") do
      built != head
    else
      _ -> false
    end
  end

  def prebuild_changed?(_account, _repository, _path, _commit_sha), do: false

  @doc """
  How often, in hours, the account's projects connected to `repository` ask
  for its snapshot to be rebuilt on its own: the shortest schedule any of
  them sets, or nil when none does.
  """
  def rebuild_interval_hours(%Account{id: account_id}, repository) when is_binary(repository) do
    account_id |> connected_projects(repository) |> shortest_interval()
  end

  defp connected_projects(account_id, repository) do
    repository
    |> Projects.projects_by_vcs_repository_full_handle(client_url: "https://github.com")
    |> Enum.filter(&(&1.account_id == account_id))
    |> Enum.sort_by(& &1.name)
  end

  defp shortest_interval(projects) do
    projects
    |> Enum.map(& &1.sandbox_prebuild_interval_hours)
    |> Enum.reject(&is_nil/1)
    |> Enum.min(fn -> nil end)
  end

  @doc false
  # The `[sandbox.<platform>]` table of `content`: `:macos` (the default) or
  # `:linux`. A malformed table on either platform makes the file invalid for
  # both, so a typo never silently drops one platform's setup.
  def parse(content, platform \\ :macos) when platform in [:macos, :linux] do
    with {:ok, sandbox} <- decode(content),
         {:ok, macos} <- scripts(sandbox["macos"]),
         {:ok, macos} <- toolchain(macos, sandbox["macos"]),
         {:ok, linux} <- scripts(sandbox["linux"]) do
      {:ok, if(platform == :linux, do: linux, else: macos)}
    end
  end

  @xcode_version ~r"\A[0-9]+(\.[0-9]+){0,2}(-[a-z0-9]+)?\z"
  @os_version ~r"\Amacos-[0-9]+\z"

  # The Xcode and macOS a `[sandbox.macos]` table pins. A table with only
  # them is a setup too: its Macs boot that pair.
  defp toolchain(scripts, %{} = table) do
    with {:ok, xcode} <- version(table["xcode"], @xcode_version),
         {:ok, os} <- version(table["os"], @os_version) do
      if scripts || xcode || os,
        do: {:ok, Map.merge(scripts || %{prebuild: nil, boot: nil}, %{xcode: xcode, os: os})},
        else: {:ok, nil}
    end
  end

  defp toolchain(scripts, _table), do: {:ok, scripts}

  defp version(nil, _format), do: {:ok, nil}

  defp version(value, format) when is_binary(value) do
    if Regex.match?(format, value), do: {:ok, value}, else: {:error, :invalid_repository_config}
  end

  defp version(_value, _format), do: {:error, :invalid_repository_config}

  defp decode(content) do
    case Toml.decode(content) do
      {:ok, %{"sandbox" => %{} = sandbox}} -> {:ok, sandbox}
      {:ok, %{"sandbox" => _sandbox}} -> {:error, :invalid_repository_config}
      {:ok, _config} -> {:ok, %{}}
      {:error, _reason} -> {:error, :invalid_repository_config}
    end
  end

  defp scripts(nil), do: {:ok, nil}

  defp scripts(%{} = table) do
    with {:ok, prebuild} <- script_path(table["prebuild"]),
         {:ok, boot} <- script_path(table["boot"]) do
      if prebuild || boot, do: {:ok, %{prebuild: prebuild, boot: boot}}, else: {:ok, nil}
    end
  end

  defp scripts(_table), do: {:error, :invalid_repository_config}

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
  built. The row also keeps the Xcode and macOS the macOS table pins
  (`xcode_version`, `os_version`), which the refresh reads without GitHub.
  Answers the row, or nil.
  """
  # `platform` (`:macos`, the default, or `:linux`) picks the table `config`
  # came from and the column its command lives in: `macos_setup_script` or
  # `setup_script`. One row holds both platforms; a platform whose table
  # drops `prebuild` loses its command and its snapshots, and the row goes
  # once neither platform has one.
  def sync(%Account{} = account, repository, config, platform \\ :macos) when platform in [:macos, :linux] do
    existing =
      case get(account, repository) do
        {:ok, setup} -> setup
        {:error, :not_found} -> nil
      end

    field = command_field(platform)

    case {config, existing} do
      {%{prebuild: path}, _existing} when is_binary(path) ->
        put(account, repository, existing, Map.put(pin(config, platform), field, prebuild_command(path)))

      {_none, nil} ->
        nil

      {_none, %AgentEnvironment{} = existing} ->
        drop_platform(existing, platform)
    end
  end

  defp command_field(:macos), do: :macos_setup_script
  defp command_field(:linux), do: :setup_script

  defp snapshot_platform(:macos), do: :darwin
  defp snapshot_platform(:linux), do: :linux

  defp pin(config, :macos), do: %{xcode_version: Map.get(config, :xcode), os_version: Map.get(config, :os)}
  defp pin(_config, :linux), do: %{}

  defp put(account, repository, existing, fields) do
    if existing && Map.take(existing, Map.keys(fields)) == fields do
      existing
    else
      (existing || %AgentEnvironment{account_id: account.id})
      |> AgentEnvironment.repository_setup_changeset(Map.merge(fields, %{account_id: account.id, repository: repository}))
      |> Repo.insert_or_update()
      |> case do
        {:ok, setup} -> setup
        {:error, _changeset} -> existing
      end
    end
  end

  defp drop_platform(%AgentEnvironment{} = setup, platform) do
    other = if platform == :linux, do: :macos, else: :linux

    if Map.get(setup, command_field(other)) in [nil, ""] do
      delete(setup)
      nil
    else
      from(s in DiskSnapshot,
        where: s.agent_environment_id == ^setup.id and s.platform == ^snapshot_platform(platform)
      )
      |> Repo.all()
      |> Enum.each(&DiskSnapshots.delete/1)

      setup
      |> Ecto.Changeset.change(Map.put(cleared_pin(platform), command_field(platform), nil))
      |> Repo.update()
      |> case do
        {:ok, setup} -> setup
        {:error, _changeset} -> setup
      end
    end
  end

  defp cleared_pin(:macos), do: %{xcode_version: nil, os_version: nil}
  defp cleared_pin(:linux), do: %{}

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
