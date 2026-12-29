defmodule Tuist.Sandboxes.Router do
  @moduledoc """
  Routes an acknowledged Anthropic work item to the sandbox of its
  session: finds or creates the sandbox, resumes it when paused, records
  the residency and starts `sbx-worker` inside the VM with the session's
  credentials. Any failure releases the work item with a forced stop so
  Anthropic re-queues it on the session's next event.

  The residency that creates a sandbox also stages the repository the
  agent session asked for under the sandbox's workspace and binds the sandbox to the
  `Tuist.Sandboxes.AgentSession` row.
  """

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.GitHub
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.AgentSession
  alias Tuist.Sandboxes.AgentSessions
  alias Tuist.Sandboxes.Anthropic.Client
  alias Tuist.Sandboxes.Anthropic.ControlPlane
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Xcode
  alias Tuist.VCS

  require Logger

  @git "/usr/bin/git"
  @clone_timeout_ms 90_000
  @checkout_timeout_ms 60_000
  @commit_sha ~r/\A[0-9a-f]{7,64}\z/

  def dispatch(%AgentEnvironment{} = connected, %{"id" => work_id, "data" => %{"id" => session_id}} = item)
      when is_binary(work_id) and is_binary(session_id) do
    with {:ok, agent_environment} <- session_environment(connected, item),
         {:ok, sandbox, created?} <-
           find_or_create_sandbox(agent_environment, session_id, repository_url: repository_url(session_id, item)),
         {:ok, sandbox} <- Sandboxes.prepare_residency(sandbox, work_id, created: created?),
         :ok <- if(created?, do: prepare_workspace(agent_environment, sandbox, session_id, item), else: :ok),
         {:ok, _data} <-
           start_worker(
             sandbox,
             worker_environment(agent_environment, item, session_id, sandbox)
           ) do
      Logger.info("sandboxes: worker started",
        sandbox_id: sandbox.id,
        node: sandbox.node_name,
        agent_environment_id: agent_environment.id,
        session_id: session_id,
        work_id: work_id
      )

      :ok
    else
      {:error, {:unserved_xcode_version, version}} = error ->
        Logger.error(
          "sandboxes: the session asks for Xcode #{version}, which macOS sandboxes do not serve; stopping its work item. Served: #{Enum.join(Xcode.versions(), ", ")}",
          agent_environment_id: connected.id,
          session_id: session_id,
          work_id: work_id
        )

        release(connected, work_id)
        error

      {:error, reason} ->
        Logger.error("sandboxes: failed to route work item",
          agent_environment_id: connected.id,
          session_id: session_id,
          work_id: work_id,
          reason: inspect(reason)
        )

        release(connected, work_id)
        {:error, reason}
    end
  end

  def dispatch(%AgentEnvironment{} = agent_environment, %{"id" => work_id}) when is_binary(work_id) do
    Logger.error("sandboxes: work item has no session", agent_environment_id: agent_environment.id, work_id: work_id)
    release(agent_environment, work_id)
    {:error, :malformed_work_item}
  end

  @doc """
  Whether the work item's session could start now:
  `Tuist.Sandboxes.Capacity.admission/2` on its session environment
  (`session_environment/2`). A session that asks for an Xcode the hosts do not
  serve is admitted, so `dispatch/2` stops it at once instead of holding it.
  """
  def admission(%AgentEnvironment{} = agent_environment, %{"data" => %{"id" => session_id}} = item) do
    case session_environment(agent_environment, item) do
      {:ok, session_environment} -> Capacity.admission(session_environment, session_id)
      {:error, {:unserved_xcode_version, _version}} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  The environment as the work item's session runs on it. A session keeps
  the platform and template of the sandbox it already has. A new one runs
  the platform and Xcode named on its `AgentSession` row, else the
  `tuist_platform` (`linux`, `darwin` or `macos`) and `tuist_xcode_version`
  keys of the session metadata, else the environment's. An Xcode asks for
  macOS when no platform is named, and applies only on macOS. A platform
  other than the environment's takes that platform's default template and
  shape, so one environment serves both Linux and macOS; the environment's
  Xcode applies only on its own platform.

  `{:error, {:unserved_xcode_version, version}}` names an Xcode the hosts do
  not serve. A metadata read that fails falls back to the environment's
  platform, except on macOS: there it would boot the environment's Xcode
  where the session may have asked for another, so the item is held
  (`{:error, :session_metadata_unavailable}`) and checked again.
  """
  def session_environment(%AgentEnvironment{} = agent_environment, %{"data" => %{"id" => session_id}})
      when is_binary(session_id) do
    case Sandboxes.get_sandbox_for_session(agent_environment.id, session_id) do
      %Sandbox{platform: platform} ->
        {:ok, on_platform(agent_environment, platform, nil)}

      nil ->
        agent_session = AgentSessions.get_agent_session_by_anthropic_session_id(session_id)

        with {:ok, platform, xcode_version} <- requested(agent_session, agent_environment, session_id),
             platform = platform || agent_environment.platform,
             xcode_version = if(platform == :darwin, do: xcode_version),
             :ok <- Xcode.served(xcode_version) do
          {:ok, on_platform(agent_environment, platform, xcode_version)}
        end
    end
  end

  def session_environment(%AgentEnvironment{} = agent_environment, _item), do: {:ok, agent_environment}

  defp on_platform(agent_environment, platform, xcode_version) do
    cond do
      platform != agent_environment.platform ->
        struct(agent_environment, Sandboxes.platform_defaults(%{platform: platform, xcode_version: xcode_version}))

      is_nil(xcode_version) or xcode_version == agent_environment.xcode_version ->
        agent_environment

      true ->
        %{agent_environment | xcode_version: xcode_version, template: Xcode.template(xcode_version)}
    end
  end

  defp requested(%AgentSession{platform: platform, xcode_version: xcode_version}, _agent_environment, _session_id)
       when not is_nil(platform), do: {:ok, platform, xcode_version}

  # Work items carry only the session id, so the session's own metadata
  # comes from the control plane, with the environment's credential.
  defp requested(_agent_session, %AgentEnvironment{} = agent_environment, session_id) do
    case AgentSessions.credential(agent_environment) do
      {:ok, credential} -> read_metadata(credential, agent_environment, session_id)
      {:error, _reason} -> {:ok, nil, nil}
    end
  end

  defp read_metadata(credential, agent_environment, session_id) do
    case ControlPlane.get_session(credential, session_id) do
      {:ok, %{"metadata" => %{} = metadata}} ->
        xcode_version = present(metadata["tuist_xcode_version"])
        {:ok, metadata_platform(metadata["tuist_platform"]) || (xcode_version && :darwin), xcode_version}

      {:ok, _session} ->
        {:ok, nil, nil}

      {:error, reason} when agent_environment.platform == :darwin ->
        Logger.warning("sandboxes: could not read session metadata, holding the work item until its Xcode is known",
          agent_environment_id: agent_environment.id,
          session_id: session_id,
          reason: inspect(reason)
        )

        {:error, :session_metadata_unavailable}

      {:error, reason} ->
        Logger.warning("sandboxes: could not read session metadata, using the environment's platform",
          agent_environment_id: agent_environment.id,
          session_id: session_id,
          reason: inspect(reason)
        )

        {:ok, nil, nil}
    end
  end

  defp metadata_platform("linux"), do: :linux
  defp metadata_platform(platform) when platform in ["darwin", "macos"], do: :darwin
  defp metadata_platform(_platform), do: nil

  defp present(value) when is_binary(value) and value != "", do: String.trim(value)
  defp present(_value), do: nil

  defp metadata(item), do: get_in(item, ["data", "metadata"]) || item["metadata"] || %{}

  @doc """
  The session's sandbox, created from the environment when it has none or
  only one that died, with whether this call created it. A created sandbox
  is cloned from `opts[:from_disk_snapshot]` when given, and otherwise goes
  to the `prefer_nodes:` first when they have room
  (`Tuist.Sandboxes.create_sandbox/3`). A created Linux sandbox starts with
  the first of the `caches:` (`Tuist.Runners.CacheVolumes.sandbox_caches/2`)
  its node holds and can attach. It follows the environment's egress policy, else the
  account's default, and reaches
  its agent's hosts whatever the policy says (`Egress.agent_hosts/2`), which
  `repository_url:`, the repository cloned into it, can add to.
  """
  def find_or_create_sandbox(agent_environment, session_id, opts \\ []) do
    case Sandboxes.get_sandbox_for_session(agent_environment.id, session_id) do
      # An archived one is restored by `Sandboxes.prepare_residency/3`.
      %Sandbox{state: state} = sandbox when state in [:running, :paused, :creating, :resuming, :archived] ->
        {:ok, sandbox, false}

      # A placed macOS sandbox keeps its disk for recovery. One without a
      # node (a create refused for room, or a failed create whose host
      # deleted it) holds nothing and is replaced below.
      %Sandbox{platform: :darwin, state: :error, node_name: node_name} when is_binary(node_name) ->
        {:error, :sandbox_recovery_required}

      # A sandbox that died or was deleted from under us cannot be
      # resumed; drop what is left of it and start the session afresh.
      %Sandbox{} = sandbox ->
        with {:ok, _deleted} <- Sandboxes.delete(sandbox) do
          create_sandbox(agent_environment, session_id, opts)
        end

      nil ->
        create_sandbox(agent_environment, session_id, opts)
    end
  end

  # `caches:` are the session's caches, or a function that finds them, called
  # only when a sandbox is created. Nodes holding the best one go first.
  defp create_sandbox(agent_environment, session_id, opts) do
    caches =
      case Keyword.get(opts, :caches, []) do
        find when is_function(find, 0) -> find.()
        caches -> caches
      end

    prefer_nodes = Enum.uniq(Sandboxes.cache_nodes(caches) ++ Keyword.get(opts, :prefer_nodes, []))
    opts = Keyword.merge(opts, caches: caches, prefer_nodes: prefer_nodes)

    with {:ok, account} <- Accounts.get_account_by_id(agent_environment.account_id),
         {:ok, sandbox} <-
           Sandboxes.create_sandbox(
             account,
             agent_environment
             |> EgressPolicies.agent_attrs(agent_environment.platform)
             |> Map.merge(%{
               agent_hosts: Egress.agent_hosts(agent_environment.kind, Keyword.get(opts, :repository_url)),
               agent_environment_id: agent_environment.id,
               anthropic_session_id: session_id,
               platform: agent_environment.platform,
               template: agent_environment.template,
               vcpus: agent_environment.vcpus,
               memory_mb: agent_environment.memory_mb,
               workspace_gb: agent_environment.workspace_gb,
               created_by_user_id: session_creator_id(agent_environment, session_id)
             }),
             Keyword.take(opts, [:from_disk_snapshot, :prefer_nodes, :caches])
           ) do
      {:ok, sandbox, true}
    end
  end

  # The member who started the session through Tuist, whose per-member
  # limit the sandbox counts against. Sessions started elsewhere (the
  # Console, Claude Code) name nobody Tuist knows.
  defp session_creator_id(agent_environment, session_id) do
    case AgentSessions.get_agent_session_by_anthropic_session_id(session_id) do
      %{agent_environment_id: id, created_by_user_id: user_id} when id == agent_environment.id -> user_id
      _ -> nil
    end
  end

  # Runs once per sandbox, inside the residency that created it, so the
  # clone needs no admission of its own: on macOS a CI grant that closed
  # while the VM booted would otherwise refuse it. A failed clone is logged
  # and the worker still starts, so the agent can retry from inside the VM.
  defp prepare_workspace(agent_environment, sandbox, session_id, item) do
    {:ok, account} = Accounts.get_account_by_id(agent_environment.account_id)
    agent_session = AgentSessions.get_agent_session_by_anthropic_session_id(session_id)

    if agent_session do
      {:ok, _bound} = AgentSessions.bind_sandbox(agent_session, sandbox)
    end

    case repository(agent_session, item) do
      {url, ref, trust} when is_binary(url) -> clone_repository(account, sandbox, url, ref, trust)
      _none -> :ok
    end
  end

  defp repository_url(session_id, item) do
    {url, _ref, _trust} = session_id |> AgentSessions.get_agent_session_by_anthropic_session_id() |> repository(item)
    url
  end

  # Only a repository an account member named when starting the session
  # through Tuist is cloned with the account's credentials. Session
  # metadata can be set by anyone with access to the Anthropic workspace,
  # so a repository named there is cloned anonymously.
  defp repository(%AgentSession{repository_url: url, repository_ref: ref}, _item) when is_binary(url) and url != "" do
    {url, blank_to_nil(ref), :account}
  end

  defp repository(_agent_session, item) do
    metadata = metadata(item)
    {blank_to_nil(metadata["repository_url"]), blank_to_nil(metadata["repository_ref"]), :anonymous}
  end

  defp clone_repository(account, sandbox, url, ref, trust) do
    destination = Sandboxes.workspace(sandbox) <> "/" <> repository_name(url)
    {git_env, secret} = credentials(account, url, trust)
    sha = if is_binary(ref) and Regex.match?(@commit_sha, ref), do: ref
    branch = if is_binary(ref) and is_nil(sha), do: ["--branch", ref], else: []
    clone = [@git, "clone", "--filter=blob:none"] ++ branch ++ [url, destination]
    checkout = if sha, do: [@git, "-C", destination, "checkout", sha]

    with :ok <- run_git(sandbox, clone, @clone_timeout_ms, "clone", url, git_env, secret),
         :ok <-
           if(checkout,
             do: run_git(sandbox, checkout, @checkout_timeout_ms, "checkout", url, git_env, secret),
             else: :ok
           ) do
      Logger.info("sandboxes: repository staged", sandbox_id: sandbox.id, repository_url: url, ref: ref)
    end

    :ok
  end

  # The token only ever travels in the command's environment, never in a
  # URL git would store in `.git/config`, and git output is still redacted
  # before it is logged.
  defp run_git(sandbox, cmd, timeout_ms, step, url, git_env, secret) do
    env = Map.put(git_env, "GIT_TERMINAL_PROMPT", "0")

    case Sandboxes.exec(sandbox, cmd, timeout_ms: timeout_ms, env: env) do
      {:ok, %{exit_code: 0}} ->
        :ok

      {:ok, %{exit_code: exit_code, stderr: stderr}} ->
        Logger.warning("sandboxes: repository #{step} failed",
          sandbox_id: sandbox.id,
          repository_url: url,
          exit_code: exit_code,
          stderr: stderr |> redact(secret) |> String.slice(-2000, 2000)
        )

        :error

      {:error, reason} ->
        Logger.warning("sandboxes: repository #{step} failed",
          sandbox_id: sandbox.id,
          repository_url: url,
          reason: inspect(reason)
        )

        :error
    end
  end

  @doc """
  The git environment that clones `url` with the account's credentials, and
  the secret to redact from git's output. Private github.com repositories
  the account named are cloned with a token minted for that one repository
  with read access to its contents, passed to git as an HTTP header through
  its environment. Without an installation, or for anonymous repositories,
  git gets no credentials.
  """
  def credentials(account, url, :account) do
    with %URI{scheme: "https", host: "github.com", path: "/" <> _ = path} <- URI.parse(url),
         {:ok, installation} <- VCS.get_github_app_installation_for_account(account.id),
         {:ok, %{token: token}} when is_binary(token) <-
           GitHub.App.create_scoped_installation_token(installation, [repository_name(path)], %{contents: "read"}) do
      header = "AUTHORIZATION: basic " <> Base.encode64("x-access-token:" <> token)

      {%{
         "GIT_CONFIG_COUNT" => "1",
         "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
         "GIT_CONFIG_VALUE_0" => header
       }, token}
    else
      _ -> {%{}, nil}
    end
  end

  def credentials(_account, _url, :anonymous), do: {%{}, nil}

  defp redact(output, nil), do: output
  defp redact(output, secret), do: String.replace(output, secret, "[REDACTED]")

  defp repository_name(url) do
    name =
      url
      |> URI.parse()
      |> Map.get(:path)
      |> Kernel.||("")
      |> Path.basename()
      |> String.replace_suffix(".git", "")

    if name in ["", "/", "."], do: "repository", else: name
  end

  defp blank_to_nil(value) when is_binary(value) and value != "", do: value
  defp blank_to_nil(_value), do: nil

  @doc "Starts `sbx-worker` with `env`, ending the residency when it does not start."
  def start_worker(sandbox, env, checkout \\ nil) do
    case Sandboxes.start_worker(sandbox, env, checkout) do
      {:ok, _data} = ok ->
        ok

      {:error, reason} ->
        _ = Sandboxes.end_residency(sandbox)
        {:error, reason}
    end
  end

  defp release(agent_environment, work_id) do
    case Client.stop(agent_environment.anthropic_environment_id, agent_environment.environment_key, work_id, true) do
      {:ok, _stopped} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: failed to release work item",
          agent_environment_id: agent_environment.id,
          work_id: work_id,
          reason: inspect(reason)
        )

        :ok
    end
  end

  defp worker_environment(environment, item, session_id, sandbox) do
    env = worker_env(environment, item, session_id)
    if sandbox.platform == :darwin, do: Map.put(env, "SBX_WORKDIR", Sandboxes.workspace(sandbox)), else: env
  end

  defp worker_env(agent_environment, item, session_id) do
    env = %{
      "ANTHROPIC_SESSION_ID" => session_id,
      "ANTHROPIC_WORK_ID" => item["id"],
      "ANTHROPIC_ENVIRONMENT_ID" => agent_environment.anthropic_environment_id,
      "ANTHROPIC_ENVIRONMENT_KEY" => agent_environment.environment_key,
      "ANTHROPIC_WORK_SECRET" => item["secret"] || "",
      "SBX_MAX_IDLE" => "#{agent_environment.max_idle_seconds}s"
    }

    case Environment.anthropic_api_url_override() do
      nil -> env
      base_url -> Map.put(env, "ANTHROPIC_BASE_URL", base_url)
    end
  end
end
