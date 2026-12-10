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
  `TUIST_SANDBOX_SNAPSHOT`.
  Only a github.com repository is cloned that way: a GitLab project's
  credential is the account's long-lived API token, which never enters a
  member's Mac (`Repositories.member_clone?/1`), so such a Mac starts with
  no checkout until `tuist sandbox sync` sends one.

  Every later command on a Mac (`Tuist.Sandboxes.Commands`, which `tuist
  sandbox sync` also is) runs `wait_script/1` first. `Commands.start/2`
  answers only once a command's directory holds its pid, so a command
  started after the create always finds the setup command's. It waits for
  that command, with its output on the command's stderr, then runs `boot`
  once per guest boot (`kern.boottime`), in the command's environment, so as
  the person running it, for at most two minutes. Its output goes to the
  command's stderr once it ends, so a process it leaves running holds no
  pipe of the command open. A paused Mac keeps its memory, so only a cold
  boot, such as a restore from an archive, runs `boot` again. A Mac without
  a setup command skips all of it.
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
  path=$1 url=$2 clone=$3 prebuild=$4 boot=$5
  dir="$HOME/.tuist-sandbox"
  mkdir -p "$dir"
  if [ -n "$boot" ]; then
    printf 'cd %q || exit 1\\nexec ./%s\\n' "$path" "$boot" > "$dir/boot.tmp"
    printf '%s' "$path" > "$dir/checkout"
    mv "$dir/boot.tmp" "$dir/boot"
  fi
  [ "$clone" = 1 ] || exit 0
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
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_TERMINAL_PROMPT
  cd "$path"
  # The command's login shell already set the environment; another login would
  # reorder PATH (`ClaudeCodeSnapshots`' macOS build script explains why).
  if [ -n "$prebuild" ]; then /bin/bash -c 'exec ./"$1"' prebuild "$prebuild"; fi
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
    """
    __tuist_sandbox_setup() {
      local d="$HOME/.cache/tuist/commands/#{id}" dir="$HOME/.tuist-sandbox" pid tail code booted holder i=0
      [ -d "$d" ] || return 0
      pid=$(cat "$d/pid" 2> /dev/null) || pid=
      if [ ! -e "$d/exit_code" ] && [ -n "$pid" ] && ps -p "$pid" -o args= 2> /dev/null | grep -qF "$d"; then
        echo "Waiting for this Mac's setup, which runs the repository's prebuild because no ready snapshot was available:" >&2
        tail -n +1 -f "$d/stdout" >&2 &
        tail=$!
        while [ ! -e "$d/exit_code" ] && kill -0 "$pid" 2> /dev/null; do sleep 1; done
        sleep 1; kill "$tail" 2> /dev/null; wait "$tail" 2> /dev/null
      fi
      code=$(cat "$d/exit_code" 2> /dev/null) || code=
      [ -z "$code" ] || [ "$code" = 0 ] || echo "This Mac's setup failed (exit $code); its output is in $d/stdout." >&2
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
        echo "Running the repository's boot script:" >&2
        perl -e 'alarm shift; exec @ARGV or die "exec: $!"' #{@boot_timeout_seconds} /bin/bash -l "$dir/boot" < /dev/null > "$dir/boot.log" 2>&1
        code=$?
        cat "$dir/boot.log" >&2
        [ "$code" = 0 ] || echo "The repository's boot script failed (exit $code); its output is in $dir/boot.log." >&2
        printf '%s' "$booted" > "$dir/booted"
      fi
      rm -rf "$dir/boot.lock"
    }
    __tuist_sandbox_setup
    unset -f __tuist_sandbox_setup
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

    {record, flag, prebuild} =
      if clone?, do: {ClaudeCodeSnapshots.record_clone_script(), "1", config.prebuild}, else: {"", "0", nil}

    %{
      id: sandbox.id,
      command: "/bin/bash",
      args: [
        "-c",
        ClaudeCodeSnapshots.link_metal_toolchain_script() <> @setup_script <> record,
        "setup",
        Path.join(Sandboxes.workspace(sandbox), repository |> String.split("/") |> List.last()),
        url,
        flag,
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
