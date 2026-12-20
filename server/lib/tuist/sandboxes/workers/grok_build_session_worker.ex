defmodule Tuist.Sandboxes.Workers.GrokBuildSessionWorker do
  @moduledoc """
  Runs one claimed Grok Build agent in a sandbox, in phases:

    * `start` creates the agent's sandbox, or resumes the one Tuist paused
      while the agent was idle, even under a new claim, and starts Grok
      Build's pool worker, `cursor-agent worker`, in it with a session token
      that serves only this claim (`worker_script/0`).
    * `watch` checks every 30 seconds that the sandbox and its worker run and
      the agent is not archived, and keeps the sandbox's lifetime an hour
      ahead, so a sandbox whose watcher stopped pauses within the hour.
    * `finish` runs after the worker exits. An archived agent's sandbox is
      deleted. A worker that stopped mid-turn is started again with a fresh
      session token. Any other sandbox is paused and its claim kept, so the
      agent's next follow-up wakes it with its files (`GrokBuildPollWorker`).
      A worker that fails within minutes of starting ends the waiting turn
      with its error instead, so a broken setup does not wake and fail
      forever.
    * `sweep` deletes the paused sandboxes of agents archived while paused.
    * `cleanup` deletes every sandbox a disconnected integration left and
      frees the claims it held.

  Only a sandbox the current claim created is deleted when its worker
  fails; one that held the agent's files before is paused again.
  """
  use Oban.Worker,
    queue: :grok_build,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:integration_id, :agent_id, :phase],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.GrokBuild.Client
  alias Tuist.Sandboxes.GrokBuildIntegration
  alias Tuist.Sandboxes.GrokBuildIntegrations
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @lifetime_seconds 3600
  # Extend once the sandbox has less than this left.
  @extend_below_seconds 2400
  @watch_seconds 30
  # The worker stays connected this long after a turn for follow-ups, then
  # exits and its sandbox pauses.
  @idle_release_seconds 600
  # A worker that exits with an error sooner than this after its start
  # failed to set up rather than crashed mid-session.
  @early_exit_ms 300_000

  # Downloads the latest `cursor-agent` the vendor's installer names for the
  # guest's platform, unless the guest has it, and verifies the archive
  # against the SHA-256 published beside it. Then writes the claim's session
  # token to a file only the guest user reads, and runs the pool worker under
  # the claim's worker ID from `~/grok`, an any-repo directory where the
  # worker clones the agent's repositories. Tuist's variables stay, so the
  # agent's `tuist` commands reach the account.
  @worker_script ~S"""
  set -euo pipefail
  umask 077
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) platform=linux/x64 ;;
    Linux-aarch64) platform=linux/arm64 ;;
    Darwin-arm64) platform=darwin/arm64 ;;
    *) echo "Grok Build publishes no cursor-agent for $(uname -s) $(uname -m)." >&2; exit 2 ;;
  esac
  installer="$(curl -fsSL --retry 3 https://cursor.com/install)"
  version="$(printf '%s\n' "$installer" | grep -m 1 -oE 'downloads\.cursor\.com/lab/[0-9][0-9.]*-[0-9a-f]+/' | cut -d/ -f3 || true)"
  if [ -z "$version" ]; then
    echo "Could not find the latest cursor-agent in Grok Build's installer." >&2
    exit 3
  fi
  versions="$HOME/.local/share/cursor-agent/versions"
  agent="$versions/$version/cursor-agent"
  if [ ! -x "$agent" ]; then
    url="https://downloads.cursor.com/lab/$version/$platform/agent-cli-package.tar.gz"
    mkdir -p "$versions"
    tmp="$(mktemp -d "$versions/.download.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 "$url" -o "$tmp/package.tar.gz"
    expected="$(curl -fsSL --retry 3 "$url.sha256" | awk '{print $1}')"
    actual="$( (sha256sum "$tmp/package.tar.gz" 2>/dev/null || shasum -a 256 "$tmp/package.tar.gz") | awk '{print $1}')"
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
      echo "cursor-agent $version failed its checksum." >&2
      exit 3
    fi
    mkdir "$tmp/package"
    tar --strip-components=1 -xzf "$tmp/package.tar.gz" -C "$tmp/package"
    rm -rf "$versions/$version"
    mv "$tmp/package" "$versions/$version"
    rm -rf "$tmp"
    trap - EXIT
  fi
  state="$HOME/.grok-build"
  mkdir -p "$state" "$HOME/grok"
  printf '%s' "$GROK_BUILD_SESSION_TOKEN" > "$state/token"
  unset GROK_BUILD_SESSION_TOKEN
  export CURSOR_AGENT_WORKER_ID="$GROK_BUILD_WORKER_ID"
  cd "$HOME/grok"
  exec "$agent" worker \
    --pool "$GROK_BUILD_POOL" \
    --worker-dir "$HOME/grok" \
    --clone-git-repos \
    --idle-release-timeout "$GROK_BUILD_IDLE_RELEASE_SECONDS" \
    --auth-token-file "$state/token" \
    start
  """

  def worker_script, do: @worker_script

  # Oban's default backoff grows exponentially; a sandbox's lifetime is
  # short, so a failed check waits ten seconds per attempt that ran to an
  # error. Snoozes spend no attempt.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: attempt * 10

  @doc "A worker ID for a new claim, which tells Tuist's workers apart from the team's others."
  def new_worker_id(%GrokBuildIntegration{id: id}),
    do: "tuist-#{id}-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  def own_worker?(%GrokBuildIntegration{id: id}, worker_id) when is_binary(worker_id),
    do: String.starts_with?(worker_id, "tuist-#{id}-")

  def own_worker?(_integration, _worker_id), do: false

  @doc "The job that starts or wakes a claimed agent. The session token travels encrypted."
  def new_start(%GrokBuildIntegration{id: integration_id}, agent_id, worker_id, pool, token) do
    {:ok, ciphertext} = Tuist.Vault.encrypt(token)

    new(%{
      phase: "start",
      integration_id: integration_id,
      agent_id: agent_id,
      worker_id: worker_id,
      pool: pool,
      session_token: Base.encode64(ciphertext)
    })
  end

  @doc """
  The job that deletes a disconnected integration's sandboxes, paused ones
  included, and frees the claims of `agent_ids`, ending their waiting turns.
  The key it frees them with, which the integration no longer holds, travels
  encrypted.
  """
  def new_cleanup(%GrokBuildIntegration{id: integration_id}, nil, _agent_ids),
    do: new(%{phase: "cleanup", integration_id: integration_id, agent_id: nil})

  def new_cleanup(%GrokBuildIntegration{id: integration_id}, key, agent_ids) do
    {:ok, ciphertext} = Tuist.Vault.encrypt(key)

    new(%{
      phase: "cleanup",
      integration_id: integration_id,
      agent_id: nil,
      agent_ids: agent_ids,
      api_key: Base.encode64(ciphertext)
    })
  end

  @doc "The job that deletes the paused sandboxes of the integration's archived agents."
  def new_sweep(%GrokBuildIntegration{id: integration_id}),
    do: new(%{phase: "sweep", integration_id: integration_id, agent_id: nil})

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"phase" => "cleanup", "integration_id" => integration_id} = args}) do
    case GrokBuildIntegrations.get_by_id(integration_id) do
      %GrokBuildIntegration{enabled: false} = integration ->
        deleted =
          integration
          |> GrokBuildIntegrations.sandboxes()
          |> Enum.map(&stop_and_delete(&1, nil))
          |> Enum.find(:ok, &match?({:error, _}, &1))

        free_claims(args)

        case deleted do
          {:error, reason} -> {:error, reason}
          _ -> :ok
        end

      # Gone with its account, or connected again since.
      _ ->
        :ok
    end
  end

  def perform(%Oban.Job{args: %{"phase" => phase, "integration_id" => integration_id} = args}) do
    case GrokBuildIntegrations.get_by_id(integration_id) do
      %GrokBuildIntegration{enabled: true, api_key: key} = integration when is_binary(key) ->
        run(phase, integration, args)

      # Disconnected: nothing may run on the account's behalf any more.
      _ ->
        args |> agent_sandbox(integration_id) |> stop_and_delete(args["command_id"])
        :ok
    end
  end

  defp run("start", integration, %{"agent_id" => agent_id} = args) do
    case start(integration, args) do
      {:ok, sandbox, command, created?} ->
        Logger.info("sandboxes: grok build agent started", agent_id: agent_id, sandbox_id: sandbox.id)

        {:ok, _job} =
          args
          |> Map.take(["integration_id", "agent_id", "worker_id", "pool"])
          |> Map.merge(%{
            "phase" => "watch",
            "sandbox_id" => sandbox.id,
            "command_id" => command.id,
            "created" => created?,
            "started_at_ms" => System.system_time(:millisecond)
          })
          |> new(schedule_in: @watch_seconds)
          |> Oban.insert()

        :ok

      # `start` left the sandbox as the claim found it: none, or paused with
      # the agent's files for its next claim.
      {:error, reason} ->
        Logger.warning("sandboxes: grok build agent could not start", agent_id: agent_id, reason: inspect(reason))

        _ =
          Client.fail(
            integration.api_key,
            agent_id,
            "Tuist could not start a sandbox for this agent: #{describe(reason)}"
          )

        :ok
    end
  end

  defp run("watch", integration, %{"agent_id" => agent_id, "sandbox_id" => sandbox_id} = args) do
    case Sandboxes.get_sandbox_by_id(sandbox_id) do
      nil ->
        _ = Client.release(integration.api_key, agent_id)
        :ok

      sandbox ->
        cond do
          agent_status(integration, agent_id) == "ARCHIVED" ->
            _ = Commands.cancel(sandbox, args["command_id"])
            finish(args)

          # Failed, paused or deleted under the worker: nothing runs it any more.
          sandbox.state != :running ->
            finish(args)

          not worker_running?(sandbox, args["command_id"]) ->
            finish(args)

          true ->
            keep_alive(sandbox)
            {:snooze, @watch_seconds}
        end
    end
  end

  defp run("finish", integration, %{"agent_id" => agent_id} = args) do
    sandbox = agent_sandbox(args, integration.id)
    status = agent_status(integration, agent_id)

    cond do
      status == "ARCHIVED" ->
        stop_and_delete(sandbox, nil)
        _ = Client.release(integration.api_key, agent_id)
        :ok

      message = early_failure(sandbox, args) ->
        drop(sandbox, args)
        _ = Client.fail(integration.api_key, agent_id, message)
        :ok

      # The worker stopped while the agent works, such as a crash mid-turn.
      # Grok Build waits for the claimed worker, so start it again; one that
      # stops right away ends the turn instead of looping.
      status == "ACTIVE" and ran_long?(args) ->
        restart(integration, sandbox, args)

      status == "ACTIVE" ->
        drop(sandbox, args)
        _ = Client.fail(integration.api_key, agent_id, "The Grok Build worker in Tuist's sandbox stopped.")
        :ok

      # Idle, or Grok Build can't say: keep the files and the claim. A
      # follow-up wakes the sandbox; a sandbox no follow-up wakes goes with
      # the paused-sandbox retention.
      true ->
        pause(sandbox)
        :ok
    end
  end

  defp run("sweep", integration, _args) do
    integration
    |> GrokBuildIntegrations.sandboxes()
    |> Enum.filter(&(&1.state in [:paused, :archived]))
    |> Enum.each(fn sandbox ->
      if agent_status(integration, sandbox.grok_build_agent_id) == "ARCHIVED" do
        _ = Sandboxes.delete(sandbox)
        _ = Client.release(integration.api_key, sandbox.grok_build_agent_id)
      end
    end)
  end

  defp restart(integration, sandbox, %{"agent_id" => agent_id, "worker_id" => worker_id, "pool" => pool}) do
    case Client.session_token(integration.api_key, agent_id, worker_id) do
      {:ok, token} ->
        Logger.info("sandboxes: grok build worker stopped mid-turn, starting it again", agent_id: agent_id)
        {:ok, _job} = integration |> new_start(agent_id, worker_id, pool, token) |> Oban.insert()
        :ok

      {:error, reason} ->
        pause(sandbox)
        _ = Client.fail(integration.api_key, agent_id, "The Grok Build worker in Tuist's sandbox stopped.")
        Logger.warning("sandboxes: grok build worker could not restart", agent_id: agent_id, reason: inspect(reason))
        :ok
    end
  end

  # Watches from before the worker ID travelled with them can't restart.
  defp restart(integration, sandbox, args) do
    pause(sandbox)
    _ = Client.fail(integration.api_key, args["agent_id"], "The Grok Build worker in Tuist's sandbox stopped.")
    :ok
  end

  defp ran_long?(%{"started_at_ms" => started}) when is_integer(started),
    do: System.system_time(:millisecond) - started >= @early_exit_ms

  defp ran_long?(_args), do: false

  # A sandbox this claim created holds nothing worth keeping when its worker
  # fails; one that held the agent's files before keeps them, paused.
  defp drop(sandbox, %{"created" => true}), do: stop_and_delete(sandbox, nil)
  defp drop(sandbox, _args), do: pause(sandbox)

  defp pause(%Sandbox{state: :running} = sandbox), do: Sandboxes.pause(sandbox)
  defp pause(_sandbox), do: :ok

  defp free_claims(%{"api_key" => encoded, "agent_ids" => agent_ids}) when is_list(agent_ids) do
    with {:ok, ciphertext} <- Base.decode64(encoded),
         {:ok, key} <- Tuist.Vault.decrypt(ciphertext) do
      Enum.each(agent_ids, &Client.fail(key, &1, "Grok Build was disconnected from Tuist."))
    end
  end

  defp free_claims(_args), do: :ok

  defp agent_status(integration, agent_id) do
    case Client.agent_status(integration.api_key, agent_id) do
      {:ok, status} -> status
      {:error, _} -> "UNKNOWN"
    end
  end

  defp finish(args) do
    {:ok, _job} = args |> Map.put("phase", "finish") |> new() |> Oban.insert()
    :ok
  end

  # The worker's last error when it exited with one soon after its start,
  # such as when the team does not allow SCM token minting.
  defp early_failure(%Sandbox{state: :running} = sandbox, %{"command_id" => command_id, "started_at_ms" => started})
       when is_binary(command_id) and is_integer(started) do
    with true <- System.system_time(:millisecond) - started < @early_exit_ms,
         {:ok, %{exit_code: code, stderr_size: size}} when is_integer(code) and code != 0 <-
           Commands.read(sandbox, command_id, max_bytes: 0),
         {:ok, %{stderr: stderr}} <-
           Commands.read(sandbox, command_id, stderr_offset: max(size - 400, 0), max_bytes: 400) do
      detail = stderr |> String.split("\n", trim: true) |> List.last()

      "The Grok Build worker in Tuist's sandbox exited with status #{code}" <>
        if(detail, do: ": " <> String.trim(detail), else: ".")
    else
      _ -> nil
    end
  end

  defp early_failure(_sandbox, _args), do: nil

  # Starts the worker in the agent's sandbox: the one that holds its files,
  # else a new one. A sandbox this start created is deleted when the worker
  # can't start, and a resumed one paused again, so nothing keeps running
  # without a watch and the agent's files stay for its next claim.
  defp start(integration, args) do
    with {:ok, token} <- session_token(args),
         {:ok, sandbox, created?} <- sandbox(integration, args) do
      case start_worker(sandbox, args, token) do
        {:ok, command} ->
          {:ok, sandbox, command, created?}

        {:error, reason} ->
          _ = if created?, do: Sandboxes.delete(sandbox), else: Sandboxes.pause(sandbox)
          {:error, reason}
      end
    end
  end

  defp session_token(args) do
    with {:ok, ciphertext} <- Base.decode64(args["session_token"] || ""),
         {:ok, token} <- Tuist.Vault.decrypt(ciphertext) do
      {:ok, token}
    else
      _ -> {:error, :invalid_session_token}
    end
  end

  # The agent's sandbox with its files, resumed, or a new one, and whether
  # this start created it. A sandbox an earlier claim of the agent left, such
  # as after a failed wake sent the agent back to the queue, moves to this
  # claim's worker ID, so the agent keeps its files across claims.
  defp sandbox(integration, %{"agent_id" => agent_id, "worker_id" => worker_id, "pool" => pool} = args) do
    case agent_sandbox(args, integration.id) do
      # A failed sandbox holds the agent's name: delete it and start over.
      %Sandbox{state: :error} = sandbox ->
        with {:ok, _deleted} <- Sandboxes.delete(sandbox), do: sandbox(integration, args)

      %Sandbox{} = sandbox ->
        with {:ok, sandbox} <- assign_worker(sandbox, worker_id),
             {:ok, running} <- Sandboxes.ensure_running(sandbox) do
          _ = Sandboxes.extend(running, @lifetime_seconds)
          {:ok, running, false}
        end

      nil ->
        account = Repo.get!(Account, integration.account_id)

        # A refused create leaves no error row behind for the next start.
        with {:ok, created} <-
               Sandboxes.create_sandbox(account, create_attrs(integration, agent_id, worker_id, pool),
                 capacity_wait_ms: 30_000,
                 discard_refused: true
               ),
             do: {:ok, created, true}
    end
  end

  defp assign_worker(%Sandbox{grok_build_worker_id: worker_id} = sandbox, worker_id), do: {:ok, sandbox}

  defp assign_worker(sandbox, worker_id),
    do: sandbox |> Ecto.Changeset.change(grok_build_worker_id: worker_id) |> Repo.update()

  def create_attrs(integration, agent_id, worker_id, pool) do
    base = %{
      name: sandbox_name(agent_id),
      labels: %{"grok-build-agent" => String.slice(agent_id, 0, 63)},
      lifetime_seconds: @lifetime_seconds,
      grok_build_integration_id: integration.id,
      grok_build_agent_id: agent_id,
      grok_build_worker_id: worker_id
    }

    case GrokBuildIntegrations.platform(pool) do
      :darwin -> Map.merge(base, %{platform: :darwin, xcode_version: integration.xcode_version})
      :linux -> Map.put(base, :platform, :linux)
    end
  end

  def sandbox_name(agent_id) do
    slug =
      agent_id
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9._-]+/, "-")
      |> String.replace(~r/^[^a-z0-9]+/, "")

    String.slice("grok-build-" <> slug, 0, 128)
  end

  defp agent_sandbox(%{"agent_id" => agent_id}, integration_id) when is_binary(agent_id) do
    Repo.one(
      from(s in Sandbox,
        where:
          s.grok_build_integration_id == ^integration_id and s.grok_build_agent_id == ^agent_id and
            s.state != :deleted
      )
    )
  end

  defp agent_sandbox(_args, _integration_id), do: nil

  defp start_worker(sandbox, args, token) do
    account = Repo.get!(Account, sandbox.account_id)

    env =
      account
      |> Sandboxes.tuist_env(sandbox)
      |> Map.merge(%{
        "GROK_BUILD_SESSION_TOKEN" => token,
        "GROK_BUILD_WORKER_ID" => args["worker_id"],
        "GROK_BUILD_POOL" => args["pool"],
        "GROK_BUILD_IDLE_RELEASE_SECONDS" => Integer.to_string(@idle_release_seconds)
      })

    Commands.start(sandbox, %{command: @worker_script, env: env})
  end

  defp worker_running?(sandbox, command_id) do
    case Commands.read(sandbox, command_id, max_bytes: 0) do
      {:ok, %{status: status}} -> status == "running"
      {:error, :not_found} -> false
      # A transient error reading the guest: check again.
      {:error, _} -> true
    end
  end

  defp keep_alive(%Sandbox{expires_at: %DateTime{} = expires_at} = sandbox) do
    if DateTime.diff(expires_at, DateTime.utc_now()) < @extend_below_seconds,
      do: Sandboxes.extend(sandbox, @lifetime_seconds)
  end

  defp keep_alive(_sandbox), do: :ok

  defp stop_and_delete(nil, _command_id), do: :ok

  defp stop_and_delete(sandbox, command_id) do
    if command_id && sandbox.state == :running, do: Commands.cancel(sandbox, command_id)
    Sandboxes.delete(sandbox)
  end

  defp describe(:no_capacity), do: "no machine is free right now. Try again in a few minutes."
  defp describe(:fleet_busy), do: "no machine is free right now. Try again in a few minutes."
  defp describe(:allowance_exhausted), do: "the Tuist account has used its free sandbox minutes."
  defp describe({:platform_not_enabled, platform}), do: "#{platform} sandboxes are not enabled for the Tuist account."
  defp describe({:unserved_xcode_version, version}), do: "Xcode #{version} is not available."
  defp describe(%Ecto.Changeset{} = changeset), do: inspect(changeset.errors)
  defp describe(reason), do: inspect(reason)
end
