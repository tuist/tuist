defmodule Tuist.Sandboxes.RepositoryBoot do
  @moduledoc """
  What a Mac created for a repository with a committed sandbox setup
  (`Tuist.Sandboxes.RepositorySetups`) runs before its commands.

  At create, `start/4` starts the Mac's setup command with the sandbox's own
  ID, signed in to the account's cache for the Mac's creator
  (`{:repository_mac, created_by}`, see `Tuist.Sandboxes.CommandCredentials`,
  which gives a Mac the `create_sandbox` MCP tool creates for a user the CI
  grant its snapshot's build has). It writes the repository's `boot` to
  `$HOME/.tuist-sandbox/boot`. A Mac that booted without the repository's
  snapshot also clones the default branch to `$HOME/work/<name>`, where the
  snapshot would have it, with a token minted for that repository's
  contents alone (`Router.credentials/3`) and dropped before `prebuild`
  runs, runs `prebuild` there and records the clone as a snapshot build
  does, so the first `tuist sandbox sync` sends only what differs from its
  commit. `prebuild` is the same script a snapshot build runs, without
  `TUIST_SANDBOX_SNAPSHOT`. The setup command then runs `boot`, as below,
  so it usually ends before the session's first command.
  Only a github.com repository is cloned that way: a GitLab project's
  credential is the account's long-lived API token, which never enters a
  member's Mac (`Repositories.member_clone?/1`), so such a Mac starts with
  no checkout until `tuist sandbox sync` sends one.

  Every later command on a Mac (`Tuist.Sandboxes.Commands`, which `tuist
  sandbox sync` also is) runs `wait_script/1` first. `Commands.start/2`
  answers only once a command's directory holds its pid, so a command
  started after the create always finds the setup command's. It waits for
  that command, with its output on the command's stderr, then runs `boot`
  if no command has run it since the guest booted (`kern.boottime`), in the
  command's environment, for at most two minutes. The first command after a
  run shows its output on stderr, read from a file once `boot` ends, so a
  process it leaves running holds no pipe of the command open. A paused Mac
  keeps its memory, so only a cold boot, such as a restore from an archive,
  runs `boot` again, on its first command. A Mac without a setup command
  skips all of it.
  """
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Repositories
  alias Tuist.Sandboxes.Router
  alias Tuist.Sandboxes.Sandbox

  @boot_timeout_seconds 120
  @prebuild_timeout_ms to_timeout(hour: 1)

  @setup_script """
  set -eu
  exec 2>&1
  path=$1 url=$2 prebuild=$3 boot=$4
  dir="$HOME/.tuist-sandbox"
  mkdir -p "$dir"
  if [ -n "$boot" ]; then
    printf 'cd %q || exit 1\\nexec ./%s\\n' "$path" "$boot" > "$dir/boot.tmp"
    printf '%s' "$path" > "$dir/checkout"
    mv "$dir/boot.tmp" "$dir/boot"
  fi
  unset GIT_TERMINAL_PROMPT
  """

  # A Mac that booted without the repository's snapshot clones the default
  # branch and runs `prebuild` in it, then records the clone
  # (`ClaudeCodeSnapshots.record_clone_script/0`).
  @clone_script """
  echo "No ready snapshot was available, so this Mac clones the repository and runs its prebuild."
  if [ ! -e "$path" ]; then
    mkdir -p "$(dirname "$path")"
    # GitHub resets the odd clone mid-transfer (curl 56 on production,
    # 2026-12-02), and the Mac then has no checkout at all.
    for attempt in 1 2 3; do
      rm -rf "$path.sbx-clone"
      git clone --quiet "$url" "$path.sbx-clone" && break
      [ "$attempt" -lt 3 ] || exit 1
      echo "Cloning failed; retrying in $((attempt * 5)) s." >&2
      sleep $((attempt * 5))
    done
    mv "$path.sbx-clone" "$path"
  fi
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
  cd "$path"
  # The command's login shell already set the environment; another login would
  # reorder PATH (`ClaudeCodeSnapshots`' macOS build script explains why).
  if [ -n "$prebuild" ]; then /bin/bash -c 'exec ./"$1"' prebuild "$prebuild"; fi
  """

  # Runs `boot` once per guest boot (`kern.boottime`), under a lock, with its
  # output in `boot.log`, for at most #{@boot_timeout_seconds} seconds. The
  # setup command runs it as soon as the Mac is created, so the session's
  # first command rarely waits for it: on a tuist/tuist Mac its `mise install`
  # runs `tuist setup`, the first `tuist` since the boot, which made the first
  # command take 5-8 s instead of under 1 s (production, 2026-12-11). A
  # command runs it when no setup did, such as after a later cold boot.
  @run_boot_function """
  __tuist_sandbox_boot() {
    local dir="$HOME/.tuist-sandbox" booted holder code i=0
    [ -f "$dir/boot" ] || return 0
    # No checkout yet (a failed clone, before the client syncs one): try
    # again on a later command rather than spend this boot's run.
    [ -d "$(cat "$dir/checkout" 2> /dev/null)" ] || return 0
    booted=$(sysctl -n kern.boottime 2> /dev/null | sed -E 's/^[{] sec = ([0-9]+),.*/\\1/')
    [ "$(cat "$dir/booted" 2> /dev/null)" != "$booted" ] || return 0
    until mkdir "$dir/boot.lock" 2> /dev/null; do
      holder=$(cat "$dir/boot.lock/pid" 2> /dev/null) || holder=
      if [ -n "$holder" ] && ! kill -0 "$holder" 2> /dev/null; then rm -rf "$dir/boot.lock"; continue; fi
      i=$((i + 1)); [ "$i" -le #{@boot_timeout_seconds + 10} ] || return 0
      sleep 1
    done
    echo $$ > "$dir/boot.lock/pid"
    if [ "$(cat "$dir/booted" 2> /dev/null)" != "$booted" ]; then
      code=0
      perl -e 'alarm shift; exec @ARGV or die "exec: $!"' #{@boot_timeout_seconds} /bin/bash -l "$dir/boot" < /dev/null > "$dir/boot.log" 2>&1 || code=$?
      [ "$code" = 0 ] || echo "The repository's boot script failed (exit $code); its output is in $dir/boot.log." >> "$dir/boot.log"
      printf '%s' "$booted" > "$dir/booted"
    fi
    rm -rf "$dir/boot.lock"
  }
  """

  @doc """
  The shell code a command on `sandbox` runs before its own: links the Metal
  toolchain where Xcode finds it at the same path on every boot
  (`ClaudeCodeSnapshots.link_metal_toolchain_script/0`), waits for the Mac's
  setup command, then runs `boot` once per guest boot.
  """
  def wait_script(%Sandbox{id: id}) do
    ClaudeCodeSnapshots.link_metal_toolchain_script() <> wait_setup_script(id)
  end

  defp wait_setup_script(id) do
    @run_boot_function <>
      """
      __tuist_sandbox_setup() {
        local d="$HOME/.cache/tuist/commands/#{id}" dir="$HOME/.tuist-sandbox" pid tail code booted
        [ -d "$d" ] || return 0
        pid=$(cat "$d/pid" 2> /dev/null) || pid=
        if [ ! -e "$d/exit_code" ] && [ -n "$pid" ] && ps -p "$pid" -o args= 2> /dev/null | grep -qF "$d"; then
          echo "Waiting for this Mac's setup:" >&2
          tail -n +1 -f "$d/stdout" >&2 &
          tail=$!
          # Whole seconds here cost a claimed Mac's first command up to 2 s.
          while [ ! -e "$d/exit_code" ] && kill -0 "$pid" 2> /dev/null; do sleep 0.1; done
          sleep 0.2; kill "$tail" 2> /dev/null; wait "$tail" 2> /dev/null
        fi
        code=$(cat "$d/exit_code" 2> /dev/null) || code=
        [ -z "$code" ] || [ "$code" = 0 ] || echo "This Mac's setup failed (exit $code); its output is in $d/stdout." >&2
        __tuist_sandbox_boot
        # The first command after the boot ran shows its output, whichever
        # command ran it.
        booted=$(sysctl -n kern.boottime 2> /dev/null | sed -E 's/^[{] sec = ([0-9]+),.*/\\1/')
        if [ "$(cat "$dir/booted" 2> /dev/null)" = "$booted" ] && [ "$(cat "$dir/boot.shown" 2> /dev/null)" != "$booted" ]; then
          printf '%s' "$booted" > "$dir/boot.shown"
          echo "The repository's boot script ran:" >&2
          cat "$dir/boot.log" >&2
        fi
      }
      __tuist_sandbox_setup
      unset -f __tuist_sandbox_setup __tuist_sandbox_boot
      """
  end

  @doc """
  Starts the setup command of a Mac created from `source` (a
  `ClaudeCodeSnapshots.mac_source/3` with a `config`) for `account`.
  Answers what `Commands.start/2` does, or `:ok` when there is
  nothing to run: a Mac that booted from the snapshot, for a repository
  without `boot`.
  """
  def start(
        account,
        %Sandbox{platform: :darwin} = sandbox,
        %{config: %{} = config, repository: repository} = source,
        created_by
      ) do
    clone? = is_nil(source.snapshot) and Repositories.member_clone?(repository)

    if clone? or config.boot do
      Commands.start(sandbox, setup_params(account, sandbox, repository, config, clone?, created_by))
    else
      :ok
    end
  end

  def start(_account, _sandbox, _source, _created_by), do: :ok

  defp setup_params(account, sandbox, repository, config, clone?, created_by) do
    {url, git_env} =
      if clone? do
        url = "https://github.com/" <> repository
        {git_env, _secret} = Router.credentials(account, url, :account)
        {url, git_env}
      else
        {"", %{}}
      end

    {clone, prebuild} =
      if clone?, do: {@clone_script <> ClaudeCodeSnapshots.record_clone_script(), config.prebuild}, else: {"", nil}

    %{
      id: sandbox.id,
      command: "/bin/bash",
      args: [
        "-c",
        ClaudeCodeSnapshots.link_metal_toolchain_script() <>
          @setup_script <> clone <> @run_boot_function <> "__tuist_sandbox_boot\n",
        "setup",
        Path.join(Sandboxes.workspace(sandbox), repository |> String.split("/") |> List.last()),
        url,
        prebuild || "",
        config.boot || ""
      ],
      env: Map.put(git_env, "GIT_TERMINAL_PROMPT", "0"),
      cwd: "/",
      timeout_ms: @prebuild_timeout_ms,
      started_by: {:repository_mac, created_by}
    }
  end
end
