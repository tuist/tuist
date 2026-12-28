defmodule Tuist.Sandboxes.ClaudeCodeSnapshots do
  @moduledoc """
  Repo-ready disk snapshots for Claude Code sessions on Linux and macOS.

  A `:claude_code` environment with a `setup_script` boots a new session's
  sandbox from the newest snapshot of the session's repository (`find/2`).
  A new session that finds none starts on the template as before and asks
  for a build (`request_build/2`), so the sessions after it find one. No
  session waits for a build, so the script can take as long as a build
  allows: clone, dependencies, a prebuild.

  A build (`DiskSnapshots.start_build/3`) runs in a builder sandbox of the
  environment's shape that no session uses and that has the build's id.
  One detached command (`Tuist.Sandboxes.Commands`, at most an hour, with
  the build's id too) clones the default branch to where the runner keeps
  its clone and runs the script there as the runner's user in a Bash login
  shell (on a Mac, the command's own, as sessions' commands run), its output teed to `~/.claude-code-setup.log`. `advance/1`, which
  `Tuist.Sandboxes.Workers.BuildRepositorySnapshotWorker` runs until the
  build ends, follows it. When the command exits 0, it pauses the builder,
  which syncs its disks, saves them (`DiskSnapshots.save_build/2`) and
  deletes the builder. A node without disk for the snapshot keeps the
  paused builder and is asked to make room until the build expires; any
  other end fails the build, which keeps the
  script from building the repository again for an hour.

  Only the clone gets a credential: the token `Router.credentials/3` mints
  for that repository, or for a GitLab project the account's GitLab
  connection's API token (`Repositories.clone/2`), as the command's
  `:secrets`, which only the clone's own process reads: the runner's user has
  sudo, so the script could read the environment of every process around it.
  The script gets the Tuist environment
  (`Sandboxes.tuist_env/2`), which holds none, so the snapshot holds none.
  A Mac build's script also gets an identity token with the CI preset on the
  account's cache (`Tuist.Sandboxes.CommandCredentials`), valid only while
  the build's command runs, so its `tuist generate` writes the project a
  signed-in session's does, the session's build reuses the snapshot's, and
  the compilation cache publishes what the build compiled;
  the build deletes the session the CLI stored from it before the disks are
  saved. An Orb prebuild's script gets the same grant, and its build deletes
  that session too: any member's Linux sandbox for the repository boots from
  its disks. A copy the build misses is refused once its command has ended
  (`CommandCredentials.snapshot_build_running?/1`).

  A Linux environment's `macos_setup_script` prepares the Macs its sessions
  create with the `create_sandbox` MCP tool (`Tuist.Sandboxes.Query`) for a
  repository connected to one of the account's projects (`mac_source/3`):
  such a Mac boots from the repository's macOS snapshot of its Xcode
  template, else from the template, and asks for a build of it
  (`request_mac_build/1`), so each Xcode has its own snapshot. A Mac build
  clones to `$HOME/work/<name>`, where `tuist sandbox sync` puts the
  session's worktree, so Xcode's DerivedData, keyed by the workspace's path,
  is reused there. After the script it resets the tracked files the script
  changed and records the clone the way `tuist sandbox sync` records what
  it sent (`$HOME/.tuist-sync/`, with the commit), so the session's first
  sync sends only the files that differ from that commit and leaves the
  others, and their modification times, which Xcode compares, alone.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.AmpOrbs
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Repositories
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Sandboxes.RepositorySnapshotBuild
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.Xcode

  require Logger

  @user "user"
  @build_timeout_ms to_timeout(hour: 1)
  # `Tuist.Sandboxes.Workers.CommandWatchWorker` records the command's end
  # within 15 seconds.
  @poll_seconds 30
  @retry_seconds 60
  # Refusals that pass: no room yet, another admission of the account
  # holding its row (two builds starting together), or a host that dropped
  # its connection or answered late. None of them ran the script, so none
  # holds the key for an hour: a busy Mac fleet refuses and disconnects
  # often, and failing on them left the snapshot unbuilt (measured, 2026-11).
  @retryable_errors [
    :no_capacity,
    :no_node,
    :sandbox_concurrency_limit,
    :sandbox_macos_concurrency_limit,
    :sandbox_member_concurrency_limit,
    :sandbox_account_busy,
    :node_disconnected,
    :not_connected,
    :timeout
  ]

  # Clones `$1` to `$2` with the git environment the command got as `:secrets`.
  # It runs in a shell of its own, so the token ends with the clone.
  @clone ~S|while IFS= read -r secret; do export "$secret"; done <&3; exec git clone --quiet "$1" "$2"|

  # Clones beside the final path as the runner's user, so a clone cut short
  # never looks like the runner's repository, then runs the script. An Orb
  # prebuild's script gets the CI preset on the account's cache, and any
  # member's Linux sandbox for the repository boots from its disks
  # (`Tuist.Sandboxes.Query`), so the build then deletes the session the CLI
  # stored from it, as a Mac build does. The repository chooses where that is
  # (`TUIST_XDG_CONFIG_HOME` or `XDG_CONFIG_HOME`, in a profile or its mise
  # configuration), so root searches both saved disks for it, without the
  # user's profile, once nothing of the user's is left to write it again.
  # A cleanup that fails fails the build, which saves nothing.
  @build_script """
  set -eu
  path=$1 url=$2 script=$3
  parent=$(dirname "$path")
  install -d -o #{@user} -g #{@user} "$(dirname "$parent")" "$parent"
  rm -rf "$path" "$path.sbx-clone"
  runuser -u #{@user} -- /bin/sh -c '#{@clone}' sh "$url" "$path.sbx-clone"
  exec 3<&-
  mv "$path.sbx-clone" "$path"
  cd "$path"
  status=0
  runuser -u #{@user} -- /bin/bash -c 'exec > >(tee "$HOME/.claude-code-setup.log") 2>&1; exec /bin/bash -l -c "$1" setup' sh "$script" || status=$?
  for signal in TERM KILL; do
    sleep 2
    runuser -u #{@user} -- /bin/sh -c "kill -$signal -1" 2>/dev/null || true
  done
  find / /workspace -xdev -ignore_readdir_race -type f -path '*/tuist/credentials/*' -exec grep -q '"accessToken"' {} ';' -delete
  exit "$status"
  """

  # A macOS guest runs every command as the runner's user already, in a
  # login shell (`Tuist.Sandboxes.Commands`), so the script runs in that
  # shell's environment, as a session's commands do. A second login shell
  # would run macOS's `path_helper` again, which moves the mise shims behind
  # the system paths, and SwifterPM keys its manifest cache on PATH: the
  # sessions' `tuist install` would miss everything the build cached.
  @macos_build_script """
  set -eu
  path=$1 url=$2 script=$3
  mkdir -p "$(dirname "$path")"
  rm -rf "$path" "$path.sbx-clone"
  /bin/sh -c '#{@clone}' sh "$url" "$path.sbx-clone"
  exec 3<&-
  mv "$path.sbx-clone" "$path"
  cd "$path"
  exec /bin/bash -c 'exec > >(tee "$HOME/.claude-code-setup.log") 2>&1; exec /bin/bash -c "$1" setup' sh "$script"
  """

  # Resets the tracked files a script changed and records the clone as
  # `tuist sandbox sync` would (`SandboxSync` in the CLI), so the first sync
  # sends only the files that differ from its commit. A Mac that runs its
  # repository's prebuild itself (`Tuist.Sandboxes.RepositoryBoot`) ends the
  # same way.
  @record_clone """
  git update-index -q --refresh || true
  git reset --quiet --hard HEAD
  root=$(pwd -P)
  state="$HOME/.tuist-sync/$(printf '%s' "$root" | cksum | cut -d' ' -f1)"
  rm -rf "$state"
  mkdir -p "$state"
  git ls-files -s -z | perl -e '
    local $/ = "\\0";
    open my $m, ">", $ARGV[0] or die; open my $p, ">", $ARGV[1] or die;
    while (<STDIN>) {
      chomp; my ($meta, $file) = split /\\t/, $_, 2; my ($mode, $object) = split / /, $meta;
      next if $mode eq "160000"; print $m "$mode $object\\t$file\\0"; print $p "$file\\0";
    }
  ' "$state/manifest" "$state/paths"
  printf '%s' "$(git hash-object --no-filters "$state/manifest")" > "$state/id"
  rm "$state/manifest"
  git rev-parse HEAD > "$state/commit"
  """

  # macOS mounts Apple's Metal toolchain at a path that changes on every boot
  # (`.../cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-<version>.<random>`),
  # and Xcode puts it in the commands of every target, so the first build after
  # a boot relinked macros and recompiled every module that uses them: 491
  # compiles of the Tuist app on each Mac booted from its snapshot (measured,
  # 2026-12). Xcode registers the first toolchain with an identifier it finds
  # and searches `~/Library/Developer/Toolchains` before the mount, so a link
  # there, refreshed once per boot before anything builds, gives every boot the
  # same commands. Xcode then warns that the mount's copy is already registered.
  # The link names the asset's disk image attached at Xcode's own fixed mount
  # point (`DVTDownloads/MetalToolchain/mounts/<asset>`), so each boot attaches
  # the same asset's image again with `hdiutil` (0.6 s on a cold guest), or the
  # newest installed asset on a disk linked elsewhere. Asking Xcode for the
  # mount (`xcodebuild -showComponent`), now the fallback when no image
  # attaches, took 12 s on a cold boot, most of a repository Mac's first
  # command (production, Xcode 27.2, 2026-12-13). A Mac starts the link at
  # create (`Devices.boot_in_background/2`) and a command that arrives meanwhile
  # waits for that run instead of starting its own.
  @link_metal_toolchain """
  __tuist_link_metal_toolchain() {
    local link="$HOME/Library/Developer/Toolchains/Metal.xctoolchain" marker="$HOME/.tuist-sandbox/metal-toolchain-boot" booted mount holder i=0
    local mounts="$HOME/Library/Developer/DVTDownloads/MetalToolchain/mounts" assets=/System/Library/AssetsV2/com_apple_MobileAsset_MetalToolchain target id= image
    [ ! -d "$link" ] || return 0
    booted=$(sysctl -n kern.boottime 2> /dev/null | sed -E 's/^[{] sec = ([0-9]+),.*/\\1/')
    [ "$(cat "$marker" 2> /dev/null)" != "$booted" ] || return 0
    mkdir -p "${marker%/*}" || return 0
    until mkdir "$marker.lock" 2> /dev/null; do
      holder=$(cat "$marker.lock/pid" 2> /dev/null) || holder=
      if [ -n "$holder" ] && ! kill -0 "$holder" 2> /dev/null; then rm -rf "$marker.lock"; continue; fi
      i=$((i + 1)); [ "$i" -le 120 ] || return 0
      sleep 0.25
    done
    echo $$ > "$marker.lock/pid"
    if [ ! -d "$link" ] && [ "$(cat "$marker" 2> /dev/null)" != "$booted" ]; then
      target=$(readlink "$link" 2> /dev/null) || target=
      case "$target" in "$mounts"/*/Metal.xctoolchain) id=${target#"$mounts"/}; id=${id%/Metal.xctoolchain} ;; esac
      [ -n "$id" ] && [ -d "$assets/$id.asset" ] || id=$(ls -t "$assets" 2> /dev/null | sed -nE 's/^([0-9a-f]+)\\.asset$/\\1/p' | head -1)
      image=$(ls "$assets/$id.asset/AssetData/Restore/"*.dmg 2> /dev/null | head -1) || image=
      mount=
      if [ -n "$id" ] && [ -n "$image" ] && mkdir -p "$mounts/$id"; then
        [ -d "$mounts/$id/Metal.xctoolchain" ] || hdiutil attach -quiet -nobrowse -readonly -noverify -noautofsck -mountpoint "$mounts/$id" "$image" > /dev/null 2>&1 || true
        [ ! -d "$mounts/$id/Metal.xctoolchain" ] || mount="$mounts/$id"
      fi
      [ -n "$mount" ] || mount=$(xcodebuild -showComponent metalToolchain -json 2> /dev/null | plutil -extract toolchainSearchPath raw -o - - 2> /dev/null) || mount=
      if [ -n "$mount" ] && [ -d "$mount/Metal.xctoolchain" ]; then
        mkdir -p "${link%/*}" && ln -sfn "$mount/Metal.xctoolchain" "$link" || true
      fi
      printf '%s' "$booted" > "$marker" || true
    fi
    rm -rf "$marker.lock"
  }
  __tuist_link_metal_toolchain
  unset -f __tuist_link_metal_toolchain
  """

  @doc false
  def link_metal_toolchain_script, do: @link_metal_toolchain

  # A Mac build ends by recording the clone as `tuist sandbox sync` would
  # (`SandboxSync` in the CLI): the manifest of the commit's files, named by
  # its Git hash, and their paths, under the clone's resolved path. The
  # tracked files the script changed go back to the commit first, so the
  # record describes the copy. Before that it waits for the compilation
  # cache's publications to reach the remote cache (`tuist-cas-proxy
  # --drain`, as CI runners' `drain_cas_publications` does) and fails the
  # build when any record remains: the store's associations name objects
  # only the remote can restore, and a snapshot saved over a builder that
  # could not publish (read-only, 2026-11) failed every session build with
  # "CAS error: missing object". Then it stops what writes the compilation
  # cache, as CI's teardown does (`stop_tuist_launch_agents`): it boots out
  # every `tuist.*` launch agent and waits for each process to exit, since
  # `launchctl bootout` returns first, stops the build service, and ends any
  # process `lsof` still finds in the store. It flushes each file in
  # DerivedData, the compilation cache and the build products, with
  # `F_FULLFSYNC` (51), for a host that evicts the builder instead of
  # shutting it down; the save shuts the guest down cleanly
  # (`DiskSnapshots.save_build/2`). Disks a running guest only synced were
  # not enough: Macs booted from them read `data.v1` with a zeroed header
  # ("specified header offset (16) does not match existing config (0)"),
  # with missing objects ("not a IncludeFileList node kind"), or, after the
  # flush, with an index whose trie crashed `tuist-cas-proxy` on its first
  # writes (`OnDiskTrieRawHashMap::insertLazy`, measured 2026-11). It also drops
  # the session the CLI stored from the build's identity token, wherever the
  # repository's mise configuration put it under the home directory, and the
  # simulators the script created, and stops the simulator services: a Mac
  # booted from the disks mounts the simulator runtimes at new paths, and the
  # devices and services the disks recorded left its runtimes unavailable
  # (measured, 2026-11). The image's own devices stay, shut down: a Mac
  # restored with them kept its runtimes and devices, and the session's
  # Mac pre-boots one (`Devices.boot_in_background/2`; measured, 2026-11).
  # The script runs without the clone's
  # `GIT_TERMINAL_PROMPT`, which a session's commands lack: Tuist keys its
  # package-manifest cache on the environment, and the variable left the
  # session's first `tuist install` recompiling the manifests.
  # The script generates without binaries (`TUIST_GENERATE_CACHE_PROFILE=none`),
  # as the session's commands do (`Sandboxes.tuist_env/2`): which targets
  # `tuist generate` takes from the binary cache depends on what the remote
  # cache holds at that moment, so a session's generate with binaries drifted
  # from the snapshot's without any source change (191 compiles 1 h 40 min
  # after a build that matched with 0 at 25 min), and an edited module moved
  # every dependent from binary to source (2,231 compile tasks, and Xcode's
  # stale-file removal racing the module map copies). From source, a session
  # that changed nothing builds TuistApp with 0 compiles and one that edited a
  # low-level module with 17 (10 s, measured 2026-12-01).
  @macos_sync_build_script """
                           set -eu
                           path=$1 url=$2 script=$3
                           mkdir -p "$(dirname "$path")"
                           rm -rf "$path" "$path.sbx-clone"
                           /bin/sh -c '#{@clone}' sh "$url" "$path.sbx-clone"
                           exec 3<&-
                           mv "$path.sbx-clone" "$path"
                           unset GIT_TERMINAL_PROMPT
                           export TUIST_GENERATE_CACHE_PROFILE=none
                           cd "$path"
                           #{@link_metal_toolchain}
                           devices() { xcrun simctl list devices 2>/dev/null | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | sort -u || true; }
                           image_devices=$(devices)
                           /bin/bash -c 'exec > >(tee "$HOME/.claude-code-setup.log") 2>&1; exec /bin/bash -c "$1" setup' sh "$script"
                           derived_data="$HOME/Library/Developer/Xcode/DerivedData"
                           cas_client=$(command -v tuist-cas-proxy 2>/dev/null || echo /opt/tuist/tuist-cas-proxy)
                           for spool in $(find "$derived_data/CompilationCache.noindex" -type d -name tuist-spool 2>/dev/null); do
                             env -u TUIST_CAS_REMOTE_GRPC_URL "$cas_client" --drain "$(dirname "$spool")" --socket "$HOME/.local/state/tuist/cas-proxy.sock" --timeout-ms 300000 || true
                             owed=$(find "$spool" -type f ! -name '*.tags' | wc -l | tr -d ' ')
                             if [ "$owed" -gt 0 ]; then
                               echo "$owed compilation cache publications in $spool did not reach the remote cache" >&2
                               exit 1
                             fi
                           done
                           agents=$(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /^tuist\\./ { print $1, $3 }')
                           echo "$agents" | while read -r pid label; do
                             [ -n "$label" ] || continue
                             launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
                             case "$pid" in ''|*[!0-9]*) continue ;; esac
                             i=0
                             while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 50 ]; do i=$((i + 1)); sleep 0.2; done
                           done
                           killall -TERM SWBBuildService XCBBuildService >/dev/null 2>&1 || true
                           i=0
                           while pgrep -x SWBBuildService >/dev/null || pgrep -x XCBBuildService >/dev/null; do
                             i=$((i + 1)); [ "$i" -gt 30 ] && break; sleep 1
                           done
                           store="$derived_data/CompilationCache.noindex"
                           for signal in TERM KILL; do
                             holders=$(lsof -n -w -t +D "$store" 2>/dev/null | sort -u | tr '\\n' ' ')
                             [ -n "$holders" ] || break
                             echo "ending $holders, which still hold $store (SIG$signal)" >&2
                             kill "-$signal" $holders 2>/dev/null || true
                             sleep 2
                           done
                           if [ -d "$derived_data" ]; then
                             find "$derived_data" -type f -exec perl -e 'for (@ARGV) { open my $f, "<", $_ or die "$_: $!"; fcntl($f, 51, 0) or die "$_: $!" }' {} +
                           fi
                           for config in "${TUIST_XDG_CONFIG_HOME:-}" "${XDG_CONFIG_HOME:-}" "$HOME/.config"; do
                             [ -z "$config" ] || rm -rf "$config/tuist/credentials"
                           done
                           find "$HOME" /private/tmp -type f -path '*/tuist/credentials/*' -exec grep -q '"accessToken"' {} ';' -exec rm -f {} ';' 2>/dev/null || true
                           xcrun simctl shutdown all >/dev/null 2>&1 || true
                           for device in $(devices); do
                             printf '%s\\n' "$image_devices" | grep -qxF "$device" || xcrun simctl delete "$device" >/dev/null 2>&1 || true
                           done
                           killall -TERM Simulator com.apple.CoreSimulator.CoreSimulatorService >/dev/null 2>&1 || true
                           sudo -n killall -TERM simdiskimaged >/dev/null 2>&1 || true
                           """ <> @record_clone <> "sync\n"

  @doc false
  def record_clone_script, do: @record_clone

  @doc """
  The snapshot a new sandbox of the session's `repository` boots from, or
  nil: for environments with a setup script, the newest one of the
  repository saved with the current script.
  """
  def find(%AgentEnvironment{setup_script: script} = agent_environment, %{owner: owner, name: name})
      when is_binary(script) and script != "" do
    DiskSnapshots.find_ready_for_repository(agent_environment, "#{owner}/#{name}", setup_sha256(script))
  end

  def find(_agent_environment, _repository), do: nil

  @doc """
  Starts building the repository's snapshot with the environment's current
  script, unless a build of it runs or recently failed. Always `:ok`.
  """
  def request_build(%AgentEnvironment{setup_script: script} = agent_environment, %{owner: owner, name: name})
      when is_binary(script) and script != "" do
    repository = "#{owner}/#{name}"

    case DiskSnapshots.start_build(agent_environment, repository, setup_sha256(script)) do
      {:ok, build} ->
        Logger.info("sandboxes: claude code repository snapshot build started",
          disk_snapshot_id: build.id,
          agent_environment_id: agent_environment.id,
          repository: repository
        )

      {:error, :already_building} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: claude code repository snapshot build not started",
          agent_environment_id: agent_environment.id,
          repository: repository,
          reason: inspect(reason)
        )
    end

    :ok
  end

  def request_build(_agent_environment, _repository), do: :ok

  @repository ~r"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z"

  @doc """
  What a new macOS sandbox created through the sandbox API for `repository`
  (`owner/name`) boots from: `{:ok, nil}` when it has no repository, is not
  a macOS sandbox, or the repository is not connected to one of the
  account's projects, or neither its `tuist.toml` has a `[sandbox.macos]`
  setup nor a Linux Claude Code environment of the account a macOS setup
  script; otherwise `{:ok, source}` with the environment that builds its
  snapshot (nil for a setup with only `boot`), the setup `config` (nil for
  an environment's script), the repository's canonical name, the template
  and the ready snapshot, if any.
  A malformed repository is `{:error, :invalid_parameters}`, and an Xcode or
  macOS the server does not serve the error `Xcode.served/1` or
  `Xcode.template_for/3` gives when the caller named it, and
  `{:error, {:unserved_repository_toolchain, xcode, os}}` when the
  repository pins it.
  """
  def mac_source(%Account{} = account, repository, attrs) when is_binary(repository) do
    cond do
      not Repositories.valid?(repository) ->
        {:error, :invalid_parameters}

      Map.get(Sandboxes.platform_defaults(attrs), :platform) not in [:darwin, "darwin"] ->
        {:ok, nil}

      true ->
        with repository when is_binary(repository) <- connected_repository(account, repository),
             {config, environments} when not is_nil(config) or environments != [] <-
               mac_environments(account, repository),
             {:ok, attrs} <- mac_attrs(account, attrs, config) do
          environment_snapshots =
            Enum.map(environments, fn environment ->
              {environment,
               DiskSnapshots.find_ready_for_repository(
                 environment,
                 repository,
                 mac_setup_sha256(environment.macos_setup_script),
                 template: attrs.template,
                 min_workspace_gb: attrs.workspace_gb
               )}
            end)

          {environment, snapshot} =
            Enum.find(environment_snapshots, List.first(environment_snapshots, {nil, nil}), fn {_environment, snapshot} ->
              snapshot
            end)

          # A Mac from a larger snapshot boots with the snapshot's workspace,
          # and its rebuild keeps that size.
          {:ok,
           %{
             agent_environment: environment,
             config: config,
             repository: repository,
             template: attrs.template,
             workspace_gb: if(snapshot, do: snapshot.workspace_gb, else: attrs.workspace_gb),
             snapshot: snapshot
           }}
        else
          {:error, _reason} = error -> error
          _none -> {:ok, nil}
        end
    end
  end

  def mac_source(_account, nil, _attrs), do: {:ok, nil}
  def mac_source(_account, _repository, _attrs), do: {:error, :invalid_parameters}

  # The shape and template of the Mac: its creator's Xcode, macOS or
  # template, else the pair the repository's `tuist.toml` pins, else the
  # defaults. The template is the one the Mac boots, after an Xcode moves to
  # the image holding it on that macOS (`Xcode.template_for/3`): its
  # snapshot, and the build of one, are keyed by that template, which is
  # also the one the builder boots. A pair no image serves is an error, the
  # repository's too: the Mac would otherwise build with another toolchain
  # than the one its repository asks for.
  defp mac_attrs(account, attrs, config) do
    named? = Enum.any?([:xcode_version, :os_version, :template], &Map.get(attrs, &1))

    attrs =
      if named? or is_nil(config),
        do: attrs,
        else: Map.merge(attrs, %{xcode_version: Map.get(config, :xcode), os_version: Map.get(config, :os)})

    attrs = Sandboxes.platform_defaults(attrs)

    with :ok <- Xcode.served(Map.get(attrs, :xcode_version)),
         {:ok, template} <- Xcode.template_for(account, attrs.template, Map.get(attrs, :os_version)) do
      {:ok, %{attrs | template: template}}
    else
      # The caller named nothing: the error has to say the pair came from
      # the repository's `tuist.toml`.
      {:error, _reason} when not named? and not is_nil(config) ->
        {:error, {:unserved_repository_toolchain, Map.get(config, :xcode), Map.get(config, :os)}}

      {:error, _reason} = error ->
        error
    end
  end

  @doc """
  Starts building the macOS snapshot of a `mac_source/3` that had none, or
  whose snapshot is older than six hours, unless a build of it runs or
  recently failed. A repository's committed setup is rebuilt for age only
  on the schedule its projects set (`RepositorySetups.rebuild_interval_hours/2`),
  never by default: builds are billed. Always `:ok`.

  A snapshot fixes which targets `tuist generate` took from the binary cache
  when it was built. The cache fills in after a push and moves with the
  default branch, so a later generate replaces other targets with binaries,
  which changes the build settings of every target that depends on them, and
  the session's first build compiled those again: 302 files of the Tuist app
  a few hours after its snapshot (measured, 2026-11). The Macs keep booting
  from the old snapshot until the new one is saved and replaces it.
  """
  def request_mac_build(%{snapshot: snapshot, agent_environment: %AgentEnvironment{} = environment} = source) do
    if is_nil(snapshot) or older_than?(snapshot, max_age_seconds(environment, source.repository)),
      do: start_mac_build(source)

    :ok
  end

  def request_mac_build(_source), do: :ok

  @mac_snapshot_max_age_seconds 6 * 3600
  # A snapshot is rebuilt for a push only once it is this old, so a default
  # branch that moves every few minutes keeps one builder busy at most a
  # fraction of the time; a build holds an idle Mac slot for about 7 minutes.
  @mac_refresh_min_age_seconds 30 * 60
  # A snapshot is kept fresh while Macs were created from its repository on
  # its template this recently.
  @mac_refresh_used_hours 24

  @doc """
  Rebuilds each macOS repository snapshot in use whose repository's default
  branch moved past the commit it was built from
  (`Tuist.Sandboxes.Workers.RefreshMacSnapshotsWorker`, every ten minutes),
  so a session's Mac boots from a snapshot of the head instead of waiting
  for `request_mac_build/1`'s six hours. A snapshot is in use while Macs
  were created or active for its repository on its template in the last day, and is
  rebuilt at most every half hour. The Macs keep booting from it until the
  new one is saved.

  A repository's committed setup is not rebuilt for every move: only once
  its snapshot is as old as its projects' schedule asks
  (`RepositorySetups.rebuild_interval_hours/2`, off by default), or when
  the `prebuild` script itself changed since the snapshot's commit. The
  schedule also refreshes the snapshot of the Xcode and macOS the
  repository's `tuist.toml` pins when no Mac was created from it in the
  last day, but only while the account has used a Mac in the last day.
  Builder sandboxes and remote execution do not count as usage.
  """
  def refresh_mac_snapshots do
    now = DateTime.utc_now()
    built_before = DateTime.add(now, -@mac_refresh_min_age_seconds, :second)

    from(s in DiskSnapshot,
      join: e in assoc(s, :agent_environment),
      where: s.state == :ready and s.platform == :darwin and s.inserted_at < ^built_before,
      where: e.enabled,
      where: (e.kind == :claude_code and e.platform == :linux) or e.kind == :repository_setup,
      preload: [agent_environment: e]
    )
    |> Repo.all()
    |> Enum.filter(&mac_current?/1)
    |> Enum.map(&{&1, mac_in_use?(&1, now)})
    |> Enum.filter(fn {snapshot, in_use?} ->
      in_use? or mac_pinned_in_use?(snapshot, now)
    end)
    |> Enum.group_by(fn {snapshot, _in_use?} -> {snapshot.account_id, snapshot.repository} end)
    |> Enum.each(fn {{account_id, repository}, snapshots} ->
      case default_branch_head(account_id, repository) do
        {:ok, head} ->
          for {%DiskSnapshot{commit_sha: commit} = snapshot, in_use?} <- snapshots,
              commit != head,
              refresh?(snapshot, in_use?) do
            _ =
              start_mac_build(%{
                agent_environment: snapshot.agent_environment,
                repository: repository,
                template: snapshot.template,
                workspace_gb: snapshot.workspace_gb
              })
          end

        {:error, _reason} ->
          :ok
      end
    end)

    :ok
  end

  # A Linux environment's snapshot follows its default branch. A committed
  # setup's follows its projects' schedule, and, while Macs use it, an edit
  # of its prebuild.
  defp refresh?(%DiskSnapshot{agent_environment: %AgentEnvironment{kind: :repository_setup} = setup} = snapshot, in_use?) do
    case Repo.get(Account, snapshot.account_id) do
      nil ->
        false

      account ->
        interval = RepositorySetups.rebuild_interval_hours(account, snapshot.repository)

        (is_integer(interval) and older_than?(snapshot, interval * 3600)) or
          (in_use? and
             RepositorySetups.prebuild_changed?(
               account,
               snapshot.repository,
               RepositorySetups.prebuild_path(setup),
               snapshot.commit_sha
             ))
    end
  end

  defp refresh?(_snapshot, _in_use?), do: true

  # The snapshot of the Xcode and macOS its repository's `tuist.toml` pins,
  # which the projects' schedule keeps fresh while the account uses Macs,
  # even if no Mac booted this particular image lately. Snapshots of other
  # Xcodes are refreshed only while Macs use them.
  defp mac_pinned_in_use?(
         %DiskSnapshot{
           template: template,
           account_id: account_id,
           agent_environment: %AgentEnvironment{kind: :repository_setup, xcode_version: xcode, os_version: os}
         },
         now
       )
       when is_binary(xcode) or is_binary(os) do
    Xcode.template_for(nil, Xcode.template(xcode), os) == {:ok, template} and
      Repo.exists?(recently_used_macs(account_id, now))
  end

  defp mac_pinned_in_use?(_snapshot, _now), do: false

  # Built with the environment's current macOS setup script; an older one is
  # rebuilt by the next Mac that asks for the repository.
  defp mac_current?(%DiskSnapshot{agent_environment: %AgentEnvironment{macos_setup_script: script}} = snapshot),
    do: script not in [nil, ""] and mac_setup_sha256(script) == snapshot.setup_sha256

  defp mac_in_use?(%DiskSnapshot{} = snapshot, now) do
    Repo.exists?(
      from(s in recently_used_macs(snapshot.account_id, now),
        where: s.repository == ^snapshot.repository and s.template == ^snapshot.template
      )
    )
  end

  defp recently_used_macs(account_id, now) do
    since = DateTime.add(now, -@mac_refresh_used_hours, :hour)

    # Builds share their ID with their builder. Use durable history so a
    # builder never keeps schedules alive, even after snapshot retirement.
    from(s in Sandbox,
      left_join: b in RepositorySnapshotBuild,
      on: b.id == s.id,
      where: s.account_id == ^account_id and s.platform == :darwin and s.purpose == :agent,
      where: is_nil(b.id) and s.state != :error,
      where: s.inserted_at >= ^since or s.last_active_at >= ^since
    )
  end

  defp record_commit(%DiskSnapshot{id: id} = build) do
    case default_branch_head(build.account_id, build.repository) do
      {:ok, head} -> Repo.update_all(from(s in DiskSnapshot, where: s.id == ^id), set: [commit_sha: head])
      {:error, _reason} -> :ok
    end
  end

  # The default branch's head as the repository's host reports it, which
  # the build clones.
  defp default_branch_head(account_id, repository), do: Repositories.default_branch_head(account_id, repository)

  # A Linux environment's Mac snapshots age out after six hours; a committed
  # setup's on its projects' schedule, if any.
  defp max_age_seconds(%AgentEnvironment{kind: :repository_setup} = setup, repository) do
    account =
      case setup.account do
        %Account{} = account -> account
        _not_loaded -> Repo.get!(Account, setup.account_id)
      end

    case RepositorySetups.rebuild_interval_hours(account, repository) do
      nil -> nil
      hours -> hours * 3600
    end
  end

  defp max_age_seconds(_environment, _repository), do: @mac_snapshot_max_age_seconds

  defp older_than?(_snapshot, nil), do: false

  defp older_than?(%DiskSnapshot{inserted_at: inserted_at}, seconds),
    do: DateTime.diff(DateTime.utc_now(), inserted_at) > seconds

  @doc """
  Starts a build of `repository`'s snapshot on `platform` now, as
  `POST .../sandboxes/prebuilds` asks, whatever the age of its
  snapshot: on `:darwin` with what prepares the account's Macs for it
  (`mac_source/3`, for the template of `xcode_version` and `os_version`, or
  of the pair the repository pins when neither is given), on `:linux` with the
  setup script of the account's oldest enabled Linux Claude Code environment
  that has one. A failed build of the same key no longer holds it: an
  explicit request is a retry. Answers `{:ok, build}` (the `DiskSnapshot`
  build row), `{:error, :already_building}`, `{:error, :no_repository_setup}`
  when nothing prepares the repository's sandboxes on that platform (or it
  is not connected to one of the account's projects), or a validation error.
  """
  def start_prebuild(account, repository, platform, xcode_version \\ nil, os_version \\ nil)

  def start_prebuild(%Account{} = account, repository, :darwin, xcode_version, os_version) do
    case mac_source(account, repository, %{platform: :darwin, xcode_version: xcode_version, os_version: os_version}) do
      {:ok, %{agent_environment: %AgentEnvironment{}} = source} ->
        clear_failed(
          source.agent_environment,
          source.repository,
          mac_setup_sha256(source.agent_environment.macos_setup_script),
          source.template
        )

        start_mac_build(source)

      {:ok, _none} ->
        {:error, :no_repository_setup}

      {:error, _reason} = error ->
        error
    end
  end

  def start_prebuild(%Account{} = account, repository, :linux, xcode_version, _os_version) do
    case orb_source(account, repository) do
      {:ok, %{agent_environment: setup}} ->
        clear_failed(setup, repository, setup_sha256(setup.setup_script), orb_template())
        start_orb_build(setup, repository)

      _none ->
        start_environment_prebuild(account, repository, xcode_version)
    end
  end

  def start_prebuild(_account, _repository, _platform, _xcode_version, _os_version), do: {:error, :invalid_parameters}

  defp start_environment_prebuild(%Account{} = account, repository, _xcode_version) do
    with true <- is_binary(repository) and Regex.match?(@repository, repository),
         repository when is_binary(repository) <- connected_repository(account, repository),
         %AgentEnvironment{setup_script: script} = environment <- linux_environment(account) do
      environment = %{environment | account: account}
      clear_failed(environment, repository, setup_sha256(script), environment.template)
      DiskSnapshots.start_build(environment, repository, setup_sha256(script))
    else
      false -> {:error, :invalid_parameters}
      _none -> {:error, :no_repository_setup}
    end
  end

  @doc """
  What prepares the Amp Orbs of `repository` (a github.com `owner/name` one
  of the account's projects is connected to): `{:ok, %{agent_environment:
  setup, snapshot: ready | nil}}` when its `tuist.toml` commits a
  `[sandbox.linux]` `prebuild`, else `{:ok, nil}`. `snapshot` is the newest
  ready one built from the current `prebuild` on a template tag the fleet
  creates with, in an Orb's default template and workspace size. When GitHub
  cannot be read, the row the last read left stands in.
  """
  def orb_source(%Account{} = account, repository) when is_binary(repository) do
    with true <- Regex.match?(@repository, repository) || {:ok, nil},
         repository when is_binary(repository) <- connected_repository(account, repository) || {:ok, nil},
         %AgentEnvironment{setup_script: script} = setup when script not in [nil, ""] <-
           orb_setup(account, repository) || {:ok, nil} do
      setup = %{setup | account: account}

      snapshot =
        DiskSnapshots.find_ready_for_repository(setup, repository, setup_sha256(script),
          template: orb_template(),
          workspace_gb: orb_workspace_gb()
        )

      {:ok, %{agent_environment: setup, repository: repository, snapshot: snapshot}}
    else
      {:ok, nil} -> {:ok, nil}
      # A setup row with only a macOS prebuild.
      %AgentEnvironment{} -> {:ok, nil}
    end
  end

  def orb_source(_account, _repository), do: {:ok, nil}

  defp orb_setup(account, repository) do
    case RepositorySetups.config(account, repository, :linux) do
      {:ok, config} ->
        RepositorySetups.sync(account, repository, config, :linux)

      {:error, _reason} ->
        case RepositorySetups.get(account, repository) do
          {:ok, setup} -> setup
          {:error, :not_found} -> nil
        end
    end
  end

  @doc """
  Starts a build of an Orb prebuild for `source` (`orb_source/2`) unless it
  has a ready snapshot younger than its projects' rebuild schedule. A build
  already running, or one that failed in the last hour, is left alone.
  """
  def request_orb_build(%{agent_environment: setup, repository: repository, snapshot: snapshot}) do
    if is_nil(snapshot) or older_than?(snapshot, max_age_seconds(setup, repository)) do
      case start_orb_build(setup, repository) do
        {:ok, _build} -> :ok
        {:error, _reason} -> :ok
      end
    else
      :ok
    end
  end

  def request_orb_build(_source), do: :ok

  defp start_orb_build(setup, repository) do
    result =
      DiskSnapshots.start_build(setup, repository, setup_sha256(setup.setup_script),
        platform: :linux,
        template: orb_template(),
        workspace_gb: orb_workspace_gb()
      )

    case result do
      {:ok, build} ->
        Logger.info("sandboxes: Orb prebuild started", disk_snapshot_id: build.id, repository: repository)

      {:error, reason} ->
        Logger.info("sandboxes: Orb prebuild not started", repository: repository, reason: inspect(reason))
    end

    result
  end

  defp orb_template, do: orb_shape().template
  defp orb_workspace_gb, do: orb_shape().workspace_gb

  defp orb_shape do
    {:ok, shape} = AmpOrbs.orb_type("linux")
    shape
  end

  defp linux_environment(%Account{id: account_id}) do
    Repo.one(
      from(e in AgentEnvironment,
        where: e.account_id == ^account_id and e.enabled and e.kind == :claude_code and e.platform == :linux,
        where: not is_nil(e.setup_script) and e.setup_script != "",
        order_by: [asc: e.id],
        limit: 1
      )
    )
  end

  defp clear_failed(%AgentEnvironment{id: id}, repository, setup_sha256, template) do
    Repo.delete_all(
      from(s in DiskSnapshot,
        where: s.agent_environment_id == ^id and s.repository == ^repository and s.setup_sha256 == ^setup_sha256,
        where: s.template == ^template and s.state == :failed
      )
    )
  end

  defp start_mac_build(%{agent_environment: environment, repository: repository} = source) do
    result =
      DiskSnapshots.start_build(environment, repository, mac_setup_sha256(environment.macos_setup_script),
        platform: :darwin,
        template: source.template,
        workspace_gb: source.workspace_gb
      )

    case result do
      {:ok, build} ->
        Logger.info("sandboxes: macOS repository snapshot build started",
          disk_snapshot_id: build.id,
          agent_environment_id: environment.id,
          repository: repository,
          template: source.template
        )

      {:error, :already_building} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: macOS repository snapshot build not started",
          agent_environment_id: environment.id,
          repository: repository,
          reason: inspect(reason)
        )
    end

    result
  end

  # What prepares the account's Macs for `repository`: `{config, environments}`.
  # The `[sandbox.macos]` setup committed to the repository
  # (`Tuist.Sandboxes.RepositorySetups`) replaces the environments' scripts
  # for it, and its row, when it names a `prebuild`, is the one environment.
  # Without one, the enabled Linux Claude Code environments with a macOS
  # setup script, oldest first, and no config. When the host cannot be read,
  # the row the last read left stands in, without `boot`.
  defp mac_environments(%Account{} = account, repository) do
    {config, environments} =
      case RepositorySetups.config(account, repository) do
        {:ok, %{} = config} ->
          {config, List.wrap(RepositorySetups.sync(account, repository, config))}

        {:ok, nil} ->
          _ = RepositorySetups.sync(account, repository, nil)
          {nil, linux_mac_environments(account)}

        {:error, _reason} ->
          case RepositorySetups.get(account, repository) do
            {:ok, setup} ->
              {%{
                 prebuild: RepositorySetups.prebuild_path(setup),
                 boot: nil,
                 xcode: setup.xcode_version,
                 os: setup.os_version
               }, [setup]}

            {:error, :not_found} ->
              {nil, linux_mac_environments(account)}
          end
      end

    # A setup row can hold only a `[sandbox.linux]` prebuild, which prepares
    # no Mac.
    environments =
      Enum.filter(environments, &(&1.kind != :repository_setup or &1.macos_setup_script not in [nil, ""]))

    {config, Enum.map(environments, &%{&1 | account: account})}
  end

  defp linux_mac_environments(%Account{id: account_id}) do
    Repo.all(
      from(e in AgentEnvironment,
        where: e.account_id == ^account_id and e.enabled and e.kind == :claude_code and e.platform == :linux,
        where: not is_nil(e.macos_setup_script) and e.macos_setup_script != "",
        order_by: [asc: e.id]
      )
    )
  end

  @doc false
  # Any account member can name the repository, and the build clones it with
  # the account's credentials: only a github.com repository one of the
  # account's projects is connected to, or a GitLab project the account's
  # GitLab connection reads, is built, under its canonical name
  # (`Repositories.connected/2`).
  def connected_repository(account, repository), do: Repositories.connected(account, repository)

  # A Mac build of a Linux environment runs its macOS setup script for the
  # Macs its sessions create; every other build runs its own platform's.
  defp mac_build?(%DiskSnapshot{platform: :darwin}, %AgentEnvironment{platform: :linux}), do: true
  defp mac_build?(%DiskSnapshot{platform: :darwin}, %AgentEnvironment{kind: :repository_setup}), do: true
  defp mac_build?(_build, _agent_environment), do: false

  # A Linux build of a repository setup runs its `[sandbox.linux]` prebuild
  # for the Amp Orbs of the repository (`Tuist.Sandboxes.AmpOrbs`): in an
  # Orb's default shape, with the clone where Amp keeps an Orb's primary
  # repository, so Amp finds its checkout already there.
  defp orb_build?(%DiskSnapshot{platform: :linux}, %AgentEnvironment{kind: :repository_setup}), do: true
  defp orb_build?(_build, _agent_environment), do: false

  @orb_checkout "/workspace/amp/repo"

  @doc "Where an Orb's primary checkout lives, as Amp lays out a Linux Orb."
  def orb_checkout, do: @orb_checkout

  defp script(build, agent_environment) do
    if mac_build?(build, agent_environment),
      do: agent_environment.macos_setup_script,
      else: agent_environment.setup_script
  end

  def setup_sha256(script), do: :sha256 |> :crypto.hash(script) |> Base.encode16(case: :lower)

  # A Mac build's snapshot also depends on what the build does around the
  # script, so a change to that builds the snapshots again.
  defp mac_setup_sha256(script), do: setup_sha256(@macos_sync_build_script <> script)

  defp build_sha256(build, agent_environment, script) do
    if mac_build?(build, agent_environment), do: mac_setup_sha256(script), else: setup_sha256(script)
  end

  @doc """
  Takes a build its next step: creates the builder and starts the command,
  waits for the command, or saves or fails the build once it ended. Answers
  `{:snooze, seconds}` while the build goes on and `:ok` once it ended.
  """
  def advance(%DiskSnapshot{state: :building} = build) do
    build = Repo.preload(build, agent_environment: :account)

    with %AgentEnvironment{} = agent_environment <- build.agent_environment,
         script when is_binary(script) <- script(build, agent_environment),
         true <- build_sha256(build, agent_environment, script) == build.setup_sha256 do
      advance(build, agent_environment, Sandboxes.get_sandbox_by_id(build.id))
    else
      _changed -> abandon(build)
    end
  end

  def advance(%DiskSnapshot{}), do: :ok

  defp advance(build, agent_environment, nil), do: create_builder(build, agent_environment)

  # A create that placement refused, or whose host disconnected while it
  # booted, leaves an errored row that never ran the script: replace it. So
  # does a builder archived before its command started: a deploy that stops
  # the step between create and command leaves the idle builder to be
  # archived before Oban runs the step again (2026-12).
  defp advance(build, agent_environment, %Sandbox{state: state} = sandbox) when state in [:error, :archived] do
    if Repo.get(SandboxCommand, build.id) do
      fail(build, sandbox, {:builder, state})
    else
      case Sandboxes.delete(sandbox) do
        {:ok, _deleted} -> create_builder(build, agent_environment)
        {:error, _reason} -> {:snooze, @retry_seconds}
      end
    end
  end

  defp advance(_build, _agent_environment, %Sandbox{state: state}) when state in [:creating, :resuming],
    do: {:snooze, @poll_seconds}

  defp advance(build, agent_environment, %Sandbox{state: state} = sandbox) when state in [:running, :paused] do
    RepositorySnapshotBuild.capture(build, sandbox)
    # Reading final output can resume a builder that idled before this poll.
    sandbox = Sandboxes.get_sandbox_by_id(build.id)

    case Repo.get(SandboxCommand, build.id) do
      nil -> start_command(build, agent_environment, sandbox)
      %SandboxCommand{status: :running} -> {:snooze, @poll_seconds}
      %SandboxCommand{status: :exited, exit_code: 0} -> save(build, sandbox)
      %SandboxCommand{} = command -> fail(build, sandbox, {command.status, command.exit_code})
    end
  end

  defp advance(build, _agent_environment, sandbox), do: fail(build, sandbox, {:builder, sandbox.state})

  defp create_builder(build, agent_environment) do
    # A Mac build takes the default macOS shape: the snapshot holds only disks.
    attrs =
      cond do
        mac_build?(build, agent_environment) ->
          %{
            agent_environment_id: agent_environment.id,
            platform: :darwin,
            template: build.template,
            workspace_gb: build.workspace_gb
          }

        orb_build?(build, agent_environment) ->
          {:ok, shape} = AmpOrbs.orb_type("linux")

          shape
          |> Map.take([:platform, :template, :vcpus, :memory_mb])
          |> Map.merge(%{agent_environment_id: agent_environment.id, workspace_gb: build.workspace_gb})

        true ->
          %{
            agent_environment_id: agent_environment.id,
            platform: agent_environment.platform,
            template: agent_environment.template,
            vcpus: agent_environment.vcpus,
            memory_mb: agent_environment.memory_mb,
            workspace_gb: agent_environment.workspace_gb
          }
      end

    case Sandboxes.create_sandbox(agent_environment.account, attrs, id: build.id) do
      {:ok, sandbox} -> start_command(build, agent_environment, sandbox)
      {:error, reason} when reason in @retryable_errors -> {:snooze, @retry_seconds}
      {:error, {:host_busy, _why}} -> {:snooze, @retry_seconds}
      {:error, reason} -> fail(build, Sandboxes.get_sandbox_by_id(build.id), reason)
    end
  end

  defp start_command(build, agent_environment, sandbox) do
    {url, git_env} = Repositories.clone(agent_environment.account, build.repository)
    path = clone_path(build, agent_environment, sandbox)

    env =
      agent_environment.account
      |> Sandboxes.tuist_env(sandbox)
      |> Map.put("GIT_TERMINAL_PROMPT", "0")

    # A Mac build's script signs in to Tuist as a session's does
    # (`CommandCredentials`, the CI preset on the account's cache), and the
    # build records the default branch's head it clones, which
    # `refresh_mac_snapshots/0` compares against.
    # An Orb build's prebuild compiles too, through the same cache grant.
    started_by =
      if mac_build?(build, agent_environment) or orb_build?(build, agent_environment), do: :snapshot_build

    if started_by, do: record_commit(build)

    case Commands.start(sandbox, %{
           id: build.id,
           started_by: started_by,
           command: "/bin/sh",
           args: [
             "-c",
             build_script(build, agent_environment, sandbox),
             "sh",
             path,
             url,
             script(build, agent_environment)
           ],
           env: env,
           secrets: git_env,
           cwd: "/",
           timeout_ms: @build_timeout_ms
         }) do
      {:ok, _command} ->
        RepositorySnapshotBuild.capture(build, sandbox)
        {:snooze, @poll_seconds}

      {:error, reason} when reason in @retryable_errors ->
        {:snooze, @retry_seconds}

      {:error, reason} ->
        if replace_builder?(reason, sandbox) do
          _ = Sandboxes.delete(sandbox)
          {:snooze, @retry_seconds}
        else
          fail(build, sandbox, reason)
        end
    end
  end

  # Builders whose first command could not start, having done nothing yet:
  # the next step places a new one. A Mac's idle pause can beat the first
  # command, and CI can take the slot it freed before the command resumes
  # it. A step rescued after its pod went away resumes the paused builder,
  # and the restored guest can fail the first exec (on 2026-12-14, "guest
  # returned no completion proof" 80 ms after the restore); a fresh
  # builder's failure fails the build.
  defp replace_builder?({:host_busy, _why}, _sandbox), do: true
  defp replace_builder?(reason, %Sandbox{state: :paused}) when is_binary(reason), do: true
  defp replace_builder?(_reason, _sandbox), do: false

  defp build_script(build, agent_environment, sandbox) do
    cond do
      mac_build?(build, agent_environment) -> @macos_sync_build_script
      sandbox.platform == :darwin -> @macos_build_script
      true -> @build_script
    end
  end

  # Where the runner keeps its clone, or for a Mac a session creates, where
  # `tuist sandbox sync` puts the session's worktree by default:
  # `$HOME/work/<name>`, the workspace's root.
  defp clone_path(build, agent_environment, sandbox) do
    cond do
      mac_build?(build, agent_environment) ->
        Path.join(Sandboxes.workspace(sandbox), build.repository |> String.split("/") |> List.last())

      orb_build?(build, agent_environment) ->
        @orb_checkout

      true ->
        Path.join([Sandboxes.workspace(sandbox), "claude-code" | String.split(build.repository, "/")])
    end
  end

  defp save(build, sandbox) do
    with {:ok, paused} <- paused(sandbox),
         {:ok, snapshot} <- DiskSnapshots.save_build(build, paused) do
      Logger.info("sandboxes: claude code repository snapshot saved",
        disk_snapshot_id: snapshot.id,
        agent_environment_id: build.agent_environment_id,
        repository: build.repository,
        node: snapshot.node_name
      )

      _ = Sandboxes.delete(paused)
      :ok
    else
      # The builder's node has no disk for the snapshot yet. The paused
      # builder keeps the finished work while the archive tier frees room
      # there, as it does for a new sandbox; `DiskSnapshots.delete_expired/0`
      # bounds the wait.
      {:error, :no_capacity} ->
        Archives.make_node_room([sandbox.node_name])
        {:snooze, @retry_seconds}

      {:error, reason} ->
        fail(build, sandbox, {:save, reason})
    end
  end

  # Every pause syncs the guest's disks. The builder pauses by itself once
  # its command ended and it is idle.
  defp paused(%Sandbox{state: :paused} = sandbox), do: {:ok, sandbox}

  defp paused(sandbox) do
    case Sandboxes.pause(sandbox) do
      {:error, {:invalid_state, :paused}} -> {:ok, Sandboxes.get_sandbox_by_id(sandbox.id)}
      result -> result
    end
  end

  # The output tail is logged so a failing script can be fixed; the setup
  # environment holds no credential, and git never prints the token.
  defp fail(build, sandbox, reason) do
    RepositorySnapshotBuild.capture(build, sandbox)

    Logger.warning("sandboxes: claude code repository snapshot build failed",
      disk_snapshot_id: build.id,
      agent_environment_id: build.agent_environment_id,
      repository: build.repository,
      reason: inspect(reason),
      stderr: output_tail(sandbox, build.id, reason)
    )

    :ok = DiskSnapshots.fail_build(build, inspect(reason))
    _ = if sandbox, do: Sandboxes.delete(sandbox)
    :ok
  end

  defp output_tail(%Sandbox{} = sandbox, id, {status, _exit_code}) when status in [:exited, :timed_out] do
    case Sandboxes.exec(
           sandbox,
           [
             "/bin/sh",
             "-c",
             ~S|d="$HOME/.cache/tuist/commands/$1"; tail -c 2000 "$d/stderr"; tail -c 2000 "$d/stdout"|,
             "sh",
             id
           ],
           timeout_ms: 10_000
         ) do
      {:ok, %{stdout: output}} -> output
      {:error, _reason} -> nil
    end
  end

  defp output_tail(_sandbox, _id, _reason), do: nil

  defp abandon(build) do
    RepositorySnapshotBuild.capture(build, Sandboxes.get_sandbox_by_id(build.id))
    RepositorySnapshotBuild.finish(build.id, "cancelled", error_message: "Environment or setup script changed.")
    _ = with %Sandbox{} = sandbox <- Sandboxes.get_sandbox_by_id(build.id), do: Sandboxes.delete(sandbox)
    _ = DiskSnapshots.delete(build)
    :ok
  end
end
