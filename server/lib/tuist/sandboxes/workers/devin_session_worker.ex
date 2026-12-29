defmodule Tuist.Sandboxes.Workers.DevinSessionWorker do
  @moduledoc """
  Runs one claimed Devin session in a sandbox, in three phases:

    * `start` creates the session's sandbox, or resumes the one a suspended
      session left, and starts Devin's worker, `devin-remote serve`, in it
      with the claim's connect token (`remote_script/0`).
    * `watch` checks every 30 seconds that the worker runs and the claim is
      still ours, and keeps the sandbox's lifetime an hour ahead, so a
      sandbox whose watcher stopped pauses within the hour.
    * `finish` runs after the worker exits: a suspended session's sandbox is
      paused, so its resume finds its files, and an ended one's is deleted.
      Then the claim is released.
    * `cleanup` deletes every sandbox a disconnected integration left.

  Devin leaves enforcing a session's network policy to whoever runs its
  outpost (`spec.network_policy` of the queue entry, from the session's
  security profile). A Linux sandbox gets it as its egress policy, in place
  of the integration's or the account's default, when it is created and again before each resume,
  since Devin settles it anew each time a session wakes. A session without
  one keeps what its sandbox has. macOS sandboxes can't follow one yet: they
  start, and the session says so.
  """
  use Oban.Worker,
    queue: :devin,
    max_attempts: 3,
    unique: [
      period: :infinity,
      keys: [:integration_id, :session_id, :phase],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegration
  alias Tuist.Sandboxes.DevinIntegrations
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @lifetime_seconds 3600
  # Extend once the sandbox has less than this left.
  @extend_below_seconds 2400
  @watch_seconds 30
  # How long `finish` waits for Devin to report how the session ended.
  @finish_wait_ms 30_000

  # Downloads the `devin-remote` the session pins (or the latest) for the
  # guest's platform, verifies its checksum, and runs `devin-remote serve`
  # with the spawn contract's clean environment from the directory whose
  # `repos/` holds the session's checkouts. Tuist's variables stay, so the
  # agent's `tuist` commands reach the account.
  @remote_script ~S"""
  set -euo pipefail
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) suffix=linux_x64 ;;
    Linux-aarch64) suffix=linux_arm64 ;;
    Darwin-arm64) suffix=macos_arm64 ;;
    *) echo "Devin publishes no devin-remote for $(uname -s) $(uname -m)." >&2; exit 2 ;;
  esac
  base="${DEVIN_REMOTE_BASE_URL:-https://static.devin.ai/devin-rs/remote}"
  sha="${DEVIN_REMOTE_SHA:-}"
  [ -n "$sha" ] || sha="$(curl -fsSL --retry 3 "$base/latest_$suffix")"
  bin="$HOME/.devin/remote/devin-remote_$sha"
  if [ ! -x "$bin" ]; then
    mkdir -p "$HOME/.devin/remote"
    tmp="$(mktemp "$HOME/.devin/remote/download.XXXXXX")"
    curl -fsSL --retry 3 "$base/devin-remote_${sha}_$suffix" -o "$tmp"
    expected="$(curl -fsSL --retry 3 "$base/devin-remote_${sha}_$suffix.sha256" | awk '{print $1}')"
    actual="$( (sha256sum "$tmp" 2>/dev/null || shasum -a 256 "$tmp") | awk '{print $1}')"
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
      rm -f "$tmp"
      echo "devin-remote $sha failed its checksum." >&2
      exit 3
    fi
    chmod +x "$tmp"
    mv "$tmp" "$bin"
  fi
  export DEVIN_WORKDIR="$HOME/$DEVIN_WORKDIR" DEVIN_REMOTE_STATE_DIR="$HOME/$DEVIN_REMOTE_STATE_DIR"
  mkdir -p "$DEVIN_WORKDIR/repos" "$DEVIN_REMOTE_STATE_DIR"
  cd "$DEVIN_WORKDIR"
  keep=()
  for name in PATH HOME USER LOGNAME TMPDIR LANG TZ DISPLAY $(compgen -e | grep -E '^(TUIST_|DEVIN_OUTPOST_)') DEVIN_REMOTE_STATE_DIR DEVIN_CHROME_PATH; do
    if [ -n "${!name+x}" ]; then keep+=("$name=${!name}"); fi
  done
  exec env -i "${keep[@]}" "$bin" serve
  """

  def remote_script, do: @remote_script

  # Oban's default backoff grows exponentially; a sandbox's lifetime is
  # short, so a failed check waits ten seconds per attempt that ran to an
  # error. Snoozes spend no attempt.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: attempt * 10

  @doc "The job that starts a session Tuist just claimed. The connect token travels encrypted."
  def new_start(%DevinIntegration{id: integration_id}, claimed, platform) do
    {:ok, ciphertext} = Tuist.Vault.encrypt(claimed["status"]["connect_token"])

    new(%{
      phase: "start",
      integration_id: integration_id,
      session_id: Client.session_id(claimed),
      platform: Atom.to_string(platform),
      kind: get_in(claimed, ["spec", "kind"]),
      remote_sha: get_in(claimed, ["spec", "remote_binary_sha"]),
      network_policy: get_in(claimed, ["spec", "network_policy"]),
      gateway_url: claimed["status"]["gateway_url"],
      connect_token: Base.encode64(ciphertext)
    })
  end

  @doc "The job that deletes a disconnected integration's sandboxes, paused ones included."
  def new_cleanup(%DevinIntegration{id: integration_id}),
    do: new(%{phase: "cleanup", integration_id: integration_id, session_id: nil})

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"phase" => "cleanup", "integration_id" => integration_id}}) do
    case DevinIntegrations.get_by_id(integration_id) do
      %DevinIntegration{enabled: false} = integration ->
        integration
        |> DevinIntegrations.sandboxes()
        |> Enum.map(&stop_and_delete(&1, nil))
        |> Enum.find(:ok, &match?({:error, _}, &1))
        |> case do
          {:error, reason} -> {:error, reason}
          _ -> :ok
        end

      # Gone with its account, or connected again since.
      _ ->
        :ok
    end
  end

  def perform(%Oban.Job{args: %{"phase" => phase, "integration_id" => integration_id} = args}) do
    case DevinIntegrations.get_by_id(integration_id) do
      %DevinIntegration{enabled: true, api_token: token} = integration when is_binary(token) ->
        run(phase, integration, args)

      # Disconnected: nothing may run on the account's behalf any more.
      _ ->
        args |> session_sandbox(integration_id) |> stop_and_delete(args["command_id"])
        :ok
    end
  end

  defp run("start", integration, %{"session_id" => session_id} = args) do
    case start(integration, args) do
      {:ok, sandbox, command} ->
        Logger.info("sandboxes: devin session started",
          session_id: session_id,
          sandbox_id: sandbox.id,
          kind: args["kind"]
        )

        report_network_policy(integration, args)

        {:ok, _job} =
          args
          |> Map.take(["integration_id", "session_id"])
          |> Map.merge(%{"phase" => "watch", "sandbox_id" => sandbox.id, "command_id" => command.id})
          |> new(schedule_in: @watch_seconds)
          |> Oban.insert()

        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: devin session could not start", session_id: session_id, reason: inspect(reason))

        Client.operator_message(
          integration.api_token,
          session_id,
          "Tuist could not start a sandbox for this session: #{describe(reason)}"
        )

        # Released last, so no new claim of the session can start while this
        # job still runs. The session goes back to the queue at once rather
        # than at the claim deadline.
        Client.release(integration.api_token, session_id, DevinIntegrations.acceptor_id(integration))
        :ok
    end
  end

  defp run("watch", integration, %{"session_id" => session_id, "sandbox_id" => sandbox_id} = args) do
    case Sandboxes.get_sandbox_by_id(sandbox_id) do
      nil ->
        Client.release(integration.api_token, session_id, DevinIntegrations.acceptor_id(integration))
        :ok

      sandbox ->
        cond do
          claim_lost?(integration, session_id) ->
            # The contract's fallback for a worker that lingers after Devin
            # ended the session, or never connected while its claim lapsed.
            _ = Commands.cancel(sandbox, args["command_id"])
            finish(args)

          not worker_running?(sandbox, args["command_id"]) ->
            finish(args)

          true ->
            keep_alive(sandbox)
            {:snooze, @watch_seconds}
        end
    end
  end

  defp run("finish", integration, %{"session_id" => session_id} = args) do
    status = session_status(integration, session_id)

    case after_exit(status, System.system_time(:millisecond) < args["deadline_ms"]) do
      :wait ->
        {:snooze, 5}

      :pause ->
        pause_session(args)
        release(integration, session_id)

      :delete ->
        args |> session_sandbox(integration.id) |> stop_and_delete(nil)
        release(integration, session_id)
    end
  end

  defp session_status(integration, session_id) do
    case Client.devin(integration.api_token, session_id) do
      # Out of the queue: a sleeping session leaves it too (seen 2026-12-11,
      # where reading this as an end deleted a sleeping session's files).
      {:ok, nil} ->
        case Client.session_status(integration.api_token, session_id) do
          {:ok, status} -> status
          {:error, _} -> "unknown"
        end

      {:ok, entry} ->
        get_in(entry, ["status", "session_status"]) || "unknown"

      {:error, _} ->
        "unknown"
    end
  end

  # What a session's sandbox becomes once its worker exited, from how Devin
  # says the session ended.
  defp after_exit("suspended", _waiting?), do: :pause
  defp after_exit("terminated", _waiting?), do: :delete
  # The status can lag the worker's exit by a few seconds.
  defp after_exit(_status, true), do: :wait
  # Devin did not answer: keep the files, which a paused sandbox does until
  # its retention, rather than lose a sleeping session's work.
  defp after_exit("unknown", false), do: :pause
  # A worker that crashed while the session runs: once the claim is released
  # Devin queues the session again, and it starts over.
  defp after_exit(_status, false), do: :delete

  defp release(integration, session_id) do
    Client.release(integration.api_token, session_id, DevinIntegrations.acceptor_id(integration))
    :ok
  end

  defp pause_session(args) do
    with %Sandbox{} = sandbox <- Sandboxes.get_sandbox_by_id(args["sandbox_id"]), do: Sandboxes.pause(sandbox)
  end

  defp finish(args) do
    {:ok, _job} =
      args
      |> Map.merge(%{"phase" => "finish", "deadline_ms" => System.system_time(:millisecond) + @finish_wait_ms})
      |> new()
      |> Oban.insert()

    :ok
  end

  # Starts the worker in the session's sandbox. A sandbox this start created
  # is deleted when the worker can't start, and a resumed one paused again,
  # so nothing keeps running without a watch.
  defp start(integration, args) do
    with {:ok, token} <- connect_token(args),
         {:ok, sandbox, created?} <- sandbox(integration, args) do
      case start_worker(sandbox, args, token) do
        {:ok, command} ->
          {:ok, sandbox, command}

        {:error, reason} ->
          _ = if created?, do: Sandboxes.delete(sandbox), else: Sandboxes.pause(sandbox)
          {:error, reason}
      end
    end
  end

  defp connect_token(args) do
    with {:ok, ciphertext} <- Base.decode64(args["connect_token"] || ""),
         {:ok, token} <- Tuist.Vault.decrypt(ciphertext) do
      {:ok, token}
    else
      _ -> {:error, :invalid_connect_token}
    end
  end

  # A new session's sandbox, or a resumed session's own sandbox with its
  # files, and whether this start created it.
  defp sandbox(integration, %{"session_id" => session_id, "platform" => platform} = args) do
    case session_sandbox(args, integration.id) do
      # A sandbox that failed holds the session's name: delete it and start
      # over, or give up when even that fails.
      %Sandbox{state: :error} = sandbox ->
        with {:ok, _deleted} <- Sandboxes.delete(sandbox), do: sandbox(integration, args)

      %Sandbox{} = sandbox ->
        # Before it wakes, so the guest never runs under an outdated policy.
        with {:ok, sandbox} <- apply_network_policy(sandbox, args),
             {:ok, running} <- Sandboxes.ensure_running(sandbox) do
          _ = Sandboxes.extend(running, @lifetime_seconds)
          {:ok, running, false}
        end

      nil ->
        account = Repo.get!(Account, integration.account_id)

        attrs =
          integration
          |> create_attrs(session_id, platform)
          |> Map.put(:agent_hosts, Egress.agent_hosts(:devin, args["gateway_url"]))
          |> Map.merge(egress_attrs(integration, args))

        # A refused create leaves no error row behind for the next start.
        with {:ok, created} <-
               Sandboxes.create_sandbox(account, attrs,
                 capacity_wait_ms: 30_000,
                 discard_refused: true
               ),
             do: {:ok, created, true}
    end
  end

  defp egress_attrs(_integration, %{"platform" => "darwin"}), do: %{}

  defp egress_attrs(integration, args) do
    case network_policy(args) do
      nil -> EgressPolicies.agent_attrs(integration, :linux)
      {egress, _unsupported} -> %{egress: egress}
    end
  end

  defp apply_network_policy(%Sandbox{platform: :darwin} = sandbox, _args), do: {:ok, sandbox}

  defp apply_network_policy(sandbox, args) do
    case network_policy(args) do
      nil ->
        {:ok, sandbox}

      {egress, _unsupported} ->
        # A sandbox from before Tuist kept its agent's hosts has none.
        with {:ok, sandbox} <-
               sandbox
               |> Ecto.Changeset.change(agent_hosts: Egress.agent_hosts(:devin, args["gateway_url"]))
               |> Repo.update(),
             do: Sandboxes.update_egress(sandbox, egress, nil)
    end
  end

  # Devin's allowlist as an egress policy, with the entries an egress policy
  # can't express, which stay blocked: a `*` anywhere but in front of a
  # domain. Guests have no IPv6, so IPv6 entries need nothing. nil when the
  # session is unrestricted. An `allow` Tuist can't read blocks everything.
  defp network_policy(%{"network_policy" => %{"enabled" => true} = policy}) do
    entries = if is_list(policy["allow"]), do: policy["allow"], else: []

    {egress, unsupported} =
      Enum.reduce(entries, {%{"cidrs" => [], "domains" => []}, []}, fn entry, {egress, unsupported} ->
        case entry do
          %{"ipv6" => _} -> {egress, unsupported}
          %{"ipv4" => value} -> allow(egress, unsupported, "cidrs", value)
          %{"hostname" => value} -> allow(egress, unsupported, "domains", value)
          other -> {egress, [inspect(other) | unsupported]}
        end
      end)

    {egress, Enum.reverse(unsupported)}
  end

  defp network_policy(_args), do: nil

  defp allow(egress, unsupported, key, value) do
    case Egress.normalize(%{key => [value]}) do
      {:ok, _normalized} -> {Map.update!(egress, key, &(&1 ++ [value])), unsupported}
      {:error, _message} -> {egress, [if(is_binary(value), do: value, else: inspect(value)) | unsupported]}
    end
  end

  # Tells the session what of its network policy Tuist doesn't follow.
  defp report_network_policy(integration, %{"session_id" => session_id} = args) do
    message =
      case {network_policy(args), args["platform"]} do
        {nil, _platform} ->
          nil

        {_policy, "darwin"} ->
          "Tuist can't enforce this session's network policy on macOS yet, so its sandbox can reach the internet."

        {{_egress, []}, _platform} ->
          nil

        {{_egress, unsupported}, _platform} ->
          "Tuist blocks these entries of the session's network policy because it can't match them: #{Enum.join(unsupported, ", ")}. It matches exact names and names that start with `*.`."
      end

    if message do
      Logger.warning("sandboxes: devin network policy not followed in full", session_id: session_id, reason: message)
      Client.operator_message(integration.api_token, session_id, message)
    end
  end

  def create_attrs(integration, session_id, platform) do
    base = %{
      name: sandbox_name(session_id),
      labels: %{"devin-session" => String.slice(session_id, 0, 63)},
      lifetime_seconds: @lifetime_seconds,
      devin_integration_id: integration.id,
      devin_session_id: session_id
    }

    if platform == "darwin",
      do: Map.merge(base, %{platform: :darwin, xcode_version: integration.xcode_version}),
      else: Map.put(base, :platform, :linux)
  end

  def sandbox_name(session_id) do
    slug =
      session_id
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9._-]+/, "-")
      |> String.replace(~r/^[^a-z0-9]+/, "")

    String.slice("devin-" <> slug, 0, 128)
  end

  defp session_sandbox(%{"session_id" => session_id}, integration_id) when is_binary(session_id) do
    Repo.one(
      from(s in Sandbox,
        where: s.devin_integration_id == ^integration_id and s.devin_session_id == ^session_id and s.state != :deleted
      )
    )
  end

  defp session_sandbox(_args, _integration_id), do: nil

  defp start_worker(sandbox, args, token) do
    account = Repo.get!(Account, sandbox.account_id)
    safe = String.replace(args["session_id"], ~r/[^A-Za-z0-9._-]/, "_")

    env =
      account
      |> Sandboxes.tuist_env(sandbox)
      |> Map.merge(%{
        "DEVIN_OUTPOST_GATEWAY_URL" => args["gateway_url"],
        "DEVIN_OUTPOST_CONNECT_TOKEN" => token,
        "DEVIN_OUTPOST_SESSION_ID" => args["session_id"],
        # Relative to the guest's home, which the script prefixes.
        "DEVIN_REMOTE_STATE_DIR" => ".devin/worker/sessions/" <> safe,
        "DEVIN_WORKDIR" => "devin"
      })

    env = if args["remote_sha"], do: Map.put(env, "DEVIN_REMOTE_SHA", args["remote_sha"]), else: env

    Commands.start(sandbox, %{command: @remote_script, env: env})
  end

  defp claim_lost?(integration, session_id) do
    case Client.devin(integration.api_token, session_id) do
      {:ok, nil} ->
        true

      {:ok, %{"status" => status}} ->
        status["session_status"] == "terminated" or status["acceptor_id"] != DevinIntegrations.acceptor_id(integration)

      # Devin unreachable: keep the session running and check again.
      {:error, _} ->
        false
    end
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

  defp describe(:no_capacity), do: "no machine is free right now."
  defp describe(:allowance_exhausted), do: "the account has used its free sandbox minutes."
  defp describe({:platform_not_enabled, platform}), do: "#{platform} sandboxes are not enabled for the account."

  defp describe(reason) when reason in [:egress_unsupported, :egress_change_unsupported, :node_unavailable],
    do: "the sandbox's host can't apply the session's network policy right now."

  defp describe({:egress_change_limit, seconds}),
    do: "the account changed network policies too often. Try again in #{seconds} seconds."

  defp describe({:unserved_xcode_version, version}), do: "Xcode #{version} is not available."
  defp describe(%Ecto.Changeset{} = changeset), do: inspect(changeset.errors)
  defp describe(reason), do: inspect(reason)
end
