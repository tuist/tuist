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
  `xcode` is the default Xcode, a missing `os` the default release when that
  serves the Xcode, else `macos-26` (`Xcode.template_for/3`). A pair the server does not serve refuses those creates and
  prebuilds with the served ones, rather than booting another toolchain.

  The file holds the scripts and the toolchain only. How often the snapshot is rebuilt on its
  own is an account decision, since every build is billed as macOS sandbox
  minutes: a project connected to the repository sets it in its settings
  (`rebuild_interval_hours/2`), off unless set, so a committed `prebuild`
  opts into its first build and nothing recurring. No project connects to a
  GitLab project, so its prebuilds run only when asked (CI) or when the
  `prebuild` script changes.

  The server reads the file through the account's GitHub installation, or
  for a GitLab project through its GitLab connection's API token
  (`Tuist.Sandboxes.Repositories`), and
  keeps what `prebuild` names as an agent environment of kind
  `:repository_setup` (`sync/2`), whose `macos_setup_script` is the command
  that runs it: the snapshots, their builds, their history and their refresh
  are keyed to that row as they are to a Linux Claude Code environment's
  `macos_setup_script`, which it replaces for its repository. Nothing that
  runs Claude Code or Managed Agents reads it.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.KeyValueStore
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Repositories

  @config_path "tuist.toml"
  @script_path ~r"\A[A-Za-z0-9_.][A-Za-z0-9_./-]*\z"
  @config_ttl to_timeout(minute: 1)
  # `[remote.linux]`'s runner profile name (`Tuist.Runners.Profile`) and JDK
  # feature release.
  @profile_name ~r"\A[a-z][a-z0-9-]{0,31}\z"
  @java_version ~r"\A[1-9][0-9]?\z"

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
  The `[sandbox.macos]` setup of `repository` (its connected `owner/name`,
  or `<host>/<path>` on GitLab)
  on its default branch: `{:ok, %{prebuild: path | nil, boot: path | nil,
  xcode: version | nil, os: release | nil}}` (a `[sandbox.linux]` one has no
  `xcode` or `os`), `{:ok, nil}` when its `tuist.toml` has none, or
  `{:error, reason}` when the host could not be read or the table is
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

  defp read_file(account_id, repository, path, reference),
    do: Repositories.read_file(account_id, repository, path, reference)

  @doc """
  Whether the `prebuild` script at `path` differs between `commit_sha` (what
  a snapshot was built from) and the default branch's head. The snapshot's
  key hashes the path, not the script, so an edited script needs this to be
  rebuilt. Only the named file is compared, not what it calls. Unreadable
  host answers false.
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
  def parse(content, platform \\ :macos)

  # What remote builds (`Tuist.Runners.RemoteBuilds`) read: the
  # `[sandbox.macos]` setup merged with the `[remote.macos]` table, which
  # names the `prepare` script (`boot` by default) and the CI cache volumes
  # to attach read-only.
  def parse(content, :remote) do
    with {:ok, macos} <- parse(content, :macos),
         {:ok, remote} <- platform_table(content, "remote", "macos"),
         {:ok, prepare} <- script_path(remote["prepare"]),
         {:ok, caches} <- remote_caches(remote["caches"]) do
      macos = macos || %{prebuild: nil, boot: nil, xcode: nil, os: nil}
      {:ok, Map.merge(macos, %{prepare: prepare || macos.boot, caches: caches})}
    end
  end

  # What Gradle remote builds read: the `[sandbox.linux]` setup merged with
  # the `[remote.linux]` table, which names the `prepare` script (`boot` by
  # default), the CI cache volumes to attach read-only, the Linux runner
  # `profile` to build on and the `java` feature release the job installs.
  def parse(content, :remote_linux) do
    with {:ok, linux} <- parse(content, :linux),
         {:ok, remote} <- platform_table(content, "remote", "linux"),
         {:ok, prepare} <- script_path(remote["prepare"]),
         {:ok, caches} <- remote_caches(remote["caches"]),
         {:ok, profile} <- version(remote["profile"], @profile_name),
         {:ok, java} <- version(remote["java"], @java_version) do
      linux = linux || %{prebuild: nil, boot: nil}
      {:ok, Map.merge(linux, %{prepare: prepare || linux.boot, caches: caches, profile: profile, java: java})}
    end
  end

  # What check jobs (`Tuist.Checks`) read: the `[workflows.linux]` or
  # `[workflows.macos]` table, which names the `prepare` script a job runs
  # before Struo and the runner `profile` it runs on.
  def parse(content, kind) when kind in [:checks_linux, :checks_macos] do
    platform = if kind == :checks_linux, do: "linux", else: "macos"

    with {:ok, table} <- platform_table(content, "workflows", platform),
         {:ok, prepare} <- script_path(table["prepare"]),
         {:ok, profile} <- version(table["profile"], @profile_name) do
      {:ok, %{prepare: prepare, profile: profile}}
    end
  end

  def parse(content, platform) when platform in [:macos, :linux] do
    with {:ok, sandbox} <- decode(content),
         {:ok, macos} <- scripts(sandbox["macos"]),
         {:ok, macos} <- toolchain(macos, sandbox["macos"]),
         {:ok, linux} <- scripts(sandbox["linux"]) do
      {:ok, if(platform == :linux, do: linux, else: macos)}
    end
  end

  defp platform_table(content, name, platform) do
    case Toml.decode(content) do
      {:ok, %{^name => %{} = tables}} ->
        case tables[platform] do
          nil -> {:ok, %{}}
          %{} = table -> {:ok, table}
          _table -> {:error, :invalid_repository_config}
        end

      {:ok, %{^name => _tables}} ->
        {:error, :invalid_repository_config}

      {:ok, _config} ->
        {:ok, %{}}

      {:error, _reason} ->
        {:error, :invalid_repository_config}
    end
  end

  @max_remote_caches 16
  @cache_size ~r"\A[1-9][0-9]{0,3}(gb|mb)\z"

  # `[[remote.macos.caches]]` and `[[remote.linux.caches]]`: the keys CI's cache-volume steps use, each with
  # the paths it holds, relative to the checkout or under `~/`. `tuist-`
  # keys are Tuist's own volumes, which every remote build attaches.
  defp remote_caches(nil), do: {:ok, []}

  defp remote_caches(caches) when is_list(caches) and length(caches) <= @max_remote_caches do
    caches
    |> Enum.map(&remote_cache/1)
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, cache}, {:ok, acc} -> {:cont, {:ok, acc ++ [cache]}}
      error, _acc -> {:halt, error}
    end)
  end

  defp remote_caches(_caches), do: {:error, :invalid_repository_config}

  defp remote_cache(%{"key" => key, "paths" => [_ | _] = paths} = cache) when is_binary(key) do
    size = cache["size"]

    if Tuist.Runners.CacheVolumes.valid_key?(key) and not String.starts_with?(key, "tuist-") and
         length(paths) <= 8 and Enum.all?(paths, &cache_path?/1) and
         (is_nil(size) or (is_binary(size) and Regex.match?(@cache_size, size))),
       do: {:ok, %{key: key, paths: paths, size: size}},
       else: {:error, :invalid_repository_config}
  end

  defp remote_cache(_cache), do: {:error, :invalid_repository_config}

  defp cache_path?(path) when is_binary(path) do
    relative = String.replace_prefix(path, "~/", "")

    relative != "" and not String.starts_with?(relative, "/") and byte_size(path) <= 255 and
      not String.match?(path, ~r/[\x00-\x1f\x7f]/) and ".." not in Path.split(relative)
  end

  defp cache_path?(_path), do: false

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
  (`xcode_version`, `os_version`), which the refresh reads without the host.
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
