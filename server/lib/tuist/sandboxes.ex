defmodule Tuist.Sandboxes do
  @moduledoc """
  Control plane for Firecracker sandboxes (see `infra/sandboxd/AGENTS.md`).

  Owns the `sandboxes`, `sandbox_agent_environments` and
  `sandbox_agent_sessions` tables and drives the sandboxd nodes through
  `Tuist.Sandboxes.Nodes`. Every state transition here mirrors one node
  command: `create`, `resume`, `pause`, `delete`, `exec`, `start_worker`.
  Node-originated changes arrive as events (`worker_exited`,
  `sandbox_died`) and periodic reports, which reconcile what the database
  believes against what the node holds. Agent sessions started through
  Tuist are delegated to `Tuist.Sandboxes.AgentSessions`.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Images
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: KubernetesClient
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.Sites
  alias Tuist.Runners.VolumeAffinities
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.AgentSession
  alias Tuist.Sandboxes.AgentSessions
  alias Tuist.Sandboxes.AmpOrbs
  alias Tuist.Sandboxes.Anthropic.ControlPlane
  alias Tuist.Sandboxes.Anthropic.Federation
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.FreeCompute
  alias Tuist.Sandboxes.MacosCapacity
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Sandboxes.UsageEvent
  alias Tuist.Sandboxes.Workers.PauseIdleOrbWorker
  alias Tuist.Sandboxes.Workers.PauseSandboxWorker
  alias Tuist.Sandboxes.Xcode
  alias Tuist.Storage
  alias Tuist.Tasks

  require Logger

  @default_template "default"
  @default_shape %{vcpus: 2, memory_mb: 4096, workspace_gb: 10}
  @default_pause_grace_seconds 30
  @shared_command_pause_grace_seconds 20
  @shared_start_pause_grace_seconds 10
  @create_timeout to_timeout(second: 120)
  @install_template_timeout to_timeout(minute: 30)
  # How long an Orb or agent sandbox may run (`pause_long_running/0`): idle,
  # and at all.
  @max_idle_running_hours 12
  @max_running_hours 24
  # How often a create waiting for room (`capacity_wait_ms:`) places again.
  @capacity_poll_ms 2_000
  @resume_timeout to_timeout(second: 120)
  # A restore downloads the archive before it boots. Amp's dispatch allows
  # 240 seconds per request.
  @restore_timeout to_timeout(second: 200)
  # A restore every node refuses while an Orb archive uploads waits for the
  # room inside `@restore_timeout`, placing again this often and keeping
  # this much of it for the restore itself (they take about 11 s).
  @restore_room_poll_ms to_timeout(second: 10)
  @restore_room_reserve_ms to_timeout(minute: 1)
  @macos_restore_timeout to_timeout(minute: 31)
  # How a Mac refuses a restore whose archived image it has no disk room to
  # pull (`TartRuntime.PrepareRestore` in tart-kubelet's macosandbox).
  @archived_image_refusal "macOS sandbox capacity unavailable: no room to pull the archived image"
  # How a Mac refuses a restore while it pulls the archived image in the
  # background, up to three hours. Not a capacity refusal: passing it to the
  # next Mac would start another pull of 60 to 170 GB there. The next resume
  # of that image goes to the same Mac first, for as long as it holds it.
  @archived_image_pulling "macOS archived image downloading"
  # How long a Mac can hold an archived image it pulled: the pull runs up to
  # 3 hours and the host keeps the image 6 hours after it ends (tart-kubelet's
  # archivePullTimeout and archivePullHold). A resume within that goes back to
  # it; on 2026-12-18 one 8 hours after the first started a pull on another Mac.
  @archived_image_pull_ttl to_timeout(hour: 9)
  # How long a macOS sandbox whose restore failed on a Mac is not restored
  # again. Each restore holds a Mac's CI slot for up to two minutes, and the
  # CLI sends a start again within 5 s of a timeout: on 2026-12-21 one
  # archive whose guest never answered restored on five Macs in 12 minutes.
  @macos_restore_failure_ttl to_timeout(minute: 10)
  @archived_image_pull_failed "preparing archived image "
  # How often a restore whose node connection dropped asks the node about it.
  @restore_poll_ms 2_000
  # How long a node whose connection dropped gets to reconnect. A
  # tart-kubelet restart reconnects its host in about 7 s (2026-11).
  @reconnect_wait_ms 20_000
  # sandboxd upgrading in place hands over only once its pauses are done, as
  # long as the pause's own 120 s call (2026-12-11: back 23 s after the drop).
  @pause_reconnect_wait_ms 120_000
  @pause_resends 2
  # A rolling deploy can close a node's socket once per replacement replica.
  @macos_create_reconnects 3
  @exec_default_timeout_ms 60_000
  # The caller dials the node's port relay right after `open_port/2`.
  @port_ticket_ttl_seconds 60
  # `SandboxPortRelayPort` in infra/cluster-api-provider-tuist.
  @port_relay_port 5910
  @exec_max_timeout_ms 600_000
  # sandboxd ends an exec `timeout_ms` plus 10 s after it starts, then
  # takes up to 5 s more to kill the guest process (a macOS host 5 s in
  # all), so the server waits longer: giving up first left the exec in
  # flight on the node, and an Orb's failed bootstrap then ended its turn
  # and had its immediate pause refused.
  @exec_timeout_slack_ms 20_000
  @exec_output_limit_bytes 1_048_576
  @transient_node_errors [:not_connected, :node_disconnected, :timeout]
  # A row still `creating` or `resuming` this long after its last update
  # belongs to a caller that died mid-operation (a web pod stopped during a
  # deploy): the node's report decides what it is now.
  @stuck_after_seconds 150
  # A create that names no node and was not touched for this long lost its
  # caller. One waiting for room is touched at every attempt and one that
  # leaves a node as it does (`release_node/1`), so only the seconds of a
  # single placement go untouched.
  @abandoned_create_after_seconds 600
  @report_settle_seconds 10
  # Sandboxes are bounded by the account's CPU and memory quota
  # (`Concurrency`) and by each node's disk budget, not by a count.
  # A running Amp Orb whose guest has used under 2% of one vCPU for this
  # long is paused, in case Amp's own pause never arrives.
  @orb_idle_pause_after_seconds 600
  @active_cpu_ms_per_second 20
  # Nodes report every 30 seconds.
  @max_metered_interval_ms 60_000
  # The longest interval one storage reading bills, so it fits the usage
  # row's `duration_ms` (UInt32, about 49 days) after any outage of the meter.
  @max_storage_interval_ms 30 * 86_400_000

  def default_template, do: @default_template
  def default_shape, do: @default_shape

  defdelegate dispatch_amp_orb(account, orb_id, params), to: AmpOrbs, as: :dispatch
  defdelegate amp_orb_type(orb_type), to: AmpOrbs, as: :orb_type

  @doc """
  Queues the archive of a paused sandbox (`Tuist.Sandboxes.Archives.request/1`);
  `resume/1` restores it.
  """
  defdelegate archive(sandbox), to: Archives, as: :request
  defdelegate archivable?(sandbox), to: Archives
  defdelegate encryption_drain(node_name), to: Archives

  # ----- Agent environments -----

  @doc """
  Creates an agent environment. With a `subject`, returns
  `{:error, :credentials_revoked}` when its sign-in was revoked by the time the
  row is written, which can follow a slow call to the provider
  (`Tuist.Accounts.issue_account_access/2`).
  """
  def create_agent_environment(%Account{id: account_id}, attrs, subject \\ nil) when is_map(attrs) do
    {api_key, base_attrs} = Map.pop(attrs, :gemini_api_key)
    base_attrs = base_attrs |> platform_defaults() |> kind_defaults() |> Map.put(:account_id, account_id)

    with :ok <- validate_before_gemini_provision(base_attrs, api_key),
         {:ok, attrs} <- maybe_provision_gemini_environment(base_attrs, api_key),
         {:ok, agent_environment} <- insert_agent_environment(attrs, subject) do
      reconcile_claude_code(agent_environment)
      reconcile_gemini(agent_environment)
      {:ok, agent_environment}
    end
  end

  defp insert_agent_environment(attrs, nil) do
    %AgentEnvironment{} |> AgentEnvironment.create_changeset(attrs) |> write_agent_environment(&Repo.insert/1)
  end

  defp insert_agent_environment(attrs, subject) do
    Accounts.issue_account_access(subject, fn -> insert_agent_environment(attrs, nil) end)
  end

  defp needs_gemini_provision?(attrs, api_key) do
    kind = Map.get(attrs, :kind)
    has_key = is_binary(Map.get(attrs, :environment_key)) and Map.get(attrs, :environment_key) != ""
    kind in [:gemini_managed_agents, "gemini_managed_agents"] and is_binary(api_key) and api_key != "" and not has_key
  end

  # Validate local attributes and account-image preconditions before calling
  # Google's `POST /v1beta/environments`, which mints a one-time key we would
  # otherwise discard on a local validation failure.
  defp validate_before_gemini_provision(attrs, api_key) do
    if needs_gemini_provision?(attrs, api_key) do
      probe_attrs =
        Map.merge(attrs, %{
          anthropic_environment_id: "pending-provision",
          environment_key: "pending-provision"
        })

      {:error, result} =
        Repo.transaction(fn ->
          changeset = %AgentEnvironment{} |> AgentEnvironment.create_changeset(probe_attrs) |> put_account_image()
          Repo.rollback(if changeset.valid?, do: :valid, else: changeset)
        end)

      case result do
        :valid -> :ok
        %Ecto.Changeset{} = changeset -> {:error, changeset}
      end
    else
      :ok
    end
  end

  defp maybe_provision_gemini_environment(attrs, api_key) do
    if needs_gemini_provision?(attrs, api_key) do
      case Tuist.Sandboxes.Gemini.Client.create_environment(api_key) do
        {:ok, %{environment_id: environment_id, environment_key: environment_key}} ->
          {:ok, Map.merge(attrs, %{anthropic_environment_id: environment_id, environment_key: environment_key})}

        {:error, reason} ->
          {:error, {:gemini_create_failed, reason}}
      end
    else
      {:ok, attrs}
    end
  end

  # The image an environment selects stays locked until the row commits, so
  # the artifact cleanup either sees the selection and keeps the artifact or
  # expires the image before the selection reads it (`Images.lock_sandbox_template/2`).
  defp write_agent_environment(changeset, write) do
    Repo.transaction(fn ->
      case changeset |> put_account_image() |> write.() do
        {:ok, agent_environment} -> agent_environment
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # A selected account image decides the template the environment's sessions
  # boot; clearing it returns a Linux environment to the default template. An
  # account image's template is only ever set through its image, so nothing
  # boots one the environment does not keep (`Images.CleanupBuildWorker`).
  defp put_account_image(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  defp put_account_image(changeset) do
    account = %Account{id: Ecto.Changeset.get_field(changeset, :account_id)}

    case Ecto.Changeset.fetch_change(changeset, :account_image_id) do
      {:ok, nil} ->
        Ecto.Changeset.put_change(changeset, :template, @default_template)

      {:ok, id} ->
        cond do
          Ecto.Changeset.get_field(changeset, :platform) != :linux ->
            Ecto.Changeset.add_error(changeset, :account_image_id, "is only available for Linux environments")

          not Tuist.FeatureFlags.account_images_enabled?(account) ->
            Ecto.Changeset.add_error(changeset, :account_image_id, "account images are not enabled for this account")

          true ->
            case Images.lock_sandbox_template(account, id) do
              {:ok, template} ->
                Ecto.Changeset.put_change(changeset, :template, template)

              {:error, :not_found} ->
                Ecto.Changeset.add_error(changeset, :account_image_id, "must be one of this account's converted images")
            end
        end

      :error ->
        with {:ok, template} <- Ecto.Changeset.fetch_change(changeset, :template),
             true <- Images.sandbox_template?(template) do
          Ecto.Changeset.add_error(changeset, :template, "select an account image with account_image_id")
        else
          _ -> changeset
        end
    end
  end

  # A Claude Code session keeps its runner, and its sandbox running, for half
  # an hour of idleness unless the environment says otherwise.
  defp kind_defaults(attrs) do
    if Map.get(attrs, :kind) in [:claude_code, "claude_code"],
      do: Map.put_new(attrs, :max_idle_seconds, 1800),
      else: attrs
  end

  defp reconcile_claude_code(%AgentEnvironment{kind: :claude_code}),
    do: {:ok, _job} = Oban.insert(Tuist.Sandboxes.ClaudeCodeReconciler.new(%{}))

  defp reconcile_claude_code(_agent_environment), do: :ok

  defp reconcile_gemini(%AgentEnvironment{kind: :gemini_managed_agents}),
    do: Tuist.Sandboxes.Gemini.Manager.notify_changed()

  defp reconcile_gemini(_agent_environment), do: :ok

  @doc """
  Fills the shape and template `attrs` leave out with the defaults of their
  platform. An `xcode_version` or `os_version` without a platform is macOS,
  and the Xcode picks its template (`Tuist.Sandboxes.Xcode`); the changesets
  validate both. A `linux-*` template without a platform is a Linux VM on a
  Mac (`linux-arm64`), which runs on the macOS hosts.
  """
  def platform_defaults(attrs) do
    attrs = attrs |> Enum.reject(fn {_key, value} -> is_nil(value) end) |> Map.new()
    xcode_version = Map.get(attrs, :xcode_version)

    attrs =
      if xcode_version || Map.get(attrs, :os_version) || match?("linux-" <> _, Map.get(attrs, :template)),
        do: Map.put_new(attrs, :platform, :darwin),
        else: attrs

    defaults =
      if Map.get(attrs, :platform) in [:darwin, "darwin"] do
        %{vcpus: 8, memory_mb: 8192, workspace_gb: 30, template: Xcode.template(xcode_version)}
      else
        Map.put(@default_shape, :template, @default_template)
      end

    Map.merge(defaults, attrs)
  end

  def workspace(%{platform: :darwin, template: "linux-" <> _}), do: "/home/runner/work"
  def workspace(%{platform: :darwin}), do: "/Users/runner/work"
  def workspace(_sandbox), do: "/workspace"

  @doc """
  The Tuist environment an agent in `sandbox` gets: `TUIST_URL`, and
  `TUIST_CACHE_ENDPOINT` when the account has an in-cluster cache, the same
  URL a runner on the sandbox's Node would use (absent without one). It
  holds no credential: Tuist clients in the guest sign in by exchanging the
  agent's own identity token (an Amp Orb's, or a Claude Code session's), or
  in a member sandbox the one each command gets from
  `Tuist.Sandboxes.CommandCredentials`.
  """
  def tuist_env(%Account{} = account, %Sandbox{} = sandbox) do
    env = %{"TUIST_URL" => Tuist.Environment.app_url()}

    # A Mac created for a repository boots from a snapshot whose project was
    # generated without binaries, so its commands generate the same project
    # (`ClaudeCodeSnapshots`' build script explains why).
    env =
      if sandbox.platform == :darwin and is_binary(sandbox.repository),
        do: Map.put(env, "TUIST_GENERATE_CACHE_PROFILE", "none"),
        else: env

    platform = if sandbox.platform == :darwin, do: :macos, else: :linux

    # Clients treat the endpoint as a hard override, so it is only handed to a
    # platform whose hosts reach the cluster network, as CI dispatch does.
    with true <- platform in Tuist.Environment.runners_cluster_network_platforms(),
         url when is_binary(url) and url != "" <-
           Tuist.Kura.runner_cache_endpoint_url(account, platform, Sites.node_site(sandbox.node_name)) do
      Map.put(env, "TUIST_CACHE_ENDPOINT", url)
    else
      _ -> env
    end
  end

  # Repository setups (`Tuist.Sandboxes.RepositorySetups`) share the table
  # but are no Anthropic environment: the agent environment API and
  # integrations never see them.
  def list_agent_environments(%Account{id: account_id}) do
    Repo.all(
      from e in AgentEnvironment,
        where: e.account_id == ^account_id and e.kind != :repository_setup,
        order_by: [asc: e.id]
    )
  end

  @doc """
  The account whose enabled Claude Code environment is `environment_id`
  (`ccpool_...`), for exchanging its sessions' identity tokens. Connecting
  the environment for sandboxes is what lets its sessions use the account's
  Tuist cache, as connecting an Amp workspace does for Orbs. Returns the
  environment's own ID too, which the session's token names.
  """
  def claude_code_environment_account(environment_id) when is_binary(environment_id) do
    query =
      from e in AgentEnvironment,
        where: e.anthropic_environment_id == ^environment_id and e.kind == :claude_code and e.enabled,
        preload: [:account]

    case Repo.one(query) do
      %AgentEnvironment{id: id, account: account} ->
        if Tuist.FeatureFlags.sandboxes_enabled?(account),
          do: {:ok, account, id},
          else: {:error, :claude_code_environment_not_connected}

      nil ->
        {:error, :claude_code_environment_not_connected}
    end
  end

  def list_enabled_agent_environments(kind) do
    Repo.all(
      from e in AgentEnvironment,
        where: e.enabled == true and e.kind == ^kind,
        order_by: [asc: e.id],
        preload: [:account]
    )
  end

  def get_agent_environment(%Account{id: account_id}, id) do
    case Repo.one(
           from e in AgentEnvironment,
             where: e.id == ^id and e.account_id == ^account_id and e.kind != :repository_setup
         ) do
      nil -> {:error, :not_found}
      agent_environment -> {:ok, agent_environment}
    end
  end

  def get_agent_environment_by_id(id) do
    case Repo.get(AgentEnvironment, id) do
      nil -> {:error, :not_found}
      agent_environment -> {:ok, agent_environment}
    end
  end

  def update_agent_environment(%AgentEnvironment{} = agent_environment, attrs) when is_map(attrs) do
    agent_environment
    |> AgentEnvironment.update_changeset(attrs)
    |> write_agent_environment(&Repo.update/1)
  end

  @doc """
  Fetches the self-hosted Managed Agents environment `environment_id`
  from the account's Anthropic workspace, which checks the credential
  before an agent environment row exists. It authenticates with
  `{:api_key, key}`, or with a federated token for the federation `ids`
  (see `Tuist.Sandboxes.Anthropic.Federation.verify/2`). Returns
  `{:error, :not_self_hosted}` for an environment Anthropic runs itself.
  """
  def fetch_anthropic_environment(%Account{}, {:api_key, key}, environment_id) when is_binary(key) do
    {:api_key, key} |> ControlPlane.get_environment(environment_id) |> self_hosted_environment()
  end

  def fetch_anthropic_environment(%Account{id: account_id}, %{} = ids, environment_id) do
    with {:ok, token} <- Federation.verify(account_id, ids) do
      {:bearer, token} |> ControlPlane.get_environment(environment_id) |> self_hosted_environment()
    end
  end

  @doc """
  Connects a Claude Managed Agents self-hosted environment, as the
  dashboard and the `connect_claude_environment` MCP tool do: fetches it
  with `credential` (see `fetch_anthropic_environment/3`), so a wrong
  credential, environment id or workspace fails before anything is stored,
  then creates the row named after the environment. `attrs` carries
  `anthropic_environment_id`, `environment_key`, the credential's own
  attributes (`anthropic_api_key` or the four federation ids) and optionally
  the shape.
  """
  def connect_managed_agents_environment(
        %Account{} = account,
        credential,
        %{anthropic_environment_id: environment_id} = attrs,
        subject
      ) do
    with {:ok, environment} <- fetch_anthropic_environment(account, credential, environment_id) do
      create_agent_environment(
        account,
        Map.merge(attrs, %{kind: :managed_agents, name: String.slice(environment["name"] || environment_id, 0, 100)}),
        subject
      )
    end
  end

  defp self_hosted_environment({:ok, %{"config" => %{"type" => "self_hosted"}} = environment}), do: {:ok, environment}
  defp self_hosted_environment({:ok, _environment}), do: {:error, :not_self_hosted}
  defp self_hosted_environment({:error, reason}), do: {:error, reason}

  # ----- Agent sessions -----

  defdelegate start_agent_session(account, attrs, opts \\ []), to: AgentSessions
  defdelegate list_agent_sessions(account), to: AgentSessions
  defdelegate get_agent_session(account, id), to: AgentSessions
  defdelegate get_agent_session!(account, id), to: AgentSessions
  defdelegate refresh_agent_session(agent_session), to: AgentSessions
  defdelegate send_agent_session_message(agent_session, text), to: AgentSessions
  defdelegate list_agent_session_events(agent_session, opts \\ []), to: AgentSessions
  defdelegate archive_agent_session(agent_session), to: AgentSessions

  @doc """
  Deletes the environment and, best effort, every sandbox created for its
  sessions. A sandbox whose node refuses the delete stays behind in the
  error state (with its `agent_environment_id` nilified by the FK) so an
  operator can retry it from the account API.
  """
  def delete_agent_environment(%AgentEnvironment{} = agent_environment) do
    Sandbox
    |> where([s], s.agent_environment_id == ^agent_environment.id)
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      case delete(sandbox) do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          Logger.warning("sandboxes: failed to delete sandbox while deleting its agent environment",
            sandbox_id: sandbox.id,
            agent_environment_id: agent_environment.id,
            reason: inspect(reason)
          )
      end
    end)

    with {:ok, deleted} <- Repo.delete(agent_environment) do
      reconcile_claude_code(deleted)
      reconcile_gemini(deleted)
      {:ok, deleted}
    end
  end

  # ----- Sandboxes -----

  @doc """
  The account's sandboxes, newest first unless `sort_by:` (`:created`,
  `:last_active` or `:name`) and `sort_order:` say otherwise.

  `search:` keeps those whose id, name or Amp Orb id contains the text,
  `name:` the one with that exact name, `labels:` those whose labels hold
  every given key and value,
  `status: {:== | :!=, status}` filters by the status the dashboard shows
  (`:active`, `:idle`, `:starting`, `:resuming`, `:paused`, `:archived` or
  `:failed`), `vcpus: {:== | :!=, vcpus}` by size, and `limit:` with
  `offset:` reads one page.
  """
  def list_sandboxes(%Account{} = account, opts \\ []) do
    sort_by = Keyword.get(opts, :sort_by, :created)
    direction = Keyword.get(opts, :sort_order, :desc)

    query =
      account
      |> filtered_sandboxes(opts)
      |> order_by(^[{direction, sort_field(sort_by)}, {direction, dynamic([s], s.id)}])

    query =
      case Keyword.get(opts, :limit) do
        nil -> query
        limit -> query |> limit(^limit) |> offset(^Keyword.get(opts, :offset, 0))
      end

    query |> Repo.all() |> preload_creators()
  end

  def preload_creators(sandboxes) do
    usernames = sandboxes |> Enum.map(& &1.amp_creator_username) |> Enum.reject(&is_nil/1) |> Enum.map(&String.downcase/1)
    emails = sandboxes |> Enum.map(& &1.amp_creator_email) |> Enum.reject(&is_nil/1) |> Enum.map(&String.downcase/1)

    # Matching is for display only. Email must be verified on both sides;
    # fallback labels are never interpreted as usernames or email addresses.
    accounts =
      if usernames == [] and emails == [] do
        []
      else
        Repo.all(
          from(a in Account,
            join: u in User,
            on: u.id == a.user_id and u.active == true and is_nil(u.disabled_at),
            where: a.name in ^usernames or (not is_nil(u.email_verified_at) and u.email in ^emails),
            select: %{name: a.name, email: u.email, email_verified_at: u.email_verified_at}
          )
        )
      end

    names = Map.new(accounts, &{String.downcase(&1.name), &1.name})

    email_names =
      accounts
      |> Enum.reject(&is_nil(&1.email_verified_at))
      |> Map.new(&{String.downcase(&1.email), &1.name})

    session_names = Map.merge(session_creator_names(sandboxes), user_creator_names(sandboxes))
    token_names = token_creator_names(sandboxes)

    Enum.map(sandboxes, &%{&1 | creator_actor: sandbox_creator(&1, names, email_names, session_names, token_names)})
  end

  # The user the server recorded as the creator (`Query.run(:create)`, an Orb's
  # linked member), which is the creator creator-only access checks.
  defp user_creator_names(sandboxes) do
    user_ids = sandboxes |> Enum.map(& &1.created_by_user_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    names =
      if user_ids == [] do
        %{}
      else
        from(u in User,
          join: a in Account,
          on: a.user_id == u.id,
          where: u.id in ^user_ids and u.active == true and is_nil(u.disabled_at),
          select: {u.id, a.name}
        )
        |> Repo.all()
        |> Map.new()
      end

    for %{created_by_user_id: user_id, id: id} <- sandboxes, Map.has_key?(names, user_id), into: %{} do
      {id, Map.fetch!(names, user_id)}
    end
  end

  # A shared account token names nobody, so its name is shown as reported.
  defp token_creator_names(sandboxes) do
    pairs =
      for %{created_by_account_token_id: token_id, account_id: account_id, id: id} <- sandboxes,
          not is_nil(token_id),
          do: {id, token_id, account_id}

    if pairs == [] do
      %{}
    else
      tokens =
        from(t in AccountToken,
          where: t.id in ^Enum.map(pairs, &elem(&1, 1)),
          select: {t.id, {t.account_id, t.name}}
        )
        |> Repo.all()
        |> Map.new()

      for {id, token_id, account_id} <- pairs,
          {^account_id, name} <- [Map.get(tokens, token_id)],
          into: %{},
          do: {id, name}
    end
  end

  defp session_creator_names(sandboxes) do
    session_sandbox_ids = for s <- sandboxes, is_nil(s.amp_orb_id) and not is_nil(s.anthropic_session_id), do: s.id

    if session_sandbox_ids == [] do
      %{}
    else
      from(s in Sandbox,
        join: session in AgentSession,
        on:
          session.anthropic_session_id == s.anthropic_session_id and session.account_id == s.account_id and
            session.agent_environment_id == s.agent_environment_id,
        join: u in User,
        on: u.id == session.created_by_user_id and u.active == true and is_nil(u.disabled_at),
        join: a in Account,
        on: a.user_id == u.id,
        where: s.id in ^session_sandbox_ids,
        select: {s.id, a.name}
      )
      |> Repo.all()
      |> Map.new()
    end
  end

  defp sandbox_creator(sandbox, names, email_names, session_names, token_names) do
    matched_name =
      Enum.find_value(
        [
          Map.get(session_names, sandbox.id),
          Map.get(email_names, String.downcase(sandbox.amp_creator_email || "")),
          Map.get(names, String.downcase(sandbox.amp_creator_username || ""))
        ],
        & &1
      )

    name = matched_name || sandbox.amp_creator_name || sandbox.amp_creator_user_id || Map.get(token_names, sandbox.id)

    %{
      name: name,
      source:
        cond do
          matched_name -> :matched
          name -> :reported
          true -> :unknown
        end
    }
  end

  @doc """
  How many of the account's sandboxes `list_sandboxes/2` would list with
  the same filters, across every page.
  """
  def count_sandboxes(%Account{} = account, opts \\ []) do
    account |> filtered_sandboxes(opts) |> Repo.aggregate(:count)
  end

  defp filtered_sandboxes(%Account{id: account_id}, opts) do
    from(s in Sandbox,
      as: :sandbox,
      where: s.account_id == ^account_id and s.state != ^:deleted and s.purpose == :agent,
      where: is_nil(s.bazel_migration_id)
    )
    |> where(^not_thread())
    |> where_search(Keyword.get(opts, :search))
    |> where_name(Keyword.get(opts, :name))
    |> where_labels(Keyword.get(opts, :labels))
    |> where_status(Keyword.get(opts, :status))
    |> where_vcpus(Keyword.get(opts, :vcpus))
  end

  defp where_search(query, search) when search in [nil, ""], do: query

  defp where_search(query, search) do
    pattern = "%" <> String.replace(search, ~r/[\\%_]/, "\\\\\\0") <> "%"

    where(
      query,
      [s],
      ilike(type(s.id, :string), ^pattern) or ilike(s.name, ^pattern) or ilike(s.amp_orb_id, ^pattern) or
        ilike(s.anthropic_session_id, ^pattern)
    )
  end

  defp where_name(query, nil), do: query
  defp where_name(query, name), do: where(query, [s], s.name == ^name)

  defp where_labels(query, labels) when labels in [nil, %{}], do: query
  defp where_labels(query, labels), do: where(query, [s], fragment("? @> ?", s.labels, type(^labels, :map)))

  defp where_status(query, nil), do: query
  defp where_status(query, {:==, status}), do: where(query, ^status_condition(status))
  defp where_status(query, {:!=, status}), do: where(query, ^dynamic(not (^status_condition(status))))

  defp status_condition(:active), do: dynamic([s], s.state == :running and not is_nil(s.residency_work_id))
  defp status_condition(:idle), do: dynamic([s], s.state == :running and is_nil(s.residency_work_id))
  defp status_condition(:starting), do: dynamic([s], s.state == :creating)
  defp status_condition(:resuming), do: dynamic([s], s.state == :resuming)
  defp status_condition(:paused), do: dynamic([s], s.state == :paused)
  defp status_condition(:archived), do: dynamic([s], s.state == :archived)
  defp status_condition(:failed), do: dynamic([s], s.state == :error)

  defp where_vcpus(query, nil), do: query
  defp where_vcpus(query, {:==, vcpus}), do: where(query, [s], s.vcpus == ^vcpus)
  defp where_vcpus(query, {:!=, vcpus}), do: where(query, [s], s.vcpus != ^vcpus)

  defp sort_field(:last_active), do: dynamic([s], coalesce(s.last_active_at, s.inserted_at))

  defp sort_field(:name),
    do: dynamic([s], coalesce(s.name, coalesce(s.amp_orb_id, coalesce(s.anthropic_session_id, type(s.id, :string)))))

  defp sort_field(:created), do: dynamic([s], s.inserted_at)

  @doc """
  The vCPU sizes of the account's sandboxes, for filtering by size.
  """
  def sandbox_vcpus(%Account{id: account_id}) do
    Repo.all(
      from s in Sandbox,
        as: :sandbox,
        where: s.account_id == ^account_id and s.state != ^:deleted and s.purpose == :agent,
        where: ^not_thread(),
        where: is_nil(s.bazel_migration_id),
        distinct: true,
        order_by: s.vcpus,
        select: s.vcpus
    )
  end

  @doc """
  How many of the account's sandboxes are in each state, with every state
  present.
  """
  def count_sandboxes_by_state(%Account{id: account_id}) do
    counts =
      Repo.all(
        from s in Sandbox,
          as: :sandbox,
          where: s.account_id == ^account_id and s.state != ^:deleted and s.purpose == :agent,
          where: ^not_thread(),
          where: is_nil(s.bazel_migration_id),
          group_by: s.state,
          select: {s.state, count(s.id)}
      )

    Map.merge(Map.new(Sandbox.states() -- [:deleted], &{&1, 0}), Map.new(counts))
  end

  @doc """
  Sandboxes paused, or errored, since before `cutoff`: both still hold
  their disk on the node until deleted. A sandbox the node reported as
  paused without the server pausing it has no `paused_at`; its last
  update stands in. A persistent sandbox asleep (paused or archived) is
  never listed: its creator asked to keep it. An errored one is, as it
  needs a person (`:sandbox_recovery_required`) and holds its node's disk.
  """
  def list_sandboxes_idle_before(%DateTime{} = cutoff, orbs \\ :exclude) do
    orb_filter =
      case orbs do
        :exclude -> dynamic([s], is_nil(s.amp_orb_id))
        :macos -> dynamic([s], not is_nil(s.amp_orb_id) and s.platform == :darwin)
      end

    Repo.all(
      from s in Sandbox,
        where: ^orb_filter,
        where: s.purpose == :agent,
        # An archived sandbox was paused too (its disks moved off the node),
        # and keeps that pause's retention.
        where:
          (s.state in [:paused, :archived] and not s.persistent and coalesce(s.paused_at, s.updated_at) < ^cutoff) or
            (s.state == :error and s.updated_at < ^cutoff),
        order_by: [asc: s.updated_at]
    )
  end

  @doc """
  Persistent sandboxes asleep (paused or archived) longer than the retention
  their creator set (`retention_days`) at `now`. A wake ends the sleep, and
  the next one counts from its own pause.
  """
  def list_persistent_past_retention(%DateTime{} = now) do
    Repo.all(
      from s in Sandbox,
        where: s.persistent and not is_nil(s.retention_days) and s.state in [:paused, :archived],
        where:
          coalesce(s.paused_at, s.updated_at) <
            fragment("?::timestamptz - make_interval(days => ?)", ^now, s.retention_days),
        order_by: [asc: s.updated_at]
    )
  end

  @doc """
  Whether the sandbox is a plain one that serves no agent environment, Amp
  Orb, Devin session, provider environment, Zero to Bazel run or remote execution. Those run someone's session
  with its own identity and credentials, so only account administrators run
  commands in them through the API (`TuistWeb.API.SandboxesController`), and
  only plain sandboxes get per-command Tuist credentials
  (`Tuist.Sandboxes.CommandCredentials`). Every account member manages any
  sandbox either way.
  """
  def member_sandbox?(%Sandbox{} = sandbox),
    do:
      is_nil(sandbox.agent_environment_id) and is_nil(sandbox.amp_integration_id) and is_nil(sandbox.amp_orb_id) and
        is_nil(sandbox.devin_integration_id) and is_nil(sandbox.provider_environment_id) and
        is_nil(sandbox.bazel_migration_id) and sandbox.purpose == :agent

  @doc """
  Whether `subject` may reach inside `sandbox` (commands, files, ports, SSH
  and devices) as far as creator-only access goes. Off, the account's
  default, it allows everyone. On (`sandbox_creator_only_access`), only a
  plain sandbox's creator reaches inside it, administrators included: the
  user in `created_by_user_id`, through a session, MCP or an OAuth account
  token they authorized, or, when no user created it, the account token in
  `created_by_account_token_id`. A sandbox created with a credential that
  names neither, such as the token an Amp Orb or a Claude Code session
  exchanges, is then reached by nobody. Members still list and manage every
  sandbox. Integration sandboxes keep their own rule (`member_sandbox?/1`).
  Cloud simulators' Macs (`Tuist.Sandboxes.Simulators`) are exempt: the
  account shares them, no user creates them, and only `Simulators` can make
  a Mac one, so the setting would otherwise turn simulators off for everyone.

  Nobody, administrators and the run's requester included, reaches inside a
  Zero to Bazel run's sandbox (`bazel_migration_id`): it holds the requester's
  ChatGPT token (a Codex run's), their cache credential and a checkout of a repository
  only they were checked against. Only the run's executor uses it, and the
  account's list, API, MCP and dashboard leave it out (`get_sandbox/2`).
  """
  def creator_access?(_subject, %Sandbox{bazel_migration_id: id}) when not is_nil(id), do: false

  def creator_access?(subject, %Sandbox{} = sandbox) do
    %Sandbox{account: account} = sandbox = Repo.preload(sandbox, :account)

    not account.sandbox_creator_only_access or not member_sandbox?(sandbox) or created_by?(subject, sandbox) or
      simulator_host?(sandbox)
  end

  defp simulator_host?(%Sandbox{created_by_user_id: nil, created_by_account_token_id: nil, id: id}),
    do: Repo.exists?(from(s in Simulator, where: s.sandbox_id == ^id))

  defp simulator_host?(_sandbox), do: false

  @doc """
  Whether `subject` created `sandbox`: the user, through any of their
  credentials, or the same account token when no user did. False when the
  sandbox names no creator.
  """
  def created_by?({:mcp_user, subject}, sandbox), do: created_by?(subject, sandbox)
  def created_by?(%User{id: id}, %Sandbox{created_by_user_id: id}) when not is_nil(id), do: true

  def created_by?(%AuthenticatedAccount{issued_by: %User{id: id}}, %Sandbox{created_by_user_id: id}) when not is_nil(id),
    do: true

  def created_by?(%AuthenticatedAccount{issued_by: nil, token_id: id}, %Sandbox{
        created_by_user_id: nil,
        created_by_account_token_id: id
      })
      when not is_nil(id), do: true

  def created_by?(_subject, _sandbox), do: false

  @doc """
  Logs who acted inside a sandbox's guest, through the API's exec and
  commands or the MCP device tools. No row stores the caller, so this line is
  the only record of who ran what kind of action in which sandbox. `kind`
  names the action only: never pass its command, URL, path or other
  arguments, which may carry secrets. `bearer` is the request's already
  authenticated access token, read only for the OAuth client it was issued
  to.
  """
  def log_guest_action(%Sandbox{} = sandbox, kind, subject, bearer \\ nil) do
    Logger.info("sandboxes: #{kind} in #{sandbox.id} of account #{sandbox.account_id} by #{guest_actor(subject, bearer)}")
  end

  @doc """
  Logs who took an account-level action that runs code on the account's
  behalf without naming one sandbox, such as a prebuild (which runs with the
  account-wide CI grant), a cloud simulator, or an edit to an environment's
  setup scripts. The same rules as `log_guest_action/4` apply to `kind`.
  """
  def log_account_action(account_id, kind, subject, bearer \\ nil) do
    Logger.info("sandboxes: #{kind} of account #{account_id} by #{guest_actor(subject, bearer)}")
  end

  @doc """
  Who a guest action's caller is, for an audit log line: the user, or the
  account token with the user who issued it and its OAuth client. Runner jobs'
  interactive MCP tools log their callers the same way.
  """
  def guest_actor({:mcp_user, subject}, bearer), do: guest_actor(subject, bearer)
  def guest_actor(%User{id: id}, _bearer), do: "user #{id}"
  def guest_actor(%Project{id: id}, _bearer), do: "project token of project #{id}"

  def guest_actor(%AuthenticatedAccount{} = subject, bearer) do
    "account token #{subject.token_id || "(exchanged)"} of account #{subject.account.id}" <>
      if(subject.issued_by, do: " issued by user #{subject.issued_by.id}", else: "") <>
      if(subject.agent_registration_id, do: " through registration #{subject.agent_registration_id}", else: "") <>
      oauth_client(subject, bearer)
  end

  def guest_actor(subject, _bearer), do: inspect(subject.__struct__)

  defp oauth_client(%{issued_by: %User{}}, bearer) when is_binary(bearer) do
    case Tuist.Guardian.peek(bearer) do
      %{claims: %{"client_id" => client_id}} when is_binary(client_id) -> " through OAuth client #{client_id}"
      _ -> ""
    end
  end

  defp oauth_client(_subject, _bearer), do: ""

  @doc """
  A query condition that leaves out legacy Tuist threads' sandboxes (provider
  environment `threads/<id>`). Each belongs to its owner's private thread,
  retained for offline conversation export: the account's sandbox list,
  dashboard, API, MCP and concurrency usage never show, touch or count it.
  Correlated, so each row is one primary-key lookup of its own environment.
  The query names the sandbox binding `:sandbox`.
  """
  def not_thread do
    thread =
      from(e in ProviderEnvironment,
        where: e.id == parent_as(:sandbox).provider_environment_id and like(e.external_key, "threads/%"),
        select: 1
      )

    dynamic([sandbox: s], is_nil(s.provider_environment_id) or not exists(subquery(thread)))
  end

  def get_sandbox(%Account{} = account, id), do: get_sandbox_in_accounts([account], id)

  def get_sandbox_in_accounts(accounts, id) do
    account_ids = Enum.map(accounts, & &1.id)

    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Sandbox{} = sandbox <-
           from(s in Sandbox,
             as: :sandbox,
             where: s.id == ^uuid and s.account_id in ^account_ids and s.purpose == :agent,
             where: is_nil(s.bazel_migration_id)
           )
           |> where(^not_thread())
           |> Repo.one() do
      {:ok, sandbox}
    else
      _ -> {:error, :not_found}
    end
  end

  def get_sandbox!(%Account{} = account, id) do
    case get_sandbox(account, id) do
      {:ok, sandbox} -> sandbox
      {:error, :not_found} -> raise Ecto.NoResultsError, queryable: Sandbox
    end
  end

  def get_sandbox_by_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(Sandbox, uuid)
      :error -> nil
    end
  end

  def get_sandbox_for_session(agent_environment_id, session_id)
      when is_integer(agent_environment_id) and is_binary(session_id) do
    Repo.get_by(Sandbox, agent_environment_id: agent_environment_id, anthropic_session_id: session_id)
  end

  @doc """
  Inserts the sandbox row, picks a node that has the template ready and
  boots the VM there. The row exists before the node hears about the id,
  so a report that races the create never looks like an orphan.

  `from_disk_snapshot: %DiskSnapshot{}` clones the snapshot's disks on its
  node instead of booting the template. When that node cannot take the
  sandbox, no longer holds the copy, or the clone fails, an archived
  snapshot is restored from object storage on any node with room; the
  sandbox boots from the template when there is no archive or that fails.
  `id:` gives the sandbox a known id, so a caller that loses the answer
  finds what it created.

  `before_insert:` runs under the account's admission lock
  (`Concurrency.admit/3`), in the transaction that inserts the row, and its
  `{:error, reason}` refuses the create without a row: a caller's own
  count, such as cloud simulators' Macs, then stays true until the row
  exists. `after_insert:` gets the inserted row in the same transaction,
  before the boot, so a caller can attach its own rows to the sandbox while
  it boots, as a cloud simulator takes its slot on its Mac; its
  `{:error, reason}` refuses the create the same way.

  `prefer_nodes:` names nodes a template boot tries first when they have
  room, such as the nodes holding the session repository's checkout
  (`Capacity.place/3`).

  `caches:` (`Tuist.Runners.CacheVolumes.sandbox_caches/2`) gives a new Linux
  sandbox a copy of a CI cache volume as its cache drive: the first of them
  its node holds, if the node can attach it (`create_call/3`). Elsewhere the
  sandbox starts without one.

  `capacity_wait_ms:` is how long the create may wait, in total, first for
  the account's limit and then for room. At the limit it is admitted again
  every 2 s (`Concurrency.retry_at_limit/2`), holding nothing, so a sandbox
  that pauses or ends meanwhile lets it in. Once admitted it keeps placing
  the sandbox, every few seconds, while every node or host refuses it for
  room, until the same deadline, before it answers `:no_capacity`. By
  default both answer at once. The row holds the account's quota while it
  waits for room, as it does while it boots.

  A create every node refused for room records no event: it never ran, and
  counting it as a created and then failed sandbox made refusals look like
  crashes in the analytics. Its row is still kept in `error` like any failed
  create, since callers such as Amp Orbs and threads replace it on their
  next attempt. `discard_refused: true` deletes it instead, for API creates,
  whose caller gets no id to act on: a `create --wait-timeout` retrying every
  30 seconds left one failed sandbox in the list per attempt.
  A macOS create that fails otherwise is deleted from its host at once and
  keeps its row the same way, without a node (`release_failed_create/1`).

  A platform the account may not create on
  (`Tuist.FeatureFlags.sandbox_platform_enabled?/2`) answers
  `{:platform_not_enabled, platform}` before admission, without a row. Every create
  comes through here (API, CLI, MCP, Amp Orbs, Claude sessions and Mac
  snapshot builds), so this one check keeps macOS closed while Linux opens.

  A create the free allowance refuses (`Tuist.Sandboxes.FreeCompute`, states
  `:spent` and `:claimed_elsewhere`) answers `:allowance_exhausted` the same
  way: a free account that spent the runner minutes sandboxes share, or an
  Orb whose Amp creator spent this month's allowance on another account,
  has no subscription for the excess to be billed on. Resuming a paused or
  archived sandbox answers the same (`running_or_resume/1`). The minute
  sweep pauses running sandboxes with their files intact once refused.
  """
  def create_sandbox(%Account{id: account_id} = account, attrs \\ %{}, opts \\ []) when is_map(attrs) do
    # One wait covers the account's limit and then room on a node.
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :capacity_wait_ms, 0)
    attrs = Map.drop(attrs, [:purpose, "purpose", :bazel_migration_id, "bazel_migration_id"])

    attrs =
      attrs
      |> platform_defaults()
      |> Map.put(:account_id, account_id)
      |> Map.put(:bazel_migration_id, Keyword.get(opts, :bazel_migration_id))

    with {:ok, attrs} <- boot_template(account, attrs, Keyword.get(opts, :from_disk_snapshot)),
         # The id is set before admission so the request keeps one identity
         # across the limit's retries (`Concurrency.recorded/3`).
         changeset =
           Sandbox.create_changeset(
             %Sandbox{
               id: Keyword.get(opts, :id) || Ecto.UUID.generate(),
               simulator_host: Keyword.get(opts, :simulator_host, false)
             },
             attrs
           ),
         {:ok, requested} <- Ecto.Changeset.apply_action(changeset, :insert),
         true <-
           platform_enabled?(account, requested) ||
             {:error, {:platform_not_enabled, requested.platform}},
         :ok <- template_allowed(requested),
         true <- not allowance_exhausted?(account, requested) || {:error, :allowance_exhausted},
         {:ok, sandbox} <-
           Concurrency.retry_at_limit(deadline, fn ->
             Concurrency.admit(account_id, requested, fn -> checked_insert(changeset, opts) end)
           end) do
      created_at = NaiveDateTime.utc_now()

      result =
        boot(
          sandbox,
          Keyword.get(opts, :from_disk_snapshot),
          Keyword.get(opts, :prefer_nodes, []),
          Keyword.get(opts, :caches, []),
          max(deadline - System.monotonic_time(:millisecond), 0)
        )

      # Dated when the row was inserted, ahead of the boot's `started` event.
      if result != {:error, :no_capacity}, do: Events.record(sandbox, "created", %{inserted_at: created_at})

      if result == {:error, :no_capacity} and Keyword.get(opts, :discard_refused, false),
        do: Repo.delete_all(from(s in Sandbox, where: s.id == ^sandbox.id and s.state == :error and is_nil(s.node_name)))

      result
    end
  end

  # The android template boots the KVM guest kernel, which gives the guest
  # /dev/kvm on the shared runner hosts: only the emulator hosts `Simulators`
  # creates, behind its flags, boot it.
  # A resume or restore checks it too, for rows created before the create did.
  defp template_allowed(%Sandbox{template: template, simulator_host: false}) when is_binary(template) do
    if template == Devices.android_template(), do: {:error, :template_reserved}, else: :ok
  end

  defp template_allowed(_sandbox), do: :ok

  # A simulator's host opens under the cloud simulators flag, which
  # `Simulators.create/3` checks, and needs no sandbox platform flag.
  defp platform_enabled?(account, %Sandbox{simulator_host: true}),
    do: Tuist.FeatureFlags.cloud_simulators_enabled?(account)

  defp platform_enabled?(account, %Sandbox{platform: platform}),
    do: Tuist.FeatureFlags.sandbox_platform_enabled?(account, platform)

  @doc """
  Boots a simulator host no account owns, for the warm Android pool
  (`Tuist.Sandboxes.Simulators.refill_warm/0`). No account's flag,
  allowance or limits apply, and it never waits for room: a refusal deletes
  its row and answers `:no_capacity`, leaving the room to customers.
  Nobody reaches it through the API, MCP or dashboard, which all look
  sandboxes up by account, and it records no events or usage until
  `adopt/4` gives it one, so Tuist covers its idle time. `before_insert:`
  and `after_insert:` work as in `create_sandbox/3`, in the transaction that
  inserts the row.
  """
  def create_unowned_sandbox(attrs, opts \\ []) when is_map(attrs) do
    attrs = platform_defaults(attrs)

    # A Mac boots the bundle template of its Xcode and macOS release, as
    # `create_sandbox/3` resolves it: under the bare `macos` template every
    # host answered `no_template` (production, 2026-12-21).
    with {:ok, attrs} <- if(attrs[:platform] == :darwin, do: boot_template(nil, attrs, nil), else: {:ok, attrs}),
         changeset = Sandbox.create_changeset(%Sandbox{id: Ecto.UUID.generate(), simulator_host: true}, attrs),
         {:ok, sandbox} <- insert_unowned(changeset, opts) do
      result = boot(sandbox, nil)

      if result == {:error, :no_capacity},
        do: Repo.delete_all(from(s in Sandbox, where: s.id == ^sandbox.id and s.state == :error and is_nil(s.node_name)))

      result
    end
  end

  defp insert_unowned(changeset, opts) do
    Repo.transaction(fn ->
      case checked_insert(changeset, opts) do
        {:ok, sandbox} -> sandbox
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Inserts the row once the caller's `before_insert:` allows it, and hands
  # it to `after_insert:`.
  defp checked_insert(changeset, opts) do
    with :ok <- Keyword.get(opts, :before_insert, fn -> :ok end).(),
         {:ok, sandbox} <- Repo.insert(changeset),
         :ok <- Keyword.get(opts, :after_insert, fn _sandbox -> :ok end).(sandbox),
         do: {:ok, sandbox}
  end

  @doc """
  Gives `sandbox`, a running one no account owns (`create_unowned_sandbox/1`),
  and its commands to `account` with `creator` (`created_by_user_id`,
  `created_by_account_token_id`), as `create_sandbox/3` would admit a new
  one: the platform's flag, the allowance, and the account's limits, under
  whose lock `also` runs. It answers `also`'s `{:ok, value}`, or its error
  after undoing the move. Of two callers taking one, only the first does.
  """
  def adopt(%Account{id: account_id} = account, %Sandbox{} = sandbox, creator, also) do
    creator = [
      created_by_user_id: creator[:created_by_user_id],
      created_by_account_token_id: creator[:created_by_account_token_id]
    ]

    requested = struct!(%{sandbox | account_id: account_id}, creator)

    with true <-
           platform_enabled?(account, sandbox) ||
             {:error, {:platform_not_enabled, sandbox.platform}},
         true <- not allowance_exhausted?(account, sandbox) || {:error, :allowance_exhausted},
         {:ok, value} <-
           Concurrency.admit(account_id, requested, fn ->
             moved =
               Repo.update_all(
                 from(s in Sandbox,
                   where:
                     s.id == ^sandbox.id and is_nil(s.account_id) and s.state == :running and
                       is_nil(s.delete_requested_at)
                 ),
                 set: [account_id: account_id, updated_at: DateTime.utc_now(:second)] ++ creator
               )

             case moved do
               {1, _} ->
                 Repo.update_all(from(c in SandboxCommand, where: c.sandbox_id == ^sandbox.id and is_nil(c.account_id)),
                   set: [account_id: account_id]
                 )

                 also.()

               {0, _} ->
                 {:error, :sandbox_not_found}
             end
           end) do
      # Its sessions, and so its memory billing, start at the claim
      # (`Analytics.compute/2`).
      Events.record(requested, "created")
      Events.record(requested, "started", Events.boot("warm", 0))
      {:ok, value}
    end
  end

  # Creates, adopts and resumes only read the free allowance (`FreeCompute`):
  # a refused one must not claim an Amp creator's month for this account.
  defp allowance_exhausted?(account, sandbox), do: FreeCompute.refused?(FreeCompute.state(account, sandbox, :check))

  # The template the create boots: an Xcode's moves to the image that holds
  # it, on the macOS release `os_version` names when there is one
  # (`Xcode.template_for/3`). A restore keeps the template its disk snapshot
  # was taken on, and a Linux sandbox its own; the changeset refuses an
  # `os_version` there.
  defp boot_template(_account, attrs, snapshot) when not is_nil(snapshot), do: {:ok, attrs}

  # A converted account image (`img-<artifact sha256>`) boots only for the
  # account that converted it, while the conversion has not expired.
  defp boot_template(account, %{template: "img-" <> _ = template} = attrs, _snapshot) do
    case Images.runnable(account, template) do
      {:ok, _image} -> {:ok, attrs}
      {:error, :not_found} -> {:error, :image_not_runnable}
    end
  end

  # A Linux template on a Mac (`linux-arm64`) runs no Xcode or macOS release.
  defp boot_template(account, %{platform: platform, template: "linux-" <> _} = attrs, _snapshot)
       when platform in [:darwin, "darwin"] do
    cond do
      not Tuist.FeatureFlags.apple_silicon_linux_sandboxes_enabled?(account) ->
        {:error, {:platform_not_enabled, :apple_silicon_linux}}

      Map.get(attrs, :xcode_version) || Map.get(attrs, :os_version) ->
        {:error, :invalid_parameters}

      true ->
        {:ok, attrs}
    end
  end

  defp boot_template(account, %{template: template} = attrs, _snapshot) when is_binary(template) do
    os_version = if Map.get(attrs, :platform) in [:darwin, "darwin"], do: Map.get(attrs, :os_version)

    with :ok <- if(os_version, do: Xcode.served(Map.get(attrs, :xcode_version)), else: :ok),
         {:ok, template} <- Xcode.template_for(account, template, os_version) do
      {:ok, %{attrs | template: template}}
    end
  end

  defp boot_template(_account, attrs, _snapshot), do: {:ok, attrs}

  @doc """
  The connected nodes that would attach the first of `caches` to a template
  create: they accept cache grants, their shape snapshots carry the cache
  placeholder, and their labels advertise the volume's master. The other
  caches do not count: most nodes hold one of them, and preferring those
  would put them ahead of the nodes holding the session's checkout.
  """
  def cache_nodes([]), do: []

  def cache_nodes([%{scope: scope} | _]) do
    for %{name: name, cache_grants: true, cache_drive_in_template: true} <- Nodes.connected_nodes(),
        VolumeAffinities.holds_volume?(name, scope),
        do: name
  end

  # The nodes that would attach the first of `caches` to a sandbox created
  # from a disk snapshot's archive.
  defp archive_cache_nodes([]), do: []

  defp archive_cache_nodes([%{scope: scope} | _]) do
    for %{name: name, cache_grants: true, cache_grants_from_archive: true} <- Nodes.connected_nodes(),
        VolumeAffinities.holds_volume?(name, scope),
        do: name
  end

  # Why a sandbox offered `caches` started without one, or nil.
  # `with_caches/4` offers none to a snapshot's memory.
  defp cache_skip_reason([_ | _], args, _data) when not is_map_key(args, :caches), do: "memory_snapshot"
  defp cache_skip_reason(_caches, _args, data), do: data["cache_skipped"]

  # The node attaches an older generation of the lineage when its agent keeps
  # only that; daemons that predate `cache_generation` attach the granted one.
  defp attached_generation(nil, _data), do: nil
  defp attached_generation(cache, data), do: data["cache_generation"] || cache.base_generation

  defp create_args(sandbox, hostname) do
    args = %{
      sandbox_id: sandbox.id,
      template: sandbox.template,
      vcpus: sandbox.vcpus,
      memory_mb: Sandbox.boot_memory_mb(sandbox),
      workspace_gb: sandbox.workspace_gb,
      hostname: hostname,
      cpu_guarantee_milli: Sandbox.guaranteed_cpu_milli(sandbox)
    }

    # The node holds a bursting guest at its request with its balloon.
    args =
      if Sandbox.boot_memory_mb(sandbox) > sandbox.memory_mb,
        do: Map.put(args, :memory_request_mb, sandbox.memory_mb),
        else: args

    # `create_call/3` turns it into the node's policy once it knows the node.
    if sandbox.egress, do: Map.put(args, :egress_sandbox, sandbox), else: args
  end

  defp boot(%Sandbox{} = sandbox, source, prefer \\ [], caches \\ [], capacity_wait_ms \\ 0) do
    hostname = "sbx-" <> String.slice(sandbox.id, 0, 8)
    started_at = System.monotonic_time(:millisecond)

    args =
      sandbox
      |> create_args(hostname)
      |> with_xcode_version(sandbox)
      |> with_caches(sandbox, source, caches)
      |> with_rootfs_source(source)

    deadline = System.monotonic_time(:millisecond) + capacity_wait_ms
    restored = match?({:archive, _}, source)

    case place_and_create_waiting(sandbox, args, source, prefer, deadline) do
      {:ok, node_name, data} ->
        attached_cache = data["cache"]
        cache_volume_id = attached_cache && attached_cache.volume_id
        cache_generation = attached_generation(attached_cache, data)

        Logger.info("sandboxes: sandbox created",
          sandbox_id: sandbox.id,
          node: node_name,
          preferred_node: node_name in prefer,
          template: sandbox.template,
          disk_snapshot_id: data["disk_snapshot_id"],
          disk_snapshot_copy: data["disk_snapshot_copy"],
          memory_restored: data["memory_restored"] == true,
          from_archive: restored,
          cache_offered: Map.has_key?(args, :caches),
          cache_offered_volume_id: List.first(caches)[:volume_id],
          cache_skipped: cache_skip_reason(caches, args, data),
          cache_attached: not is_nil(attached_cache),
          cache_volume_id: cache_volume_id,
          cache_generation: cache_generation,
          boot_ms: data["boot_ms"]
        )

        boot_event =
          Events.boot(
            boot_source(source, data),
            System.monotonic_time(:millisecond) - started_at,
            create_wait_ms(data, started_at)
          )

        # An archive restore boots the sandbox's own disks with no cache grant,
        # so it keeps the record of the cache those disks received.
        cache_attrs =
          if restored,
            do: %{},
            else: %{cache_volume_id: cache_volume_id, cache_generation: cache_generation}

        result =
          mark_created(
            sandbox,
            Map.merge(
              %{
                state: :running,
                node_name: node_name,
                resident: sandbox.platform == :darwin,
                hostname: hostname,
                template_tag: data["template_tag"],
                last_active_at: now(),
                error_message: nil
              },
              cache_attrs
            ),
            boot_event,
            restored and data["memory_pending"] == true
          )

        # A sandbox resumed from its archived memory keeps the archive until
        # its node reports `memory_loaded`; any other restore deletes it now.
        with {:ok, running} <- result, true <- restored, do: Archives.delete_restored(running)

        with {:ok, running} <- result, do: {:ok, %{running | booted_disk_snapshot_id: data["disk_snapshot_id"]}}

      {:error, :deleted} = deleted ->
        deleted

      # The archive is the only copy of the sandbox, so a failed restore
      # leaves it archived for the next spawn to retry. Placement set
      # `node_name` on the row behind this struct, hence the reload.
      #
      # Going back to `archived` records no transition, so the failure gets
      # its own `failed` event naming the host, unless every host refused for
      # room, which, as for a create, started nothing and is counted by
      # `count_refusal/3`. Without it, a resume refused while a Mac pulled the
      # archive's image (2026-12-17) or failed on its host was missing from
      # `sandbox_events`.
      {:error, reason} when restored ->
        Logger.warning("sandboxes: restoring an archived sandbox failed",
          sandbox_id: sandbox.id,
          reason: inspect(reason),
          refusals: placement_refusals(sandbox, reason)
        )

        count_refusal(sandbox, :restore, reason)
        placed = Repo.reload!(sandbox)

        {:ok, _} =
          update_sandbox(placed, %{
            state: :archived,
            node_name: nil,
            hostname: hostname,
            error_message: error_message(reason)
          })

        record_failed_restore(placed, reason)
        hold_failed_macos_restore(placed, reason)
        {:error, reason}

      # A refusal for room started nothing, so it records no `failed` event,
      # as `create_sandbox/3` records no `created` one (see its docs).
      {:error, :no_capacity} ->
        Logger.info("sandboxes: no node had room for the sandbox",
          sandbox_id: sandbox.id,
          refusals: placement_refusals(sandbox, :no_capacity)
        )

        count_refusal(sandbox, :create, :no_capacity)

        unless_deleted(sandbox, sandbox, fn current ->
          {:ok, _} =
            current
            |> Sandbox.update_changeset(%{
              state: :error,
              node_name: nil,
              hostname: hostname,
              error_message: error_message(:no_capacity)
            })
            |> Repo.update()

          {:error, :no_capacity}
        end)

      # Read for the node placement recorded, which the `failed` event
      # keeps with the error.
      {:error, reason} ->
        Logger.warning("sandboxes: sandbox creation failed", sandbox_id: sandbox.id, reason: inspect(reason))

        with {:ok, failed} <-
               unless_deleted(
                 sandbox,
                 sandbox,
                 &update_sandbox(&1, %{state: :error, hostname: hostname, error_message: error_message(reason)})
               ) do
          release_failed_create(failed)
          {:error, reason}
        end
    end
  end

  defp record_failed_restore(_sandbox, :no_capacity), do: :ok
  defp record_failed_restore(_sandbox, {:host_busy, :archived_image_room}), do: :ok

  defp record_failed_restore(sandbox, reason),
    do: Events.record(sandbox, "failed", %{error_message: error_message(reason)})

  # A Mac ran the restore and it failed (its own error, not a refusal for
  # room), so the next restore waits out `@macos_restore_failure_ttl`
  # instead of taking another Mac at once. A failed pull of the archived
  # image is placed again at once (`create_on_macos_host/5`).
  defp hold_failed_macos_restore(_sandbox, @archived_image_pull_failed <> _detail), do: :ok

  defp hold_failed_macos_restore(%Sandbox{platform: :darwin} = sandbox, reason) when is_binary(reason) do
    KeyValueStore.put(macos_restore_failure_key(sandbox), reason,
      ttl: @macos_restore_failure_ttl,
      persist_across_deployments: true
    )
  end

  defp hold_failed_macos_restore(_sandbox, _reason), do: :ok

  defp macos_restore_failure_key(%Sandbox{id: id}), do: ["macos_restore_failed", id]

  # A macOS create that failed never ran, so nothing on its host is worth
  # keeping, while its reservation (CPU, memory and a VM slot while
  # `resident`, its disk while the host lists it) refuses every create
  # after it. Its host deletes the VM at once and the row keeps no node:
  # an `error` row without one holds nothing, and Amp Orbs, Claude Code
  # sessions and Managed Agents sessions replace it with a fresh create.
  # The row stays as the failure's record, with its error, shape, template
  # and account, until a retry or the retention removes it; its `failed`
  # event also names the host. A host that cannot delete it now does it
  # when it reports the sandbox (`reconcile_reported/3`, or
  # `reconcile_known_report/4` once the row has no node).
  defp release_failed_create(
         %Sandbox{platform: :darwin, state: :error, last_active_at: nil, node_name: node_name} = sandbox
       )
       when is_binary(node_name) do
    case node_call(sandbox, "delete", %{sandbox_id: sandbox.id}, []) do
      {:ok, _data} ->
        Logger.info("sandboxes: deleted a failed macOS create from its host", sandbox_id: sandbox.id, node: node_name)
        release_failed_row(sandbox)

      {:error, reason} ->
        Logger.warning("sandboxes: failed to delete a failed macOS create from its host",
          sandbox_id: sandbox.id,
          node: node_name,
          reason: inspect(reason)
        )
    end

    :ok
  end

  defp release_failed_create(_sandbox), do: :ok

  # `updated_at` stays the failure's time, which the retention counts from.
  defp release_failed_row(%Sandbox{} = sandbox) do
    Repo.update_all(
      from(s in Sandbox,
        where:
          s.id == ^sandbox.id and s.state == :error and s.node_name == ^sandbox.node_name and is_nil(s.last_active_at)
      ),
      set: [node_name: nil, node_uid: nil, resident: false]
    )

    :ok
  end

  # Places and boots the sandbox, placing it again every few seconds while
  # every node refuses it for room, until `deadline`. A refused placement
  # holds no node (a refusing macOS host is released before the next is
  # tried), so each attempt starts from the row as it is. Restores are never
  # retried here: their callers keep the archive and retry themselves, and a
  # Linux restore waits only for an archive freeing room
  # (`place_restore_waiting/2`).
  defp place_and_create_waiting(sandbox, args, source, prefer, deadline) do
    case place_and_create(sandbox, args, source, prefer) do
      {:error, :no_capacity} = refused when not (is_tuple(source) and elem(source, 0) == :archive) ->
        poll_ms = capacity_poll_ms()

        if System.monotonic_time(:millisecond) + poll_ms < deadline do
          Process.sleep(poll_ms)

          # A sandbox deleted while its create waited for room is not placed.
          with {:ok, waiting} <- reload_for_create(sandbox) do
            waiting |> release_node() |> place_and_create_waiting(args, source, prefer, deadline)
          end
        else
          refused
        end

      result ->
        result
    end
  end

  defp capacity_poll_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:capacity_poll_ms, @capacity_poll_ms)

  # Only a new Linux sandbox takes a cache; `create_call/3` attaches one on a
  # node that can. A snapshot's memory restores a guest that never had one,
  # and a cache would make its node cold boot the disks instead.
  defp with_caches(args, _sandbox, %DiskSnapshot{memory_mb: memory_mb}, _caches) when is_integer(memory_mb), do: args

  defp with_caches(args, %Sandbox{platform: :linux}, source, [_ | _] = caches) when not is_tuple(source),
    do: Map.put(args, :caches, caches)

  defp with_caches(args, _sandbox, _source, _caches), do: args

  # A Linux node booting a repository disk snapshot of an older template tag
  # takes its current kernel and tools drive when the snapshot's rootfs has
  # the same source (sandboxd's `CreateArgs.RootfsSource`).
  defp with_rootfs_source(args, %DiskSnapshot{platform: :linux, rootfs_source: source}) when is_binary(source),
    do: Map.put(args, :rootfs_source, source)

  defp with_rootfs_source(args, _source), do: args

  # The host selects a macOS sandbox's Xcode in the guest before handing it
  # over, as a CI runner does at its claim. The template names it, so a create
  # that named only a template, such as an Amp Orb type, selects it too.
  defp with_xcode_version(args, %Sandbox{platform: :darwin, template: template}) do
    case Xcode.version(template) do
      nil -> args
      version -> Map.put(args, :xcode_version, version)
    end
  end

  defp with_xcode_version(args, _sandbox), do: args

  # A disk snapshot clone that failed fell back to its archive or the template.
  defp boot_source({:archive, _source}, _data), do: "archive"
  defp boot_source(_source, %{"disk_snapshot_archive" => true}), do: "disk_snapshot_archive"
  # A disk snapshot's memory resumed its source's guest instead of a boot.
  defp boot_source(_source, %{"memory_restored" => true}), do: "memory_snapshot"
  # A repository's warm VM already booted its disk snapshot: the claim is warm.
  defp boot_source(_source, %{"disk_snapshot_id" => id, "warm" => true}) when is_binary(id), do: "warm"
  defp boot_source(_source, %{"disk_snapshot_id" => id}) when is_binary(id), do: "disk_snapshot"
  # The template booted after the disk snapshot (or its archive) could not:
  # its duration includes the failed attempt, so it is not a template boot's.
  defp boot_source(%DiskSnapshot{}, _data), do: "template_fallback"
  defp boot_source(_source, %{"warm" => true}), do: "warm"
  defp boot_source(_source, _data), do: "template"

  defp place_and_create(sandbox, args, source, prefer \\ [])

  defp place_and_create(%Sandbox{platform: :darwin} = sandbox, args, nil, _prefer),
    do: create_on_macos_host(sandbox, args, &place_macos_create/2, @create_timeout, [])

  defp place_and_create(sandbox, args, nil, prefer) do
    # Nodes that hold the template come before nodes that would install it.
    prefer = if prefer == [], do: Capacity.holding_nodes(sandbox.template), else: prefer

    placed =
      if prefer == [],
        do: Capacity.place(sandbox),
        else: Capacity.place(sandbox, fn _node -> true end, prefer: prefer)

    with {:ok, node_name} <- placed,
         :ok <- install_template(node_name, sandbox),
         {:ok, sandbox} <- reload_for_create(sandbox),
         {:ok, data} <- node_call(%{sandbox | node_name: node_name}, "create", args, timeout: @create_timeout) do
      {:ok, node_name, data}
    end
  end

  # A macOS restore clones the archived image, pulling it by digest when
  # the host's template moved on, and downloads the disk delta before it
  # boots, within the host's own 30 minutes.
  defp place_and_create(%Sandbox{platform: :darwin} = sandbox, args, {:archive, source}, _prefer) do
    sandbox = %{sandbox | template: Xcode.restore_template(sandbox.template)}
    args = Map.merge(args, %{template: sandbox.template, from_archive: source, template_tag: sandbox.template_tag})
    create_on_macos_host(sandbox, args, &place_macos_restore/2, @macos_restore_timeout, [])
  end

  # The node gives up on the restore when the server stops waiting for it,
  # rather than finishing it while the caller's retry restores elsewhere.
  defp place_and_create(sandbox, args, {:archive, source}, _prefer) do
    deadline = System.monotonic_time(:millisecond) + @restore_timeout

    with {:ok, node_name} <- place_restore_waiting(sandbox, deadline) do
      remaining_ms = deadline - System.monotonic_time(:millisecond)
      expires_at = DateTime.add(DateTime.utc_now(), remaining_ms, :millisecond)
      restore_args = Map.merge(args, %{from_archive: source, expires_at_unix: DateTime.to_unix(expires_at)})

      with {:ok, data} <- restore_call(sandbox, node_name, restore_args, deadline) do
        {:ok, node_name, data}
      end
    end
  end

  # A macOS snapshot lives on the host that saved it and on the hosts it was
  # copied to. When none can take the sandbox (CI holds their slots, or they
  # refuse) or the clone fails, an archived snapshot is restored on another
  # host, as on Linux; without an archive, or when no host can restore it,
  # the template boots at once, since waiting for a holder could take as
  # long as a CI job. A popular snapshot is copied out for the next spawn.
  # A clone its host dropped (a daemon restart) is retried once on the
  # holders after the host is back.
  defp place_and_create(%Sandbox{platform: :darwin} = sandbox, args, %DiskSnapshot{} = disk_snapshot, _prefer),
    do: create_from_held_macos_snapshot(sandbox, args, disk_snapshot, true)

  # A node holding the snapshot (its own, or one it was copied to) clones
  # it fastest, so those go first. When none of them can take the sandbox
  # or the clone fails, an archived snapshot boots from its archive on any
  # node with room, without holding that node's reservation, and is copied
  # out if it is popular; otherwise, or when that fails too, the template
  # boots. A failed clone of a snapshot without an archive keeps the node's
  # reservation, so the template boot retries on the same node.
  #
  # A user snapshot (`expires_at`) is what its caller asked for, not a
  # speed-up as an Orb's is, so it never falls back to the template: a
  # refusal waits for room inside the create's capacity wait, anything else
  # fails the create. Read afresh, since the wait spans its archive's upload.
  # On 2026-12-11 every restore of a fresh one found its node full, had no
  # archive yet and booted an empty sandbox that answered 201.
  defp place_and_create(sandbox, args, %DiskSnapshot{expires_at: %DateTime{}} = disk_snapshot, _prefer) do
    case Repo.reload(disk_snapshot) do
      nil -> {:error, :snapshot_not_found}
      fresh -> place_held_or_archived(sandbox, args, fresh)
    end
  end

  defp place_and_create(sandbox, args, %DiskSnapshot{} = disk_snapshot, _prefer) do
    place_held_or_archived(sandbox, args, disk_snapshot)
  end

  defp user_snapshot?(%DiskSnapshot{expires_at: %DateTime{}}), do: true
  defp user_snapshot?(_disk_snapshot), do: false

  # A failed restore of a user snapshot ends the create instead of booting
  # the template; whatever the node made of it goes.
  defp fail_user_snapshot_restore(sandbox, node_name, reason) do
    _ = Nodes.call(node_name, "delete", %{sandbox_id: sandbox.id}, [])
    release_node(sandbox)
    {:error, {:snapshot_restore_failed, reason}}
  end

  defp place_held_or_archived(sandbox, args, disk_snapshot) do
    case DiskSnapshots.held_nodes(disk_snapshot) do
      [] -> create_from_disk_snapshot_archive(sandbox, args, disk_snapshot)
      held -> create_from_held_disk_snapshot(sandbox, args, disk_snapshot, held)
    end
  end

  defp create_from_held_disk_snapshot(sandbox, args, disk_snapshot, held) do
    case Capacity.place_on_node(sandbox, held) do
      {:ok, node_name} ->
        clone_args = Map.put(args, :from_disk_snapshot, disk_snapshot.id)

        case create_call(node_name, clone_args, timeout: @create_timeout) do
          {:ok, data} ->
            DiskSnapshots.touch(disk_snapshot, node_name)

            {:ok, node_name,
             Map.merge(data, %{
               "disk_snapshot_id" => disk_snapshot.id,
               "disk_snapshot_copy" => node_name != disk_snapshot.node_name
             })}

          {:error, reason} ->
            Logger.warning("sandboxes: create from disk snapshot failed",
              sandbox_id: sandbox.id,
              disk_snapshot_id: disk_snapshot.id,
              node: node_name,
              reason: inspect(reason)
            )

            DiskSnapshots.forget_if_missing(disk_snapshot, node_name, reason)
            create_after_failed_clone(sandbox, args, node_name, disk_snapshot, reason)
        end

      {:error, :deleted} = deleted ->
        deleted

      {:error, reason} ->
        Logger.info("sandboxes: disk snapshot node cannot take the sandbox, booting elsewhere",
          sandbox_id: sandbox.id,
          disk_snapshot_id: disk_snapshot.id,
          node: Enum.join(held, ","),
          reason: inspect(reason),
          refusals:
            sandbox
            |> Capacity.refusal_reasons(held)
            |> Enum.map_join(",", fn {node_name, refusals} -> "#{node_name}=#{Enum.join(refusals, "+")}" end)
        )

        if user_snapshot?(disk_snapshot) and is_nil(disk_snapshot.archived_at) do
          # Only its holders have it until the upload completes: free room
          # there and let the create's wait place it again.
          Archives.make_node_room(held)
          {:error, :no_capacity}
        else
          create_from_disk_snapshot_archive(sandbox, args, disk_snapshot)
        end
    end
  end

  # A macOS host's own checks (its CI grant, its disk) are final and can
  # refuse a create the server placed, after which the host discards the
  # Restores the snapshot's archive like an archived session's
  # (`place_macos_restore/3`); its overlay needs the image it was saved
  # from, which the host pulls when its template moved on. A host that
  # refuses for room passes it to the next; any other failure leaves the
  # create's record on that host, so the template boots on another.
  defp create_from_macos_snapshot_archive(sandbox, args, %DiskSnapshot{archived_at: %DateTime{}} = disk_snapshot, refused) do
    with {:ok, source} <- Archives.restore_source(disk_snapshot),
         {:ok, node_name} <- place_macos_restore(sandbox, refused, disk_snapshot),
         {:ok, sandbox} <- reload_for_create(sandbox) do
      restore_args = Map.merge(args, %{from_archive: source, template_tag: disk_snapshot.template_tag})

      case node_call(%{sandbox | node_name: node_name}, "create", restore_args, timeout: @macos_restore_timeout) do
        {:ok, data} ->
          DiskSnapshots.touch(disk_snapshot)
          {:ok, node_name, Map.merge(data, %{"disk_snapshot_id" => disk_snapshot.id, "disk_snapshot_archive" => true})}

        {:error, reason} ->
          sandbox = release_node(sandbox)

          cond do
            host_refused?(reason) ->
              create_from_macos_snapshot_archive(sandbox, args, disk_snapshot, [node_name | refused])

            user_snapshot?(disk_snapshot) ->
              Logger.warning("sandboxes: create from a macOS user snapshot archive failed",
                sandbox_id: sandbox.id,
                disk_snapshot_id: disk_snapshot.id,
                node: node_name,
                reason: inspect(reason)
              )

              {:error, {:snapshot_restore_failed, reason}}

            true ->
              Logger.warning("sandboxes: create from a macOS disk snapshot archive failed, booting the template",
                sandbox_id: sandbox.id,
                disk_snapshot_id: disk_snapshot.id,
                node: node_name,
                reason: inspect(reason)
              )

              create_on_macos_host(sandbox, args, &place_macos_create/2, @create_timeout, [node_name | refused])
          end
      end
    else
      {:error, :deleted} = error ->
        error

      {:error, reason} = error ->
        Logger.info("sandboxes: no macOS host can restore the disk snapshot archive",
          sandbox_id: sandbox.id,
          disk_snapshot_id: disk_snapshot.id,
          reason: inspect(reason)
        )

        if user_snapshot?(disk_snapshot),
          do: error,
          else: create_on_macos_host(sandbox, args, &place_macos_create/2, @create_timeout, refused)
    end
  end

  # A user snapshot without an archive yet waits for a host holding it,
  # inside the create's capacity wait, rather than booting the template.
  defp create_from_macos_snapshot_archive(_sandbox, _args, %DiskSnapshot{expires_at: %DateTime{}}, _refused),
    do: {:error, :no_capacity}

  defp create_from_macos_snapshot_archive(sandbox, args, %DiskSnapshot{}, refused),
    do: create_on_macos_host(sandbox, args, &place_macos_create/2, @create_timeout, refused)

  # VM itself. The create, or the restore, moves on to the next host
  # instead of failing. Placement recorded the host's incarnation, which
  # the host checks.
  defp create_on_macos_host(sandbox, args, place, timeout, refused) do
    with {:ok, node_name} <- place.(sandbox, refused),
         {:ok, sandbox} <- reload_for_create(sandbox) do
      case macos_create_call(%{sandbox | node_name: node_name}, args, timeout, @macos_create_reconnects) do
        {:ok, data} ->
          {:ok, node_name, data}

        {:error, @archived_image_pulling <> _image} ->
          KeyValueStore.put(archived_image_pull_key(args.template_tag), node_name,
            ttl: @archived_image_pull_ttl,
            persist_across_deployments: true
          )

          {:error, {:host_busy, :archived_image_pulling}}

        # The Mac's pull failed. Forget it, so the next resume does not keep
        # landing on a Mac whose pulls fail (every one on encrypted stores
        # until 2026-12-19) and placement picks one again.
        {:error, @archived_image_pull_failed <> _detail} = error ->
          KeyValueStore.invalidate(archived_image_pull_key(args.template_tag), persist_across_deployments: true)
          error

        {:error, reason} = error ->
          if host_refused?(reason) do
            Logger.info("sandboxes: macOS host refused the create, trying the next one",
              sandbox_id: sandbox.id,
              node: node_name,
              reason: inspect(reason)
            )

            sandbox
            |> release_node()
            |> create_on_macos_host(args, place, timeout, [node_name | refused])
            |> after_host_refusal(reason)
          else
            error
          end
      end
    end
  end

  # A host keeps running a create whose connection dropped (a server
  # rollout closes every node socket), and holds the sandbox's execution
  # reservation meanwhile, which refused the create on every other host.
  # So the same create goes again to that host once it reconnects: the host
  # runs creates one at a time, and answers one it already ran with the same
  # arguments as done. On 2026-11-30, 3 of the 9 macOS create failures since
  # 11-26 came from the 13:55 rollout. It waits for a connection other than
  # the one the create went out on (`Nodes.await_reconnect/3`).
  defp macos_create_call(sandbox, args, timeout, reconnects) do
    sent_on =
      case Nodes.lookup(sandbox.node_name) do
        {:ok, pid, _info} -> pid
        _ -> nil
      end

    case node_call(sandbox, "create", args, timeout: timeout) do
      {:error, reason} = error when reason in [:not_connected, :node_disconnected] and reconnects > 0 ->
        case Nodes.await_reconnect(sandbox.node_name, sent_on, @reconnect_wait_ms) do
          {:ok, _pid, _info} ->
            Logger.info("sandboxes: macOS host dropped the create, sending it again",
              sandbox_id: sandbox.id,
              node: sandbox.node_name,
              reason: inspect(reason)
            )

            macos_create_call(sandbox, args, timeout, reconnects - 1)

          _ ->
            error
        end

      result ->
        result
    end
  end

  # A server rollout closes every node socket, but the node keeps restoring
  # (lifecycle commands run detached from the connection) until
  # `expires_at_unix`. So the restore is followed on that node once it
  # reconnects, through its `status`, up to the same deadline. It is never
  # restored on another node meanwhile: two copies race for the archive
  # (`reconcile_reported/3`). A Linux node refuses a second create under an id
  # it holds, so the create goes again only when the node does not hold the
  # sandbox: the command never reached it, or the restore failed there.
  defp restore_call(sandbox, node_name, args, deadline, resent? \\ false) do
    case create_call(node_name, args, timeout: max(deadline - System.monotonic_time(:millisecond), 0)) do
      {:error, reason} when reason in [:not_connected, :node_disconnected] ->
        Logger.info("sandboxes: restore lost its node connection, following it on the node",
          sandbox_id: sandbox.id,
          node: node_name,
          reason: inspect(reason)
        )

        follow_restore(sandbox, node_name, args, deadline, resent?, {:error, reason})

      result ->
        result
    end
  end

  defp follow_restore(sandbox, node_name, args, deadline, resent?, last) do
    remaining = deadline - System.monotonic_time(:millisecond)

    with true <- remaining > 0,
         {:ok, _pid, node_info} <- Nodes.await_lookup(node_name, min(@reconnect_wait_ms, remaining)) do
      case Nodes.call(node_name, "status", %{sandbox_id: sandbox.id}, []) do
        {:ok, %{"state" => "running"} = info} ->
          # The answer that would say whether the memory is still loading was
          # lost, so the archive is kept until `memory_loaded`, as when a
          # report adopts the restore (`keep_restore_archive/2`).
          {:ok, %{"template_tag" => info["template_tag"], "memory_pending" => true}}

        {:ok, %{"state" => "creating"}} ->
          Process.sleep(min(restore_poll_ms(), remaining))
          follow_restore(sandbox, node_name, args, deadline, resent?, last)

        {:ok, %{"state" => "error"} = info} ->
          {:error, info["error"] || "restore failed on the node"}

        {:error, reason} = error when reason in [:not_connected, :node_disconnected] ->
          follow_restore(sandbox, node_name, args, deadline, resent?, error)

        {:error, "sandbox not found" <> _} when not resent? ->
          resend_restore(sandbox, Map.put(node_info, :name, node_name), args, deadline, last)

        {:error, _reason} ->
          last

        {:ok, _info} ->
          last
      end
    else
      _ -> last
    end
  end

  # A node that lost the restore may be a new daemon Pod, back at its floor,
  # which nothing grew for this restore.
  defp resend_restore(sandbox, %{name: node_name} = node, args, deadline, last) do
    case Capacity.hold_charged(node, max(deadline - System.monotonic_time(:millisecond), 0)) do
      :ok ->
        restore_call(sandbox, node_name, args, deadline, true)

      {:error, reason} ->
        Logger.warning("sandboxes: not sending a lost restore again, its node cannot hold it",
          sandbox_id: sandbox.id,
          node: node_name,
          reason: inspect(reason)
        )

        last
    end
  end

  defp restore_poll_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:restore_poll_ms, @restore_poll_ms)

  defp place_macos_create(sandbox, []), do: Capacity.place(sandbox)
  defp place_macos_create(sandbox, refused), do: Capacity.place(sandbox, &(&1.name not in refused))

  defp snapshot_missing?(reason), do: is_binary(reason) and String.contains?(reason, "disk snapshot not found")

  defp create_from_held_macos_snapshot(sandbox, args, disk_snapshot, retry_reconnect?) do
    held = DiskSnapshots.held_nodes(disk_snapshot)

    with {:ok, node_name} <- Capacity.place(sandbox, &(&1.name in held), disk_snapshot: disk_snapshot.id),
         {:ok, sandbox} <- reload_for_create(sandbox) do
      clone_args = Map.put(args, :from_disk_snapshot, disk_snapshot.id)

      case node_call(%{sandbox | node_name: node_name}, "create", clone_args, timeout: @create_timeout) do
        {:ok, data} ->
          DiskSnapshots.touch(disk_snapshot, node_name)
          {:ok, node_name, Map.put(data, "disk_snapshot_id", disk_snapshot.id)}

        {:error, reason} ->
          Logger.warning("sandboxes: create from a macOS disk snapshot failed",
            sandbox_id: sandbox.id,
            disk_snapshot_id: disk_snapshot.id,
            node: node_name,
            reason: inspect(reason)
          )

          DiskSnapshots.forget_if_missing(disk_snapshot, node_name, reason)

          sandbox
          |> release_node()
          |> create_after_failed_macos_clone(args, disk_snapshot, node_name, reason, retry_reconnect?)
      end
    else
      {:error, :deleted} = error ->
        error

      {:error, reason} ->
        Logger.info("sandboxes: no macOS host holding the disk snapshot can take the sandbox",
          sandbox_id: sandbox.id,
          disk_snapshot_id: disk_snapshot.id,
          node: Enum.join(held, ","),
          reason: inspect(reason)
        )

        # Copy it out ahead of the project's next spawn, as a Linux miss does.
        DiskSnapshots.queue_copies(disk_snapshot)
        create_from_macos_snapshot_archive(sandbox, args, disk_snapshot, [])
    end
  end

  # A host whose daemon restarted (a rollout) is back within seconds, and
  # its clone beats the archive's download by a minute. The host also holds
  # the sandbox's execution reservation until the create is deleted there,
  # which refused the restore on every other host (2026-11, during a
  # tart-kubelet rollout).
  defp create_after_failed_macos_clone(sandbox, args, disk_snapshot, node_name, reason, true = _retry_reconnect?)
       when reason in [:not_connected, :node_disconnected] do
    if reconnected_and_cleared?(sandbox, node_name),
      do: create_from_held_macos_snapshot(sandbox, args, disk_snapshot, false),
      else: create_after_failed_macos_clone(sandbox, args, disk_snapshot, node_name, reason, false)
  end

  # The host keeps a failed create's record until it deletes it, so the
  # template boots on another host, unless the host had no snapshot and so
  # created nothing.
  defp create_after_failed_macos_clone(sandbox, args, disk_snapshot, node_name, reason, _retry_reconnect?) do
    DiskSnapshots.queue_copies(disk_snapshot)
    refused = if snapshot_missing?(reason), do: [], else: [node_name]
    create_from_macos_snapshot_archive(sandbox, args, disk_snapshot, refused)
  end

  # Waits for a macOS host that dropped a create to come back, then deletes
  # whatever the create left there, which releases its reservation. A
  # restarted daemon deletes it itself before it reconnects; a host whose
  # connection only dropped may still be running it. The delete answers
  # success for a sandbox the host does not hold.
  defp reconnected_and_cleared?(sandbox, node_name) do
    with {:ok, _pid, _info} <- Nodes.await_lookup(node_name, @reconnect_wait_ms),
         {:ok, _data} <- node_call(%{sandbox | node_name: node_name}, "delete", %{sandbox_id: sandbox.id}, []) do
      true
    else
      _ -> false
    end
  end

  # A capacity refusal, plain or with the host's reason. One joined with
  # another error (a line break) is not only a refusal.
  defp host_refused?(:no_capacity), do: true
  defp host_refused?("macOS sandbox capacity unavailable: " <> detail), do: not String.contains?(detail, "\n")
  defp host_refused?(_reason), do: false

  # A restore every Mac turned down, one of them because pulling the image
  # the archive was made on would leave too little disk, says so rather than
  # that every host is busy: a whole earlier image is 60 to 170 GB.
  defp after_host_refusal({:error, :no_capacity}, @archived_image_refusal <> _detail),
    do: {:error, {:host_busy, :archived_image_room}}

  defp after_host_refusal(result, _reason), do: result

  defp create_after_failed_clone(
         sandbox,
         args,
         _node_name,
         %DiskSnapshot{archived_at: %DateTime{}} = disk_snapshot,
         _reason
       ) do
    sandbox |> release_node() |> create_from_disk_snapshot_archive(args, disk_snapshot)
  end

  defp create_after_failed_clone(sandbox, _args, node_name, %DiskSnapshot{expires_at: %DateTime{}}, reason),
    do: fail_user_snapshot_restore(sandbox, node_name, reason)

  defp create_after_failed_clone(sandbox, args, node_name, %DiskSnapshot{}, reason) do
    create_template_after_failure(sandbox, args, node_name, reason)
  end

  # A node that went away during the create (its daemon restarted, or it
  # left) would fail the template boot too, so it boots on another node. A
  # restarted daemon errors the jail it interrupted, and the report of an
  # errored jail on a node the row is not on deletes it.
  defp create_template_after_failure(sandbox, args, node_name, reason)
       when reason in [:not_connected, :node_disconnected] do
    sandbox = release_node(sandbox)

    with {:ok, other} <- Capacity.place(sandbox, &(&1.name != node_name)),
         {:ok, sandbox} <- reload_for_create(sandbox),
         {:ok, data} <- node_call(%{sandbox | node_name: other}, "create", args, timeout: @create_timeout) do
      {:ok, other, data}
    end
  end

  # A create the server stopped waiting for (a timeout) can still be running
  # or done on the node, which refuses a second create under the same id
  # ("sandbox already exists"). The node's delete waits for that create and
  # removes it, and succeeds for an id the node does not hold.
  defp create_template_after_failure(sandbox, args, node_name, _reason) do
    with {:ok, _data} <- Nodes.call(node_name, "delete", %{sandbox_id: sandbox.id}, []),
         {:ok, data} <- create_call(node_name, args, timeout: @create_timeout) do
      {:ok, node_name, data}
    end
  end

  defp create_from_disk_snapshot_archive(sandbox, args, %DiskSnapshot{archived_at: %DateTime{}} = disk_snapshot) do
    with {:ok, source} <- Archives.restore_source(disk_snapshot),
         {:ok, node_name} <- place_restore(sandbox, disk_snapshot, archive_cache_nodes(Map.get(args, :caches, []))) do
      # The node gives up on the restore when the server stops waiting for
      # it, instead of finishing it in the background (up to 15 minutes).
      expires_at = DateTime.add(DateTime.utc_now(), @restore_timeout, :millisecond)
      restore_args = Map.merge(args, %{from_archive: source, expires_at_unix: DateTime.to_unix(expires_at)})

      case create_call(node_name, restore_args, timeout: @restore_timeout) do
        {:ok, data} ->
          DiskSnapshots.touch(disk_snapshot)
          # Every node holding it was full or failed: copy it out ahead of
          # the project's next spawn.
          DiskSnapshots.queue_copies(disk_snapshot)
          {:ok, node_name, Map.merge(data, %{"disk_snapshot_id" => disk_snapshot.id, "disk_snapshot_archive" => true})}

        # The node holds the reservation already, so the template boots there,
        # unless the node itself went away.
        {:error, reason} ->
          Logger.warning("sandboxes: create from a disk snapshot archive failed",
            sandbox_id: sandbox.id,
            disk_snapshot_id: disk_snapshot.id,
            node: node_name,
            reason: inspect(reason)
          )

          if user_snapshot?(disk_snapshot),
            do: fail_user_snapshot_restore(sandbox, node_name, reason),
            else: create_template_after_failure(sandbox, args, node_name, reason)
      end
    else
      {:error, :deleted} = deleted ->
        deleted

      # A user snapshot's refusal is the create's to wait out.
      {:error, reason} = error ->
        Logger.info("sandboxes: no node can create the sandbox from the disk snapshot archive",
          sandbox_id: sandbox.id,
          disk_snapshot_id: disk_snapshot.id,
          reason: inspect(reason)
        )

        if user_snapshot?(disk_snapshot), do: error, else: place_and_create(sandbox, args, nil)
    end
  end

  # Neither a node copy nor an archive: a user snapshot is lost.
  defp create_from_disk_snapshot_archive(_sandbox, _args, %DiskSnapshot{expires_at: %DateTime{}}),
    do: {:error, {:snapshot_restore_failed, :no_copy}}

  defp create_from_disk_snapshot_archive(sandbox, args, %DiskSnapshot{}), do: place_and_create(sandbox, args, nil)

  # A template the node installs on demand (the `ci` template without its
  # installer DaemonSet) is installed before the create, outside its
  # deadline: pulling the `ci` image took 140 s on staging.
  defp install_template(node_name, %Sandbox{template: template} = sandbox) do
    with {:ok, sent_on, node} <- Nodes.lookup(node_name),
         %{} = install <- install_args(node, sandbox) do
      started = System.monotonic_time(:millisecond)

      case install_template_call(node_name, install, sent_on) do
        {:ok, data} ->
          verb = if data["installed"], do: "installed", else: "already present"

          Logger.info("sandboxes: on-demand template #{verb}",
            node: node_name,
            template: template,
            tag: install.tag,
            duration_ms: System.monotonic_time(:millisecond) - started
          )

          :ok

        {:error, reason} = error ->
          Logger.warning("sandboxes: template install failed",
            node: node_name,
            template: template,
            tag: install.tag,
            reason: inspect(reason)
          )

          error
      end
    else
      {:error, :image_not_runnable} = error -> error
      _holds_it_or_disconnected -> :ok
    end
  end

  # A server rollout closes the node's socket, but the node finishes the
  # install (it runs detached from the connection) and shares one in-flight
  # install among callers. So the same install goes once more after the node
  # reconnects: it joins the running one or answers already present. On
  # 2026-12-11 a production Claude Code session failed this way during a 40 s
  # account image install.
  defp install_template_call(node_name, install, sent_on) do
    case Nodes.call(node_name, "install_template", install, timeout: @install_template_timeout) do
      {:error, reason} = error when reason in [:not_connected, :node_disconnected] ->
        case Nodes.await_reconnect(node_name, sent_on, @reconnect_wait_ms) do
          {:ok, _pid, _info} ->
            Logger.info("sandboxes: node dropped the template install, sending it again",
              node: node_name,
              tag: install.tag,
              reason: inspect(reason)
            )

            Nodes.call(node_name, "install_template", install, timeout: @install_template_timeout)

          _ ->
            error
        end

      result ->
        result
    end
  end

  # A converted account image the node does not hold yet comes from its
  # artifact through a presigned URL, which only the node sees: the logs name
  # the tag, a prefix of the artifact's digest.
  defp install_args(node, %Sandbox{template: template, account_id: account_id}) do
    if Images.sandbox_template?(template) do
      account = Repo.get(Account, account_id)

      with false <- Capacity.holds_template?(node, template),
           %Account{} <- account,
           {:ok, %{artifact: %{"key" => key, "sha256" => sha256}}} <- Images.runnable(account, template) do
        %{
          name: template,
          tag: binary_part(sha256, 0, 12),
          artifact: %{url: Storage.generate_download_url(key, account, expires_in: 1800), sha256: sha256},
          rootfs_bytes: Images.sandbox_rootfs_bytes()
        }
      else
        true -> nil
        _expired_or_gone -> {:error, :image_not_runnable}
      end
    else
      Capacity.installable_template(node, template)
    end
  end

  # Gives back the node `Capacity.place_on_node/2` reserved, so the sandbox
  # can be placed anew: the reservation is the row's `node_name`.
  # Touches the row, which a node may have held for longer than
  # `fail_abandoned_creates/0` leaves a create without one alone.
  defp release_node(%Sandbox{id: id} = sandbox) do
    Repo.update_all(from(s in Sandbox, where: s.id == ^id), set: [node_name: nil, updated_at: now()])
    %{sandbox | node_name: nil}
  end

  # An archive in an in-rack store is served over its site's private
  # network, so only nodes at that site can download it. `archive` is the
  # sandbox itself, or the disk snapshot it is created from. An archive with
  # a memory image resumes warm only on a node whose snapshot compatibility
  # matches the one that wrote it, taking the node it was archived from only
  # when no other can; when none of them is connected or has room, it cold
  # boots its disks on another, unless its disks were not synced
  # (`Archives.warm_only?/1`), which waits for one.
  # `prefer` names nodes tried first when they have room, such as the nodes
  # that would attach the new sandbox's cache.
  defp place_restore(sandbox, archive \\ nil, prefer \\ [])

  defp place_restore(sandbox, archive, prefer) do
    subject = archive || sandbox
    site = Archives.restore_site(subject)
    lazy_disks = lazy_disks_capability(subject)
    on_site = restore_nodes(site, lazy_disks, Archives.sealed?(subject))

    case Archives.memory_compat(subject) do
      nil ->
        filter = if is_nil(site) and is_nil(lazy_disks), do: nil, else: on_site
        place_cold(sandbox, filter, prefer)

      compat ->
        avoid = Enum.uniq(Archives.origin_nodes(subject) ++ Archives.restoring_nodes())
        place_warm(sandbox, on_site, compat, avoid, Archives.warm_only?(subject))
    end
  end

  # A cold restore: any node with room, unless its store's site or its lazy
  # disks narrow them.
  defp place_cold(sandbox, nil, []), do: Capacity.place(sandbox)
  defp place_cold(sandbox, nil, prefer), do: Capacity.place(sandbox, fn _node -> true end, prefer: prefer)
  defp place_cold(sandbox, filter, []), do: Capacity.place(sandbox, filter)
  defp place_cold(sandbox, filter, prefer), do: Capacity.place(sandbox, filter, prefer: prefer)

  # When every node refuses the restore for room while an Orb archive is
  # queued or uploading, the disk it frees arrives within a minute or two
  # (uploads took 80 to 110 s on 2026-12-03, when 38 restores failed in 15
  # minutes waiting for them), so the restore places again until then
  # instead of failing for Amp to retry. It waits inside the restore's own
  # budget, so Amp never waits longer than for a slow restore.
  defp place_restore_waiting(sandbox, deadline) do
    case place_restore(sandbox) do
      {:error, :no_capacity} = refused ->
        poll_ms = restore_room_poll_ms()

        if System.monotonic_time(:millisecond) + poll_ms + @restore_room_reserve_ms < deadline and
             Archives.freeing_room?() do
          Process.sleep(poll_ms)
          sandbox |> Repo.reload!() |> release_node() |> place_restore_waiting(deadline)
        else
          refused
        end

      placed ->
        placed
    end
  end

  defp restore_room_poll_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:restore_room_poll_ms, @restore_room_poll_ms)

  # A Mac already running the archived image restores without a pull. A
  # restore never claims a warm VM.
  # `archive` is the sandbox itself, or the disk snapshot it is created from.
  defp place_macos_restore(sandbox, refused, archive \\ nil) do
    subject = archive || sandbox
    subject = %{subject | template: Xcode.restore_template(subject.template)}
    site = Archives.restore_site(subject)

    restores = fn node ->
      (is_nil(site) or Sites.shard_storage_site(node.name) == site) and MacosCapacity.restores?(node, subject) and
        node.name not in refused
    end

    # Then the Mac that pulled the archived image, or is pulling it: another
    # one would pull it again.
    pulled_on = KeyValueStore.get(archived_image_pull_key(subject.template_tag), persist_across_deployments: true)

    with {:error, :no_capacity} <-
           MacosCapacity.place(sandbox, &(restores.(&1) and MacosCapacity.runs_image?(&1, subject)), claims_warm: false),
         {:error, :no_capacity} <- place_on(sandbox, pulled_on, restores) do
      MacosCapacity.place(sandbox, restores, claims_warm: false)
    end
  end

  defp place_on(sandbox, node_name, restores) when is_binary(node_name),
    do: MacosCapacity.place(sandbox, &(&1.name == node_name and restores.(&1)), claims_warm: false)

  defp place_on(_sandbox, _node_name, _restores), do: {:error, :no_capacity}

  defp archived_image_pull_key(image), do: ["macos_archived_image_pull", image]

  # An archive with lazy disks, or a sealed one, restores only on nodes
  # that read them.
  defp restore_nodes(site, lazy_disks, sealed?) do
    fn node ->
      (is_nil(site) or Sites.shard_storage_site(node.name) == site) and
        (is_nil(lazy_disks) or Map.get(node, lazy_disks) == true) and
        (not sealed? or Map.get(node, :sealed_archives) == true)
    end
  end

  # The hello flag of the nodes that restore the archive's lazy disks: a
  # disk snapshot's hold no memory image ahead of them.
  defp lazy_disks_capability(subject) do
    cond do
      not Archives.lazy_disks?(subject) -> nil
      match?(%DiskSnapshot{}, subject) -> :lazy_disk_snapshots
      true -> :lazy_disks
    end
  end

  # Why each Linux node refused a create or an archive's restore for room,
  # for its log, in the disk snapshot refusal's format.
  defp placement_refusals(%Sandbox{platform: :linux} = sandbox, :no_capacity) do
    sandbox
    |> Capacity.refusal_reasons(Enum.map(Capacity.ready_nodes(sandbox.template), & &1.name))
    |> Enum.map_join(",", fn {node_name, refusals} -> "#{node_name}=#{Enum.join(refusals, "+")}" end)
  end

  defp placement_refusals(_sandbox, _reason), do: nil

  # A create or archive restore every node or host refused for room, for the
  # "Linux sandboxes refused for room fleet-wide" alert. On 2026-12-02 every Linux node refused
  # restores on its disk budget for two hours and nothing paged.
  defp count_refusal(%Sandbox{platform: platform}, operation, :no_capacity) do
    :telemetry.execute([:tuist, :sandboxes, :refused], %{count: 1}, %{platform: platform, operation: operation})
  end

  defp count_refusal(sandbox, operation, {:host_busy, :archived_image_room}),
    do: count_refusal(sandbox, operation, :no_capacity)

  defp count_refusal(_sandbox, _operation, _reason), do: :ok

  # `avoid`: the node the archive was written from and the nodes still
  # loading another restore (`Archives.restoring_nodes/0`).
  #
  # Nodes of one kind full is the same as none connected: the archive cold
  # boots on any node with room, keeping its files and losing its processes.
  # A kernel or microcode rollout splits the fleet into kinds of two or three
  # nodes, and waiting for room on those refused an Orb's every spawn for
  # hours while other nodes stood half empty (2026-11-27).
  defp place_warm(sandbox, on_site, compat, avoid, warm_only) do
    case Capacity.place(sandbox, &(on_site.(&1) and Map.get(&1, :snapshot_compat) == compat), avoid: avoid) do
      {:error, reason} when reason in [:no_node, :no_capacity] and warm_only -> {:error, :no_capacity}
      {:error, reason} when reason in [:no_node, :no_capacity] -> Capacity.place(sandbox, on_site)
      placed -> placed
    end
  end

  @doc """
  Runs `fun` while holding the cluster-wide lock of one sandbox, so the
  lifecycle transitions different processes and replicas issue for the
  same sandbox (the next turn's resume, the pause after its grace period,
  a reclaim, an API call) happen one at a time against a fresh row.
  `wait: false` answers `{:error, :locked}` instead of waiting; callers
  that already hold another sandbox's lock must use it, so two of them
  never wait on each other. Never call this from a node's socket process:
  the node commands issued under the lock are answered through it.
  """
  def with_sandbox_lock(sandbox_id, fun, opts \\ []) when is_binary(sandbox_id) and is_function(fun, 0) do
    retries = if Keyword.get(opts, :wait, true), do: :infinity, else: 0

    case :global.trans({{__MODULE__, sandbox_id}, self()}, fun, [node() | Node.list()], retries) do
      :aborted -> {:error, :locked}
      result -> result
    end
  end

  def ensure_running(%Sandbox{state: :running} = sandbox), do: {:ok, sandbox}

  # A restore or resume in flight holds the lock while the row says
  # `creating` or `resuming`, such as one whose client gave up at the proxy's
  # time limit and sent its command again: wait for it and answer with what
  # it left instead of refusing the sandbox it is bringing up.
  def ensure_running(%Sandbox{state: state, id: id}) when state in [:paused, :archived, :creating, :resuming] do
    with_sandbox_lock(id, fn -> with_fresh(id, &running_or_resume/1) end)
  end

  def ensure_running(%Sandbox{state: state}), do: {:error, {:invalid_state, state}}

  def resume(%Sandbox{id: id}) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn
        %Sandbox{state: state} = sandbox when state in [:paused, :archived] -> running_or_resume(sandbox)
        %Sandbox{state: state} -> {:error, {:invalid_state, state}}
      end)
    end)
  end

  @doc """
  Makes the session's sandbox run and records the residency of `work_id`
  in one step under the sandbox's lock, so a scheduled pause cannot slip
  between the resume and the residency that keeps it running. Pass
  `created: true` when the caller has just created the sandbox.
  """
  def prepare_residency(%Sandbox{id: id}, work_id, opts \\ []) when is_binary(work_id) do
    with_sandbox_lock(id, fn -> with_fresh(id, &prepare_fresh_residency(&1, work_id, opts)) end)
  end

  defp prepare_fresh_residency(sandbox, work_id, opts) do
    admitted? = sandbox.platform == :darwin and (sandbox.state != :running or Keyword.get(opts, :created, false))

    with {:ok, sandbox} <- running_or_resume(sandbox) do
      # A macOS create or resume was just admitted, by the server and
      # under the host's grant check. A grant that closed while the VM
      # booted or restored must not refuse the turn: the VM already holds
      # its slot, and the refusal would only fail the spawn for a retry.
      if admitted?,
        do: record_residency(sandbox, work_id),
        else: sandbox |> begin_residency(work_id) |> move_off_reclaimed_node(sandbox)
    end
  end

  # A node CI reclaims admits no new turn. Pause the idle VM and queue its
  # archive now, so the retried turn restores it on another node instead of
  # waiting for the next allocation observation to pause it.
  defp move_off_reclaimed_node(
         {:error, :no_capacity} = error,
         %Sandbox{state: :running, residency_work_id: nil} = sandbox
       ) do
    if Capacity.ci_reclaim?(sandbox.node_name) and not commands_running?(sandbox) do
      with {:ok, paused} <- do_pause(sandbox), do: Archives.move_off(paused)
    end

    error
  end

  defp move_off_reclaimed_node(result, _sandbox), do: result

  defp with_fresh(id, fun) do
    case get_sandbox_by_id(id) do
      %Sandbox{} = sandbox -> fun.(sandbox)
      nil -> {:error, :not_found}
    end
  end

  defp running_or_resume(%Sandbox{state: :running} = sandbox), do: {:ok, sandbox}

  # A free account that spent its minutes could otherwise keep working in the
  # sandboxes it already has: every pause ends a run, and every resume starts
  # another. Internal resumes (`resume_after_snapshot/1`,
  # `sync_paused_disks/1`) call `do_resume/2` and are not refused.
  defp running_or_resume(%Sandbox{state: state} = sandbox) when state in [:paused, :archived] do
    if resume_allowance_exhausted?(sandbox), do: {:error, :allowance_exhausted}, else: wake(sandbox)
  end

  defp running_or_resume(%Sandbox{platform: :linux, state: :error, error_message: "firecracker exited" <> _} = sandbox)
       when is_binary(sandbox.node_name) do
    with {:ok, sandbox} <- recover(sandbox), do: running_or_resume(sandbox)
  end

  defp running_or_resume(%Sandbox{state: state}), do: {:error, {:invalid_state, state}}

  defp resume_allowance_exhausted?(%Sandbox{account_id: nil}), do: false

  defp resume_allowance_exhausted?(%Sandbox{account_id: account_id} = sandbox) do
    allowance_exhausted?(Repo.get!(Account, account_id), sandbox)
  end

  defp wake(%Sandbox{state: :paused} = sandbox) do
    case sandbox |> do_resume() |> start_lifetime() do
      # Its own node has no room for it (CI filling it or reserving it), and
      # a paused sandbox can only resume there until it is archived: queue
      # that, so a later resume restores it on any node with room. A resume
      # the node admits before the upload ends cancels it. A macOS VM still
      # resident on its host is not archived (`Archives.archivable?/1`).
      # A cached jail's archive is already current, so the sandbox restores
      # on another node in this same call: dropping it in a job and waiting
      # for the caller's retry added 8 to 135 s to such resumes in
      # production (2026-12-11), on top of the restore.
      {:error, reason} = error when reason == :no_capacity or (is_tuple(reason) and elem(reason, 0) == :host_busy) ->
        case Archives.drop_cached_locked(sandbox.id) do
          {:ok, %Sandbox{state: :archived} = archived} ->
            wake(archived)

          {:ok, :skipped} ->
            Archives.move_off(sandbox)
            error
        end

      result ->
        result
    end
  end

  defp wake(%Sandbox{state: :archived} = sandbox), do: sandbox |> restore() |> start_lifetime()

  # A Linux sandbox whose VM died under it (sandboxd saw its Firecracker
  # exit: an OOM kill, a crash) still has its disks on its node. The node
  # marks it paused for a cold boot on them (`recover`), so the next turn
  # gets its files back instead of a stranded sandbox; its processes are
  # gone. sandboxd refuses it when the disks are not whole, and the
  # sandbox then stays errored as before.
  defp recover(sandbox) do
    case node_call(sandbox, "recover", %{sandbox_id: sandbox.id}, timeout: 30_000) do
      {:ok, _} ->
        Logger.info("sandboxes: recovered a sandbox whose VM died",
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          reason: sandbox.error_message
        )

        update_sandbox(sandbox, %{state: :paused, paused_at: now(), paused_for_room: false, error_message: nil})

      {:error, reason} ->
        Logger.warning("sandboxes: could not recover a sandbox whose VM died",
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          reason: inspect(reason)
        )

        {:error, {:invalid_state, :error}}
    end
  end

  # A sandbox with a lifetime runs at most that long after each resume, so
  # one that expired and is used again gets a whole lifetime.
  defp start_lifetime({:ok, %Sandbox{state: :running, lifetime_seconds: seconds} = sandbox}) when is_integer(seconds) do
    sandbox |> Sandbox.lifetime_changeset(seconds) |> Repo.update()
  end

  defp start_lifetime(result), do: result

  defp do_resume(sandbox, opts \\ [])

  defp do_resume(%Sandbox{state: :paused, node_name: node_name} = sandbox, opts) when is_binary(node_name) do
    started = System.monotonic_time(:millisecond)

    with :ok <- egress_enforced(sandbox),
         :ok <- template_allowed(sandbox),
         {:ok, sandbox} <- Capacity.admit(sandbox, opts) do
      admitted = System.monotonic_time(:millisecond)

      case node_call(sandbox, "resume", %{sandbox_id: sandbox.id}, timeout: @resume_timeout) do
        {:ok, data} ->
          Logger.info("sandboxes: sandbox resumed",
            sandbox_id: sandbox.id,
            node: node_name,
            restore_ms: data["restore_ms"],
            admit_ms: admitted - started,
            node_call_ms: System.monotonic_time(:millisecond) - admitted
          )

          sandbox
          |> update_sandbox(%{state: :running, paused_at: nil, last_active_at: now(), error_message: nil})
          |> schedule_idle_pause(:start)

        {:error, :no_capacity} ->
          # CI can revoke the grant after server admission. The host refused
          # the launch, so the checkpoint remains retryable. Keep the residency
          # charge until an authoritative host report confirms its release.
          {:ok, _} = update_sandbox(sandbox, %{state: :paused, error_message: nil})
          {:error, {:host_busy, :ci}}

        # The snapshot is intact on the node's disk; a node that is away or
        # slow is not a reason to give the sandbox up.
        {:error, reason} when reason in @transient_node_errors ->
          {:ok, _} = update_sandbox(sandbox, %{state: if(sandbox.platform == :darwin, do: :resuming, else: :paused)})
          {:error, reason}

        {:error, reason} ->
          {:ok, _} = update_sandbox(sandbox, %{state: :error, error_message: error_message(reason)})
          {:error, reason}
      end
    end
  end

  defp do_resume(%Sandbox{state: :paused}, _opts), do: {:error, :no_node}

  # A restored sandbox runs again, so the restore is admitted against the
  # account's CPU and memory like a create, and then placed on any node with
  # room and cold booted on the archived disks.
  defp restore(%Sandbox{state: :archived} = sandbox) do
    with :ok <- restore_not_held(sandbox),
         :ok <- template_allowed(sandbox),
         {:ok, source} <- Archives.restore_source(sandbox),
         {:ok, creating} <-
           Concurrency.admit(sandbox.account_id, sandbox, fn ->
             update_sandbox(sandbox, %{state: :creating, node_name: nil, error_message: nil})
           end) do
      boot(creating, {:archive, source})
    end
  end

  defp restore_not_held(%Sandbox{platform: :darwin} = sandbox) do
    case KeyValueStore.get(macos_restore_failure_key(sandbox), persist_across_deployments: true) do
      nil -> :ok
      _reason -> {:error, {:host_busy, :archive_restore_failed}}
    end
  end

  defp restore_not_held(_sandbox), do: :ok

  @doc """
  Pauses a running sandbox.
  """
  def pause(%Sandbox{id: id}) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn
        %Sandbox{state: :running} = sandbox -> do_pause(sandbox)
        %Sandbox{state: state} -> {:error, {:invalid_state, state}}
      end)
    end)
  end

  @doc """
  Saves a user snapshot of the sandbox's disks (`DiskSnapshots.save_user/2`,
  with `attrs` its expiry, name, guest grant and creator) under the sandbox's
  lock, so no resume or pause slips between the pause and the save. A paused
  sandbox is saved as it is. A running one is paused for the save, which
  syncs its disks, and resumed right after, whether the save worked or not.
  On Linux its processes keep running across that; a macOS host saves only a
  stopped VM, so a running Mac cold boots and loses its processes. A resume
  that fails, such as for room, leaves it paused for the next command to
  resume; the snapshot stands. `opts` go to `DiskSnapshots.save_user/3`,
  such as how long it waits for its node to free disk; a running sandbox
  stays paused while it does.
  """
  def snapshot(%Sandbox{id: id}, attrs, opts \\ []) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn
        %Sandbox{state: :running} = sandbox ->
          with {:ok, paused} <- do_pause(sandbox) do
            result = DiskSnapshots.save_user(paused, attrs, opts)
            resume_after_snapshot(id)
            result
          end

        %Sandbox{state: :paused} = sandbox ->
          DiskSnapshots.save_user(sandbox, attrs, opts)

        %Sandbox{state: state} ->
          {:error, {:invalid_state, state}}
      end)
    end)
  end

  # The save may have changed the row (a Mac's `resident`), so read it again.
  # Not `running_or_resume/1`: the snapshot is no new use of the sandbox, so
  # it keeps its lifetime.
  defp resume_after_snapshot(id) do
    case with_fresh(id, &do_resume/1) do
      {:ok, _running} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: a sandbox paused for a snapshot did not resume",
          sandbox_id: id,
          reason: inspect(reason)
        )
    end
  end

  @doc """
  Pauses the sandbox only if it is still running with no residency (and,
  with `:residency_epoch`, only if no residency started or ended since
  that epoch), checked against the row under the sandbox's lock. Answers
  `{:ok, :skipped}` when the sandbox is no longer idle. `wait: false`
  skips a sandbox whose lock is held, which is how a reclaim running
  under another sandbox's lock avoids waiting on it.
  """
  def pause_idle(sandbox_id, opts \\ []) when is_binary(sandbox_id) do
    epoch = Keyword.get(opts, :residency_epoch)

    with_sandbox_lock(
      sandbox_id,
      fn ->
        with_fresh(sandbox_id, fn
          # A simulator's Mac runs until `Simulators.reap/0` deletes it with
          # its last simulator: paused, its slot went to CI and the next
          # device action waited for room, or lost its simulators to an
          # archive (2026-12-21). Marek's decision, 2026-12-21.
          %Sandbox{simulator_host: true} ->
            {:ok, :skipped}

          %Sandbox{state: :running, residency_work_id: nil} = sandbox
          when is_nil(epoch) or sandbox.residency_epoch == epoch ->
            # An agent turn can take over the residency of running commands;
            # the commands still keep the sandbox up when that turn ends.
            if commands_running?(sandbox), do: {:ok, :skipped}, else: do_pause(sandbox)

          %Sandbox{} ->
            {:ok, :skipped}
        end)
      end,
      wait: Keyword.get(opts, :wait, true)
    )
  end

  @doc """
  Gives a sandbox with a lifetime (one created through the account API) a
  new one, `seconds` from now, or its current length again when `seconds`
  is nil. Answers `{:error, :no_lifetime}` for one without a lifetime, such
  as an Amp Orb's or a Claude session's, whose integration ends it.

  Commands running without a timeout of their own get the new expiry as
  their deadline when it is later than their current one, so extending a
  sandbox keeps a long-running server such as serve-sim running with it.
  Commands started with an explicit timeout keep it.
  """
  def extend(%Sandbox{id: id}, seconds) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn
        %Sandbox{lifetime_seconds: nil} ->
          {:error, :no_lifetime}

        %Sandbox{state: state} when state in [:deleted, :error] ->
          {:error, {:invalid_state, state}}

        %Sandbox{} = sandbox ->
          Repo.transaction(fn -> extend_lifetime(sandbox, seconds || sandbox.lifetime_seconds) end)
      end)
    end)
  end

  defp extend_lifetime(%Sandbox{id: id} = sandbox, seconds) do
    case sandbox |> Sandbox.lifetime_changeset(seconds) |> Repo.update() do
      {:ok, extended} ->
        Repo.update_all(
          from(c in SandboxCommand,
            where:
              c.sandbox_id == ^id and c.status == :running and c.default_timeout and
                c.deadline_at < ^extended.expires_at
          ),
          set: [deadline_at: extended.expires_at, updated_at: DateTime.utc_now(:second)]
        )

        extended

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  @doc """
  Ends the sandboxes whose lifetime ran out: a running one has its commands
  cancelled, each with a note on its stderr, and is paused; a paused one has
  its archive queued, which frees its disk and, on macOS, follows the host's
  eviction of the paused VM. The limit is hard, as an agent extends a
  sandbox it still needs (`extend/2`). The files survive: a resume restores
  the sandbox and starts a new lifetime, and the 30-day retention deletes it
  otherwise. Run every minute by `Workers.ExpireSandboxesWorker`.
  """
  @simulator_host_grace_seconds 900
  @expired_note "tuist: the sandbox's lifetime ended, so this command was cancelled and the sandbox paused and archived with its files. Resuming it (any command does) starts a new lifetime; extend a sandbox before long work with `extend_sandbox` or `POST .../extend`."

  def expire_sandboxes do
    now = now()
    # A failed upload is retried after the archive tier's own backoff.
    retry_before = DateTime.add(now, -5, :minute)

    from(s in Sandbox,
      where:
        s.expires_at <= ^now and is_nil(s.amp_orb_id) and is_nil(s.agent_environment_id) and
          (s.state == :running or
             (s.state == :paused and is_nil(s.archived_at) and is_nil(s.archive_upload_id) and
                (is_nil(s.archive_attempted_at) or s.archive_attempted_at < ^retry_before))),
      order_by: [asc: s.expires_at],
      limit: 100
    )
    |> Repo.all()
    |> Enum.each(&expire/1)
  end

  # A simulator host is never paused or archived: its simulators would keep
  # billing while nothing can use them (`Analytics.simulator_runs/3` counts
  # them until the host's `deleted`), and nothing resumes it. Its iOS
  # simulators are paused instead (`Simulators.pause_host/1`), then it is
  # deleted. One a save keeps (a failed save, a restore landing) is
  # tried again each minute for `@simulator_host_grace_seconds`, after which
  # the Mac goes with whatever is left on it, as Android emulators always do.
  defp expire(%Sandbox{simulator_host: true} = host) do
    grace_over? = DateTime.diff(now(), host.expires_at) >= @simulator_host_grace_seconds

    result = Simulators.pause_host(host)

    if result == :retry and grace_over? do
      Logger.error("sandboxes: deleting a simulator host whose simulators could not be saved", sandbox_id: host.id)
      Simulators.settle_host(host)
    end

    # The last simulator to leave the Mac may have deleted it.
    with true <- result == :ok or grace_over?,
         %Sandbox{} = host <- get_sandbox_by_id(host.id) do
      case delete(host) do
        {:ok, _deleted} ->
          Logger.info("sandboxes: deleted a simulator host whose lifetime ended", sandbox_id: host.id)

        {:error, reason} ->
          Logger.warning("sandboxes: could not delete a simulator host whose lifetime ended: #{inspect(reason)}",
            sandbox_id: host.id
          )
      end
    end
  end

  defp expire(%Sandbox{state: :running, id: id}) do
    result =
      with_sandbox_lock(
        id,
        fn ->
          with_fresh(id, fn
            %Sandbox{state: :running, expires_at: %DateTime{} = at} = sandbox ->
              if DateTime.after?(at, now()) do
                {:ok, :skipped}
              else
                Commands.cancel_expired(sandbox, @expired_note)
                do_pause(sandbox, force: true)
              end

            _sandbox ->
              {:ok, :skipped}
          end)
        end,
        wait: false
      )

    case result do
      {:ok, %Sandbox{state: :paused} = paused} ->
        Logger.info("sandboxes: paused a sandbox whose lifetime ended at #{paused.expires_at}", sandbox_id: id)

      {:error, :locked} ->
        :ok

      {:error, reason} ->
        # Retried every minute; a refusal that repeats keeps the sandbox, its
        # host slot and its billing running past its lifetime.
        Logger.warning("sandboxes: could not pause a sandbox whose lifetime ended: #{inspect(reason)}",
          sandbox_id: id
        )

      _ ->
        :ok
    end
  end

  # A macOS VM is archivable once its host evicted it, about 30 s after the
  # pause; until then the next run tries again.
  defp expire(%Sandbox{state: :paused} = sandbox) do
    if Archives.archivable?(sandbox), do: Archives.request(sandbox)
  end

  @doc """
  Pauses Amp Orbs, agent-environment sandboxes and persistent sandboxes
  that have run too long, which have no lifetime (`expire_sandboxes/0` ends
  only API sandboxes that have one):
  one running #{@max_idle_running_hours} hours with no agent turn or command
  in flight (`pause_idle/2`), and any running #{@max_running_hours} hours,
  cancelling what runs in it. Their integrations resume them on the next
  turn, and a persistent one on its next command, and a paused one holds
  none of the account's limits. Run every five
  minutes by `Workers.PauseLongRunningSandboxesWorker`.
  """
  @ran_too_long_note "tuist: the sandbox ran for #{@max_running_hours} hours, so this command was cancelled and the sandbox paused with its files. The next turn or command resumes it."

  def pause_long_running do
    now = now()
    idle_before = DateTime.add(now, -@max_idle_running_hours, :hour)
    hard_before = DateTime.add(now, -@max_running_hours, :hour)

    from(s in Sandbox,
      where:
        s.state == :running and s.running_since <= ^idle_before and
          (not is_nil(s.amp_orb_id) or not is_nil(s.agent_environment_id) or s.persistent),
      order_by: [asc: s.running_since],
      limit: 100
    )
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      result =
        if DateTime.after?(sandbox.running_since, hard_before),
          do: pause_idle(sandbox.id, wait: false),
          else: stop_run(sandbox, @ran_too_long_note)

      with {:ok, %Sandbox{state: :paused}} <- result do
        Logger.info("sandboxes: paused a sandbox running since #{sandbox.running_since}", sandbox_id: sandbox.id)
      end
    end)
  end

  @spent_note "tuist: free compute is unavailable for this run. The command was cancelled and the sandbox paused with its files. Upgrade the account to continue."

  # Simulator hosts have a separate save protocol in Simulators.pause_spent/0.
  # Check the meter once per account and the verified identity once per creator.
  def pause_spent_sandboxes do
    if Pricing.billing_started?() do
      from(s in Sandbox,
        as: :sandbox,
        where: s.state == :running and s.purpose == :agent and not s.simulator_host and not is_nil(s.account_id),
        where: ^not_thread(),
        select: struct(s, [:id, :account_id, :running_since, :state, :amp_creator_user_id, :amp_orb_id, :inserted_at])
      )
      |> Repo.all()
      |> Repo.preload(account: :subscriptions)
      |> Enum.group_by(& &1.account_id)
      |> Enum.each(fn {_id, [first | _] = runs} -> pause_spent_runs(first.account, runs) end)
    end
  end

  defp pause_spent_runs(nil, _runs), do: :ok

  # Running Orbs claim their creator's month (`FreeCompute` `:claim`).
  defp pause_spent_runs(account, runs) do
    runs
    |> Enum.group_by(fn
      # Unverified Orbs have individual deadlines. Plain sandboxes have none.
      %{amp_creator_user_id: creator, amp_orb_id: id} when creator in [nil, ""] -> {:unverified, id}
      sandbox -> sandbox.amp_creator_user_id
    end)
    |> Enum.each(fn {_creator, [first | _] = group} ->
      if FreeCompute.refused?(FreeCompute.state(account, first, :claim)),
        do: Enum.each(group, &stop_run(&1, @spent_note))
    end)
  end

  @doc """
  Checks a running Orb after creator capture succeeds or fails permanently,
  and pauses the Orb when `FreeCompute` refuses it.
  """
  def enforce_amp_allowance(%Sandbox{} = sandbox, mode \\ :claim) do
    with %Account{} = account <- Repo.get(Account, sandbox.account_id),
         true <- FreeCompute.refused?(FreeCompute.state(account, sandbox, mode)) do
      stop_run(sandbox, @spent_note)
    end
  end

  defp stop_run(%Sandbox{id: id, running_since: since, amp_creator_user_id: creator}, note) do
    with_sandbox_lock(
      id,
      fn ->
        with_fresh(id, fn
          %Sandbox{state: :running, running_since: ^since, amp_creator_user_id: ^creator} = sandbox ->
            Commands.cancel_expired(sandbox, note)
            do_pause(sandbox, force: true)

          _sandbox ->
            {:ok, :skipped}
        end)
      end,
      wait: false
    )
  end

  @doc """
  Bills the archives of sleeping persistent sandboxes as storage: each one
  archived (`state: :archived`) gets usage rows with source `storage`, one
  per clock hour, for the time since its last reading, or since it was archived when that is
  later, times its archive's size (`stored_mib_ms`), and its reading moves to
  now. A paused sandbox still on its node's disk, a restore and a running
  one are not billed for storage. The reading is a conditional update, so two
  runs never bill one interval twice. Run every 15 minutes by
  `Workers.MeterStorageWorker`; the interval between the last run and a
  restore goes unbilled.
  """
  def meter_storage do
    now = now()

    from(s in Sandbox,
      where: s.persistent and s.state == :archived and not is_nil(s.archived_at) and s.archive_bytes > 0,
      order_by: [asc: s.storage_metered_at, asc: s.id]
    )
    |> Repo.all()
    |> Enum.each(&meter_sandbox_storage(&1, now))
  end

  defp meter_sandbox_storage(%Sandbox{} = sandbox, now) do
    from = Enum.max([sandbox.storage_metered_at || sandbox.archived_at, sandbox.archived_at], DateTime)
    duration_ms = now |> DateTime.diff(from, :millisecond) |> max(0) |> min(@max_storage_interval_ms)

    reading =
      if sandbox.storage_metered_at,
        do: dynamic([s], s.storage_metered_at == ^sandbox.storage_metered_at),
        else: dynamic([s], is_nil(s.storage_metered_at))

    query =
      from(s in Sandbox,
        where: s.id == ^sandbox.id and s.state == :archived and s.archived_at == ^sandbox.archived_at,
        where: ^reading
      )

    with true <- duration_ms > 0,
         {1, _} <- Repo.update_all(query, set: [storage_metered_at: now]) do
      now
      |> DateTime.add(-duration_ms, :millisecond)
      |> storage_pieces(now)
      |> Enum.each(fn {start, piece_ms} ->
        UsageEvent.Buffer.insert(%{
          id: UUIDv7.generate(),
          account_id: sandbox.account_id,
          sandbox_id: sandbox.id,
          source: "storage",
          vcpus: 0,
          memory_mb: 0,
          guaranteed_cpu_milli: 0,
          duration_ms: piece_ms,
          used_cpu_ms: 0,
          billed_cpu_ms: 0,
          used_memory_bytes: 0,
          excess_memory_mib_ms: 0,
          stored_mib_ms: div(sandbox.archive_bytes, 1024 * 1024) * piece_ms,
          inserted_at: %{DateTime.to_naive(start) | microsecond: {0, 6}}
        })
      end)
    end
  end

  # `[from, to)` cut at hour boundaries, each piece stamped with its start:
  # the free storage is taken off per hour (`Tuist.Sandboxes.Analytics`), so
  # a reading that covers hours the meter missed bills each hour on its own.
  defp storage_pieces(from, to) do
    from
    |> Stream.unfold(fn start ->
      if DateTime.before?(start, to) do
        next_hour = DateTime.add(%{start | minute: 0, second: 0, microsecond: {0, 6}}, 1, :hour)
        piece_end = Enum.min([next_hour, to], DateTime)
        {{start, DateTime.diff(piece_end, start, :millisecond)}, piece_end}
      end
    end)
    |> Enum.reject(fn {_start, ms} -> ms == 0 end)
  end

  defp commands_running?(%Sandbox{id: id}) do
    Repo.exists?(Commands.holding(from(c in SandboxCommand, where: c.sandbox_id == ^id)))
  end

  # Every pause flushes the guest's page cache first: an archive or disk
  # snapshot keeps only the disks, and the node refuses either one after a
  # pause that did not sync.
  # `force: true` asks a macOS host to pause even while the guest reports
  # work: only for a sandbox past its lifetime or run-time cap, whose commands
  # the caller just cancelled. A leaked guest exec marker otherwise refused
  # every expiry pause of a production Mac for five days (2026-12-01). Linux
  # nodes and older hosts ignore it.
  defp do_pause(sandbox, opts \\ [])

  defp do_pause(%Sandbox{state: :running, node_name: node_name} = sandbox, opts) when is_binary(node_name) do
    case pause_call(sandbox, pause_args(sandbox, opts), @pause_resends) do
      {:ok, data} -> record_pause(sandbox, data)
      :paused_on_node -> record_node_pause(sandbox)
      {:error, reason} -> {:error, reason}
    end
  end

  defp do_pause(%Sandbox{state: :running}, _opts), do: {:error, :no_node}

  defp record_pause(%Sandbox{node_name: node_name} = sandbox, data) do
    Logger.info("sandboxes: sandbox paused",
      sandbox_id: sandbox.id,
      node: node_name,
      snapshot_ms: data["snapshot_ms"],
      mem_bytes: data["mem_bytes"],
      disks_synced: data["disks_synced"]
    )

    # Commit the pause and residency release together. The caller can die
    # after this write; no follow-up request is needed to make it idle.
    query =
      from(s in Sandbox,
        where: s.id == ^sandbox.id and s.state in [:running, :paused] and s.residency_epoch == ^sandbox.residency_epoch,
        select: s
      )

    case Repo.update_all(query,
           set: [
             state: :paused,
             paused_at: now(),
             paused_for_room: false,
             running_since: nil,
             residency_work_id: nil,
             guest_cpu_ms: nil,
             metered_cpu_ms: nil,
             metered_at: nil,
             resident: data["resident"] == true,
             updated_at: now()
           ],
           inc: [residency_epoch: 1]
         ) do
      {1, [paused]} ->
        Events.record_transition(sandbox, paused)
        usage = pause_usage(sandbox, data)
        # A warm pool's unowned host bills nobody (`create_unowned_sandbox/1`).
        if usage && sandbox.account_id, do: UsageEvent.Buffer.insert(usage)
        if Capacity.shared_node?(node_name), do: Capacity.enqueue_reclaim(node_name)
        {:ok, paused}

      {0, []} ->
        # The socket may already have recorded this pause from a report.
        with_fresh(sandbox.id, fn
          %Sandbox{state: :paused, residency_work_id: nil} = paused -> {:ok, paused}
          _ -> {:error, :not_running}
        end)
    end
  end

  # As in `settle_running/1`, the usage since the last report is not billed:
  # the node's answer that carried it was lost with the connection.
  defp record_node_pause(sandbox) do
    case adopt_node_pause(sandbox) do
      {:ok, paused} -> {:ok, paused}
      :error -> {:error, :not_running}
    end
  end

  # A deploy drops every Linux node's socket twice, once as the server pods
  # roll and once as sandboxd upgrades in place, and the node finishes a
  # pause whose socket dropped. Answering `node_disconnected` left the row
  # running on a paused VM, so the API's next resume answered `invalid_state`
  # (2026-12-11: 4 API pauses in the 18:23 and 18:33 deploys). The pause goes
  # again once the node is back on another connection: sandboxd runs one
  # pause per sandbox at a time, so it answers once the first is done, and
  # names the sandbox paused, which the caller then records.
  #
  # A replica that a deploy stops (it closes connections 30 s in) gives up
  # before the node is back, and its caller sees the request fail. The node's
  # next report records the pause (`keep_in_flight_state/3`), and until then a
  # pause sent again, such as the client's retry, finds the node holding the
  # sandbox paused and records that too instead of failing.
  defp pause_call(%Sandbox{platform: :linux} = sandbox, args, resends) do
    sent_on =
      case Nodes.lookup(sandbox.node_name) do
        {:ok, pid, _info} -> pid
        _ -> nil
      end

    case node_call(sandbox, "pause", args, []) do
      {:error, :node_disconnected} = error when resends > 0 -> resend_pause(sandbox, args, sent_on, resends, error)
      result -> paused_on_node(result)
    end
  end

  defp pause_call(sandbox, args, _resends), do: node_call(sandbox, "pause", args, [])

  defp resend_pause(sandbox, args, sent_on, resends, error) do
    case Nodes.await_reconnect(sandbox.node_name, sent_on, @pause_reconnect_wait_ms) do
      {:ok, _pid, _info} ->
        Logger.info("sandboxes: pause lost its node connection, sending it again",
          sandbox_id: sandbox.id,
          node: sandbox.node_name
        )

        pause_call(sandbox, args, resends - 1)

      _ ->
        error
    end
  end

  defp paused_on_node({:error, "sandbox is not running: " <> _ = reason} = result),
    do: if(interrupted_by_pause?(reason), do: :paused_on_node, else: result)

  defp paused_on_node(result), do: result

  defp pause_args(%Sandbox{id: id}, opts) do
    args = %{sandbox_id: id, sync_disks: true}
    if Keyword.get(opts, :force, false), do: Map.put(args, :force, true), else: args
  end

  @doc """
  Pauses a running sandbox even while a turn holds it, for a node drain
  (`Archives.node_drain/2` with `pause_turns: true`), and queues its archive.
  The pause keeps its memory, so the archive restores it warm on another
  node; commands the turn runs before that restore fail. A worker is stopped
  first, as a daemon shutdown does: Anthropic re-queues its session. Answers
  the node's refusal, such as an exec in flight, which a later drain check
  retries.
  """
  def pause_turn(%Sandbox{id: id}) do
    with_sandbox_lock(
      id,
      fn ->
        with_fresh(id, fn
          %Sandbox{state: :running} = sandbox ->
            if sandbox.agent_environment_id, do: stop_worker(sandbox)

            with {:ok, paused} <- do_pause(sandbox) do
              Archives.move_off(paused)
              {:ok, paused}
            end

          %Sandbox{} ->
            {:ok, :skipped}
        end)
      end,
      wait: false
    )
  end

  @doc """
  Refreshes an unsynced paused checkpoint before archiving, through resume
  admission that skips the account's sandbox limits: the sandbox pauses again
  right after, and an account at its limit must still be able to archive. A new turn or lifecycle change since the failed archive
  wins. Keep its original pause age so the next archive pass can retry.
  """
  def sync_paused_disks(%Sandbox{} = expected) do
    with_sandbox_lock(expected.id, fn ->
      with_fresh(expected.id, fn
        %Sandbox{state: :paused, residency_work_id: nil} = sandbox
        when sandbox.node_name == expected.node_name and sandbox.residency_epoch == expected.residency_epoch and
               sandbox.paused_at == expected.paused_at ->
          with {:ok, running} <- do_resume(sandbox, quota: false),
               {:ok, paused} <- do_pause(running) do
            update_sandbox(paused, %{paused_at: expected.paused_at})
          end

        _ ->
          {:ok, :skipped}
      end)
    end)
  end

  @doc """
  Tears the VM down on its node and removes the row. An archived
  sandbox's archive object is deleted with it. The row flips to
  `deleted` first so a concurrent report ignores it, and a node that is
  not connected does not block the delete: the orphaned jail directory
  is removed when the node's next report lists a sandbox we no longer
  know.
  """
  def delete(%Sandbox{id: id} = sandbox) do
    with_sandbox_lock(id, fn ->
      case get_sandbox_by_id(id) do
        # Another delete removed it while this one waited for the lock, as a
        # client's retried delete does while the first waits on the node.
        # Updating the copy read before the wait raised StaleEntryError
        # (production, 2026-12-24).
        nil -> {:ok, sandbox}
        current -> delete_locked(current)
      end
    end)
  end

  defp delete_locked(%Sandbox{id: id} = sandbox) do
    retry? = sandbox.state == :error

    with {:ok, sandbox} <-
           update_sandbox(sandbox, %{
             state: :deleted,
             residency_work_id: nil,
             delete_requested_at: sandbox.delete_requested_at || now()
           }),
         :ok <- delete_on_node(sandbox),
         :ok <- Archives.delete_object(sandbox) do
      with {:ok, deleted} <- Repo.delete(sandbox) do
        Events.record(deleted, "deleted")
        {:ok, deleted}
      end
    else
      # From the row as it is now, `deleted`: a changeset on the row read
      # before the delete changes nothing when that row already said this
      # error, and left the row `deleted`, which nothing retries
      # (production, 2026-11-26 and 12-02). An errored row's run already
      # ended with its `failed` event, so a retry that fails records none.
      {:error, reason} ->
        current = get_sandbox_by_id(id) || sandbox
        attrs = %{state: :error, error_message: error_message(reason)}

        {:ok, _} =
          if retry?,
            do: current |> Sandbox.update_changeset(attrs) |> Repo.update(),
            else: update_sandbox(current, attrs)

        {:error, reason}
    end
  end

  # Placement recorded the node (and, for macOS, its incarnation) on the row
  # behind this struct, hence the reload, under the row lock so a delete that
  # starts now waits for the running row. A delete asked for while the node
  # was still booting the VM wins: the row is gone (the node's delete answered
  # before the VM existed), still `deleted` (that delete is in flight) or
  # `error` with `delete_requested_at` (its node call failed). The VM is torn
  # down rather than marked running; a failed delete is retried, which removes
  # the row once the node answers. Other `error` writers (the stuck-create
  # reaper, `sandbox_died`) leave no request, so a finishing create heals them.
  # With `memory_pending`, the same update marks the archive as still being
  # read, computed from the locked row: a `memory_loaded` that beat the create
  # answer may have recorded it loaded.
  defp mark_created(%Sandbox{} = sandbox, %{node_name: node_name} = attrs, boot_event, memory_pending) do
    sandbox
    |> unless_deleted(%{sandbox | node_name: node_name}, fn current ->
      attrs = if memory_pending, do: Map.merge(attrs, Archives.memory_loading_attrs(current)), else: attrs
      update_sandbox(current, attrs, boot_event)
    end)
    |> schedule_idle_pause(:start)
  end

  # Placement and template installation can outlive a delete. Check before
  # sending the boot, then check again under lock when the host answers.
  defp reload_for_create(sandbox), do: create_row(Repo.reload(sandbox))

  defp create_row(%Sandbox{state: state, delete_requested_at: nil} = current) when state != :deleted, do: {:ok, current}
  defp create_row(_), do: {:error, :deleted}

  # Runs `update` on the create's row, locked, unless a delete was asked for
  # meanwhile, as `mark_created/4` describes; then it finishes that delete
  # and answers `{:error, :deleted}`. A failed create checks the same: a Mac
  # fails the create when a delete cancels its wait for capacity, and the
  # failure must not be written to the row that delete is removing.
  defp unless_deleted(%Sandbox{} = sandbox, created, update) do
    {:ok, outcome} =
      Repo.transaction(fn ->
        current = Repo.one(from(s in Sandbox, where: s.id == ^sandbox.id, lock: "FOR UPDATE"))

        case create_row(current) do
          {:ok, current} -> update.(current)
          {:error, :deleted} -> {:delete_requested, current}
        end
      end)

    case outcome do
      {:delete_requested, current} ->
        Logger.info("sandboxes: sandbox was deleted while it was being created",
          sandbox_id: sandbox.id,
          node: created.node_name
        )

        finish_delete(current, created)
        {:error, :deleted}

      result ->
        result
    end
  end

  defp finish_delete(%Sandbox{state: :error} = current, _created), do: delete(current)
  defp finish_delete(_current, created), do: delete_on_node(created)

  defp delete_on_node(%Sandbox{node_name: nil}), do: :ok

  # Addressed to the macOS host's current incarnation, as an orphan's delete
  # is, rather than the row's `node_uid`: a host runs only commands naming its
  # own, so a row whose generation is missing or stale could never be deleted
  # (production, 2026-12-09). A host holds only its own incarnation's
  # journals, and answers success for a sandbox it does not hold.
  defp delete_on_node(%Sandbox{} = sandbox) do
    case Nodes.call(sandbox.node_name, "delete", orphan_args(sandbox.node_name, sandbox.id), []) do
      {:ok, _data} -> :ok
      {:error, :not_connected} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Runs `cmd` (an argv list) inside the sandbox, resuming it first when it
  is paused, and returns the exit code with the collected output. Output
  is capped at 1 MiB per stream.

  Options: `:timeout_ms` (default 60s, max 10min), `:env`, `:cwd`, and
  `:on_output`, called in this process with each `{:stdout | :stderr, binary}`
  chunk as it arrives.
  """
  def exec(%Sandbox{} = sandbox, cmd, opts \\ []) when is_list(cmd) do
    timeout_ms =
      opts
      |> Keyword.get(:timeout_ms, @exec_default_timeout_ms)
      |> max(1)
      |> min(@exec_max_timeout_ms)

    case ensure_exec_capacity(sandbox) do
      {:ok, %Sandbox{node_name: node_name} = sandbox} when is_binary(node_name) ->
        opts = Keyword.put(opts, :timeout_ms, timeout_ms)

        result =
          case run_exec(sandbox, cmd, opts) do
            {:error, reason} = result ->
              if interrupted_by_pause?(reason), do: exec_after_pause(sandbox, cmd, opts), else: result

            result ->
              result
          end

        record_activity(sandbox)
        result

      {:ok, %Sandbox{}} ->
        {:error, :no_node}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Admits one TCP connection to `port` on a sandbox's guest loopback,
  resuming the sandbox first. Returns the node's port relay address and a
  single-use `ticket` to send there as `tuist-port-ticket <ticket>\\n`
  within `expires_at`; the node holds only the ticket's hash
  (`infra/tart-kubelet/macos-sandboxes.md`, and sandboxd's port relay on
  Linux, whose connections carry no sessions). A Linux node without a relay
  answers `:ports_unsupported`. With `resume: false`, rereads the sandbox and
  refuses paused or expired instances without admitting compute (browser
  URLs).
  """
  #
  # `session: "new"` makes the connection resumable: the answer carries the
  # node's `session` and the relay connection carries framed records
  # (`infra/tart-kubelet/internal/macosandbox/sessions.go`); `session: id`
  # resumes that session on a new relay connection, as after a web deploy.
  def open_port(sandbox, port, opts \\ [])

  def open_port(%Sandbox{platform: :darwin} = sandbox, port, opts) when is_integer(port) and port in 1..65_535 do
    with {:ok, args} <- put_session(%{port: port}, opts), do: admit_port(sandbox, "open_port", args, opts)
  end

  def open_port(%Sandbox{platform: :linux} = sandbox, port, opts) when is_integer(port) and port in 1..65_535 do
    case Keyword.get(opts, :session) do
      # Linux nodes keep no sessions, so there is none to resume.
      session when is_binary(session) and session != "new" ->
        {:error, :connection_gone}

      _new_or_none ->
        if Keyword.get(opts, :resume, true),
          do: admit_after_pause(sandbox, &admit_linux_port(&1, port, opts)),
          else: admit_linux_port(sandbox, port, opts)
    end
  end

  def open_port(%Sandbox{platform: platform}, _port, _opts) when platform in [:darwin, :linux],
    do: {:error, :invalid_port}

  def open_port(%Sandbox{}, _port, _opts), do: {:error, :ports_unsupported}

  # The server dials only the relay the node advertised in its `hello`,
  # as `open_pty/1` does its direct endpoint.
  defp admit_linux_port(sandbox, port, opts) do
    ticket = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    expires_at = DateTime.add(now(), @port_ticket_ttl_seconds, :second)

    args = %{
      sandbox_id: sandbox.id,
      port: port,
      ticket_sha256: :sha256 |> :crypto.hash(ticket) |> Base.encode16(case: :lower),
      expires_at_ms: DateTime.to_unix(expires_at, :millisecond)
    }

    with {:ok, %Sandbox{node_name: node_name} = running} when is_binary(node_name) <- port_capacity(sandbox, opts),
         {:ok, _pid, %{port_relay_endpoint: endpoint}} when is_binary(endpoint) <- Nodes.lookup(node_name),
         %URI{host: host, port: relay_port} when is_binary(host) and is_integer(relay_port) <-
           URI.parse("tcp://" <> endpoint),
         {:ok, _answer} <- node_call(running, "open_port", args, []) do
      record_activity(running)
      {:ok, %{relay_host: host, relay_port: relay_port, ticket: ticket, expires_at: expires_at, session: nil}}
    else
      {:ok, %Sandbox{}} -> {:error, :no_node}
      {:ok, _pid, _node} -> {:error, :ports_unsupported}
      {:error, "unknown op" <> _} -> {:error, :ports_unsupported}
      {:error, "the connection is gone" <> _} -> {:error, :connection_gone}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :ports_unsupported}
    end
  end

  defp put_session(args, opts) do
    case Keyword.get(opts, :session) do
      nil ->
        {:ok, args}

      "new" ->
        {:ok, Map.put(args, :session, "new")}

      id when is_binary(id) ->
        if id =~ ~r/\A[0-9a-f]{32}\z/, do: {:ok, Map.put(args, :session, id)}, else: {:error, :connection_gone}
    end
  end

  @doc """
  Admits a reverse forward on `port` of a macOS sandbox's guest loopback
  (`tuist sandbox port-forward -R`), like `open_port/2`. Without a
  `connection` the ticket opens the guest listener, and the relay connection
  then carries newline-delimited JSON: `{"type":"listening"}`, then
  `{"type":"connection","id":…}` for each connection a guest process made.
  With one, the ticket carries that connection's bytes; a connection is
  claimed once, within about 50 s of its announcement, else
  `:connection_gone`. The caller's machine decides where each connection
  goes: the guest never dials out for it.
  """
  # A claimed connection takes `session: "new"` like `open_port/3`; it is
  # then resumed through `open_port/3` with its session.
  def open_reverse_port(sandbox, port, connection \\ nil, opts \\ [])

  def open_reverse_port(%Sandbox{platform: :darwin} = sandbox, port, connection, opts)
      when is_integer(port) and port in 1..65_535 do
    cond do
      is_nil(connection) ->
        admit_port(sandbox, "open_reverse_port", %{port: port})

      is_binary(connection) and connection =~ ~r/\A[0-9a-f]{32}\z/ ->
        with {:ok, args} <- put_session(%{port: port, connection_id: connection}, opts),
             do: admit_port(sandbox, "open_reverse_port", args)

      true ->
        {:error, :connection_gone}
    end
  end

  def open_reverse_port(%Sandbox{platform: :darwin}, _port, _connection, _opts), do: {:error, :invalid_port}
  def open_reverse_port(%Sandbox{}, _port, _connection, _opts), do: {:error, :ports_unsupported}

  @doc """
  Admits one interactive terminal in a Linux sandbox, resuming it first, for
  `ssh tuist.run`. The node's sandboxd accepts it on its direct endpoint
  (`DIRECT_EXEC_ADDR`) from a caller that presents the ticket whose SHA-256
  the `open_pty` command carries, within a minute, and runs a login shell
  (or the command the caller names there) on a guest terminal. The server
  dials only the endpoint the node advertised in its `hello`, never one an
  answer names. macOS sandboxes reach their own `sshd` through
  `open_port/3` instead.
  """
  def open_pty(%Sandbox{platform: :linux} = sandbox), do: admit_after_pause(sandbox, &admit_pty/1)

  def open_pty(%Sandbox{}), do: {:error, :pty_unsupported}

  # A Linux node refuses a terminal or port while it pauses the sandbox, and
  # the row says running until that pause commits, so `ensure_running/1`
  # let it through: the `ssh tuist.run` gateway then failed with 503
  # (2026-12-23). Wait for the pause, resuming the sandbox, and admit again,
  # as `exec/3` does.
  defp admit_after_pause(sandbox, admit) do
    with {:error, reason} = error <- admit.(sandbox) do
      if interrupted_by_pause?(reason) do
        with {:ok, running} <- await_pause(sandbox), do: admit.(running)
      else
        error
      end
    end
  end

  defp admit_pty(sandbox) do
    ticket = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    expires_at = DateTime.add(now(), @port_ticket_ttl_seconds, :second)

    args = %{
      sandbox_id: sandbox.id,
      ticket_sha256: :sha256 |> :crypto.hash(ticket) |> Base.encode16(case: :lower),
      expires_at_ms: DateTime.to_unix(expires_at, :millisecond)
    }

    with {:ok, %Sandbox{node_name: node_name} = running} when is_binary(node_name) <- ensure_exec_capacity(sandbox),
         {:ok, _pid, %{direct_exec_endpoint: "http://" <> endpoint}} <- Nodes.lookup(node_name),
         %URI{host: host, port: port} when is_binary(host) and is_integer(port) <- URI.parse("http://" <> endpoint),
         {:ok, _answer} <- node_call(running, "open_pty", args, []) do
      record_activity(running)
      {:ok, %{relay_host: host, relay_port: port, ticket: ticket, expires_at: expires_at}}
    else
      {:ok, %Sandbox{}} -> {:error, :no_node}
      {:error, "unknown op" <> _} -> {:error, :pty_unsupported}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :pty_unsupported}
    end
  end

  defp admit_port(sandbox, op, args, opts \\ []) do
    ticket = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    expires_at = DateTime.add(now(), @port_ticket_ttl_seconds, :second)

    args =
      Map.merge(args, %{
        sandbox_id: sandbox.id,
        ticket_sha256: :sha256 |> :crypto.hash(ticket) |> Base.encode16(case: :lower),
        expires_at_ms: DateTime.to_unix(expires_at, :millisecond)
      })

    # The node's answer names an address too, but the server dials only the
    # node's own egress Service at the fixed relay port
    # (`Tuist.Environment.macos_relay_host/1`), unless the kill switch
    # (`FeatureFlags.macos_relay_derived_address_enabled?/1`) is on.
    derived? = Tuist.FeatureFlags.macos_relay_derived_address_enabled?()

    with {:ok, %Sandbox{node_name: node_name} = running} when is_binary(node_name) <- port_capacity(sandbox, opts),
         {:ok, derived_host} <- port_relay_host(node_name, derived?),
         {:ok, %{"relay_host" => reported, "relay_port" => reported_port} = answer} <- node_call(running, op, args, []),
         {:ok, host, relay_port} <- port_relay_target(node_name, derived?, derived_host, reported, reported_port) do
      record_activity(running)

      # A host that predates sessions leaves `session` out and carries raw
      # bytes; the caller then forwards as before.
      {:ok,
       %{relay_host: host, relay_port: relay_port, ticket: ticket, expires_at: expires_at, session: answer["session"]}}
    else
      {:ok, %Sandbox{}} -> {:error, :no_node}
      {:ok, _answer} -> {:error, :ports_unsupported}
      # Hosts that predate port forwarding (or reverse forwards), or run
      # without a port relay.
      {:error, "unsupported macOS sandbox operation" <> _} -> {:error, :ports_unsupported}
      {:error, "port forwarding is not enabled" <> _} -> {:error, :ports_unsupported}
      {:error, "the connection is gone" <> _} -> {:error, :connection_gone}
      {:error, reason} -> {:error, reason}
    end
  end

  defp port_capacity(sandbox, opts) do
    if Keyword.get(opts, :resume, true) do
      ensure_exec_capacity(sandbox)
    else
      case Repo.get(Sandbox, sandbox.id) do
        %Sandbox{state: :running, expires_at: expires_at} = current ->
          if is_nil(expires_at) or DateTime.after?(expires_at, now()),
            do: {:ok, current},
            else: {:error, :invalid_state}

        _ ->
          {:error, :invalid_state}
      end
    end
  end

  defp port_relay_host(node_name, derived?) do
    case Tuist.Environment.macos_relay_host(node_name) do
      nil when derived? -> {:error, :ports_unsupported}
      host -> {:ok, host}
    end
  end

  defp port_relay_target(node_name, derived?, derived_host, reported_host, reported_port) do
    if {reported_host, reported_port} != {derived_host, @port_relay_port} do
      Logger.warning(
        "sandboxes: node #{node_name} reported port relay #{inspect(reported_host)}:#{inspect(reported_port)}, " <>
          "derived #{inspect(derived_host)}:#{@port_relay_port}, dialing the #{if derived?, do: "derived", else: "reported"} one"
      )
    end

    cond do
      derived? -> {:ok, derived_host, @port_relay_port}
      is_binary(reported_host) and reported_host != "" -> {:ok, reported_host, reported_port}
      true -> {:error, :ports_unsupported}
    end
  end

  @doc "Restarts the idle clock after a forwarded connection ends."
  def port_closed(%Sandbox{} = sandbox), do: record_activity(sandbox)

  # A sandbox on a shared node is paused as soon as it is idle
  # (`schedule_pause/1`), and its row says running until the node's snapshot
  # is done, so an exec can reach the node mid-pause. The pause holds the
  # sandbox's lock: wait for it, resume the sandbox and run the command once
  # more.
  defp exec_after_pause(%Sandbox{} = sandbox, cmd, opts) do
    case await_pause(sandbox) do
      {:ok, %Sandbox{node_name: node_name} = sandbox} when is_binary(node_name) -> run_exec(sandbox, cmd, opts)
      {:ok, %Sandbox{}} -> {:error, :no_node}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Whether the node refused work because the sandbox is pausing or paused
  while the row still says running.
  """
  def interrupted_by_pause?("sandbox is being paused" <> _), do: true
  def interrupted_by_pause?("sandbox is not running: " <> rest), do: String.ends_with?(rest, " is paused")
  def interrupted_by_pause?(_reason), do: false

  @doc """
  Waits for a pause the node has started while the row still says running
  (the pause holds the sandbox's lock), then answers the sandbox running,
  resuming it when the pause went through.
  """
  def await_pause(%Sandbox{id: id}) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn
        %Sandbox{state: :running} = sandbox -> settle_running(sandbox)
        sandbox -> running_or_resume(sandbox)
      end)
    end)
  end

  # A pause whose caller died, such as a web pod stopped by a deploy, leaves
  # the VM paused while the row says running until reports settle it, and
  # every command until then fails. Every pause and resume takes the lock this
  # runs under, so the node's answer now is the sandbox's state: adopt its
  # pause and resume.
  defp settle_running(%Sandbox{} = sandbox) do
    with {:error, "sandbox is not running: " <> _ = reason} <- exec_running(sandbox, ["true"], timeout_ms: 10_000),
         true <- interrupted_by_pause?(reason),
         {:ok, paused} <- adopt_node_pause(sandbox) do
      running_or_resume(paused)
    else
      _ -> {:ok, sandbox}
    end
  end

  defp adopt_node_pause(%Sandbox{} = sandbox) do
    query =
      from(s in Sandbox,
        where: s.id == ^sandbox.id and s.state == :running and s.residency_epoch == ^sandbox.residency_epoch,
        select: s
      )

    case Repo.update_all(query,
           set: [
             state: :paused,
             paused_at: now(),
             paused_for_room: false,
             running_since: nil,
             residency_work_id: nil,
             guest_cpu_ms: nil,
             metered_cpu_ms: nil,
             metered_at: nil,
             updated_at: now()
           ],
           inc: [residency_epoch: 1]
         ) do
      {1, [paused]} ->
        Logger.info("sandboxes: adopted a pause the node made", sandbox_id: sandbox.id, node: sandbox.node_name)
        Events.record_transition(sandbox, paused)
        {:ok, paused}

      {0, []} ->
        :error
    end
  end

  @doc """
  Runs `cmd` in a sandbox that is already running, without resuming it,
  admitting a turn or counting as activity: for the server's own short
  reads of the guest, such as before a pause.
  """
  def exec_running(sandbox, cmd, opts \\ [])

  def exec_running(%Sandbox{state: :running, node_name: node_name} = sandbox, cmd, opts)
      when is_binary(node_name) and is_list(cmd) do
    run_exec(sandbox, cmd, Keyword.update(opts, :timeout_ms, @exec_default_timeout_ms, &min(&1, @exec_max_timeout_ms)))
  end

  def exec_running(%Sandbox{}, _cmd, _opts), do: {:error, :not_running}

  defp run_exec(%Sandbox{} = sandbox, cmd, opts) do
    timeout_ms = Keyword.fetch!(opts, :timeout_ms)

    args =
      then(
        %{
          sandbox_id: sandbox.id,
          cmd: cmd,
          env: Keyword.get(opts, :env, %{}),
          cwd: Keyword.get(opts, :cwd, workspace(sandbox)),
          timeout_ms: timeout_ms
        },
        fn args ->
          case Keyword.get(opts, :hold) do
            nil -> args
            work_id -> Map.merge(args, %{work_id: work_id, issued_at_ms: System.system_time(:millisecond)})
          end
        end
      )

    ref = make_ref()
    caller = self()
    on_output = Keyword.get(opts, :on_output)

    on_stream = fn {stream, data} = output ->
      if on_output, do: on_output.(output)
      capture_output(caller, ref, stream, data)
    end

    result =
      node_call(sandbox, "exec", args, timeout: timeout_ms + @exec_timeout_slack_ms, on_stream: on_stream)

    {stdout, stderr} = drain_output(ref)
    {stdout, stderr} = if Keyword.get(opts, :raw_output), do: {stdout, stderr}, else: {utf8(stdout), utf8(stderr)}

    output = %{
      stdout: stdout,
      stderr: stderr,
      stdout_truncated: Process.get({ref, :stdout, :truncated}, false),
      stderr_truncated: Process.get({ref, :stderr, :truncated}, false)
    }

    for stream <- [:stdout, :stderr], key <- [{ref, stream}, {ref, stream, :truncated}], do: Process.delete(key)

    case result do
      {:ok, data} when is_map(data) -> {:ok, Map.put(output, :exit_code, data["exit_code"])}
      {:ok, _data} -> {:ok, Map.put(output, :exit_code, nil)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_exec_capacity(sandbox) do
    with {:ok, running} <- ensure_running(sandbox) do
      if running.residency_work_id,
        do: {:ok, running},
        else: Capacity.admit_turn(running, fn -> {:ok, running} end)
    end
  end

  # `on_stream` runs in the calling process for every frame, so the cap
  # is applied there, before anything reaches the mailbox: output past
  # the limit is dropped as it arrives instead of piling up until the
  # call returns.
  defp capture_output(caller, ref, stream, data) do
    key = {ref, stream}
    size = Process.get(key, 0)
    room = @exec_output_limit_bytes - size

    # Recorded so the caller can tell a cut stream from a complete one.
    if byte_size(data) > max(room, 0), do: Process.put({ref, stream, :truncated}, true)

    if room > 0 do
      chunk = if byte_size(data) > room, do: binary_part(data, 0, room), else: data
      Process.put(key, size + byte_size(chunk))
      send(caller, {ref, stream, chunk})
    end
  end

  # Everything for `ref` is already queued once the call returns, so a
  # non-blocking drain collects it all. Output is bytes; the API returns
  # strings, so unless the caller asks for `raw_output`, invalid UTF-8
  # (binary output, or a cut through a multi-byte character) is replaced.
  defp drain_output(ref, stdout \\ [], stderr \\ []) do
    receive do
      {^ref, :stdout, data} -> drain_output(ref, [stdout, data], stderr)
      {^ref, :stderr, data} -> drain_output(ref, stdout, [stderr, data])
    after
      0 -> {IO.iodata_to_binary(stdout), IO.iodata_to_binary(stderr)}
    end
  end

  defp utf8(output), do: String.replace_invalid(output)

  @doc """
  Starts the sandbox's worker. `checkout`, a repository checkout volume the
  server allocated for the session (`Tuist.Runners.CacheVolumes`), lets the
  node start the worker from its master of the repository.
  """
  def start_worker(sandbox, env, checkout \\ nil)

  def start_worker(%Sandbox{state: :running, node_name: node_name} = sandbox, env, checkout)
      when is_binary(node_name) and is_map(env) do
    # The node echoes `work_id` in the worker's `worker_exited`, which ends
    # only that residency (`handle_node_event/2`).
    args =
      %{sandbox_id: sandbox.id, env: env}
      |> maybe_put(:checkout, checkout)
      |> maybe_put(:work_id, sandbox.residency_work_id)

    node_call(sandbox, "start_worker", args, [])
  end

  def start_worker(%Sandbox{state: :running}, _env, _checkout), do: {:error, :no_node}
  def start_worker(%Sandbox{state: state}, _env, _checkout), do: {:error, {:invalid_state, state}}

  def stop_worker(%Sandbox{state: :running, node_name: node_name} = sandbox) when is_binary(node_name) do
    node_call(sandbox, "stop_worker", %{sandbox_id: sandbox.id}, [])
  end

  def stop_worker(%Sandbox{state: :running}), do: {:error, :no_node}
  def stop_worker(%Sandbox{state: state}), do: {:error, {:invalid_state, state}}

  # ----- Residencies -----

  defdelegate update_allocation(params), to: Capacity

  @doc """
  Records the residency of `work_id` on a running sandbox. The epoch is
  incremented in SQL so a residency ending concurrently (its
  `worker_exited` arrives on the node's socket process) never loses an
  increment.
  """
  def begin_residency(%Sandbox{} = sandbox, work_id) when is_binary(work_id) do
    Capacity.admit_turn(sandbox, fn -> record_residency(sandbox, work_id) end)
  end

  defp record_residency(%Sandbox{id: id}, work_id) do
    timestamp = now()

    query = from(s in Sandbox, where: s.id == ^id and s.state == :running, select: s)

    case Repo.update_all(query,
           set: [residency_work_id: work_id, last_active_at: timestamp, updated_at: timestamp],
           inc: [residency_epoch: 1]
         ) do
      {1, [sandbox]} -> {:ok, sandbox}
      {0, []} -> {:error, :not_running}
    end
  end

  @doc """
  Records `work_id` as the residency of a running sandbox, under the same
  admission as a turn, when the sandbox has none; answers the sandbox as is
  when `work_id` already holds it, so several users can share one residency
  (`Tuist.Sandboxes.Commands`). Answers `{:error, :busy}` when another
  residency, such as an agent turn or an Orb, holds the sandbox.
  """
  def begin_shared_residency(%Sandbox{id: id} = sandbox, work_id) when is_binary(work_id) do
    timestamp = now()
    held = from(s in Sandbox, where: s.id == ^id and s.state == :running and s.residency_work_id == ^work_id, select: s)

    # Joining a residency that already holds the sandbox needs no admission:
    # the sandbox's memory is already counted.
    case Repo.update_all(held, set: [last_active_at: timestamp, updated_at: timestamp]) do
      {1, [sandbox]} -> {:ok, sandbox}
      {0, []} -> admit_shared_residency(sandbox, work_id)
    end
  end

  defp admit_shared_residency(%Sandbox{id: id} = sandbox, work_id) do
    Capacity.admit_turn(sandbox, fn ->
      timestamp = now()

      query =
        from(s in Sandbox, where: s.id == ^id and s.state == :running and is_nil(s.residency_work_id), select: s)

      case Repo.update_all(query,
             set: [residency_work_id: work_id, last_active_at: timestamp, updated_at: timestamp],
             inc: [residency_epoch: 1]
           ) do
        {1, [sandbox]} ->
          {:ok, sandbox}

        {0, []} ->
          case Repo.get(Sandbox, id) do
            %Sandbox{state: :running, residency_work_id: ^work_id} = sandbox -> {:ok, sandbox}
            %Sandbox{state: :running} -> {:error, :busy}
            %Sandbox{state: state} -> {:error, {:invalid_state, state}}
            nil -> {:error, :not_found}
          end
      end
    end)
  end

  @doc """
  Ends the residency only while `work_id` still holds it, then schedules the
  idle pause as `end_residency/1` does. A late call for an earlier residency
  leaves a newer one alone.
  """
  def end_residency(sandbox_id, work_id) when is_binary(sandbox_id) and is_binary(work_id) do
    timestamp = now()
    query = from(s in Sandbox, where: s.id == ^sandbox_id and s.residency_work_id == ^work_id, select: s)

    case Repo.update_all(query,
           set: [residency_work_id: nil, last_active_at: timestamp, updated_at: timestamp],
           inc: [residency_epoch: 1]
         ) do
      {1, [%Sandbox{state: :running} = updated]} ->
        with {:ok, _job} <- schedule_pause(updated, work_id), do: {:ok, updated}

      {1, [updated]} ->
        {:ok, updated}

      {0, []} ->
        :ok
    end
  end

  @doc """
  Makes the sandbox run and records the shared residency `work_id`
  (`begin_shared_residency/2`) in one step under the sandbox's lock, so an
  idle pause scheduled by the resume or create cannot slip in between.
  """
  def prepare_shared_residency(%Sandbox{id: id}, work_id) when is_binary(work_id) do
    with_sandbox_lock(id, fn ->
      with_fresh(id, fn sandbox ->
        with {:ok, running} <- running_or_resume(sandbox), do: begin_shared_residency(running, work_id)
      end)
    end)
  end

  @doc """
  Tells a macOS host that detached guest work (an Amp Orb's turn) holds the
  running VM, so its idle eviction waits for the pause that ends the turn.
  With `hold_ms`, the host ends the hold that long after this call unless
  it is held again; without it, only a release or pause ends it. Linux
  nodes keep no host-side residency; the server's row is enough there.
  """
  def hold_host_residency(sandbox, work_id, hold_ms \\ nil)

  def hold_host_residency(%Sandbox{platform: :darwin} = sandbox, work_id, hold_ms) when is_binary(work_id) do
    hold_host_residency(sandbox, work_id, hold_ms, System.system_time(:millisecond))
  end

  def hold_host_residency(%Sandbox{}, _work_id, _hold_ms), do: :ok

  @doc """
  `hold_host_residency/3` decided at `issued_at_ms`: a host whose hello sets
  `exec_holds` drops it when a hold decided later already reached the
  sandbox, so it can be sent off the request path.
  """
  def hold_host_residency(%Sandbox{platform: :darwin} = sandbox, work_id, hold_ms, issued_at_ms)
      when is_binary(work_id) and is_integer(issued_at_ms) do
    args = maybe_put(%{sandbox_id: sandbox.id, work_id: work_id, issued_at_ms: issued_at_ms}, :hold_ms, hold_ms)

    with {:ok, _data} <- node_call(sandbox, "hold_residency", args, []),
         do: :ok
  end

  @doc """
  Whether the sandbox's macOS host takes a hold with its exec (`exec_running/3`'s
  `:hold`) and orders holds by their issue time (its hello's `exec_holds`).
  """
  def exec_holds?(%Sandbox{platform: :darwin, node_name: node_name}) when is_binary(node_name),
    do: match?({:ok, _pid, %{exec_holds: true}}, Nodes.lookup(node_name))

  def exec_holds?(%Sandbox{}), do: false

  def release_host_residency(%Sandbox{platform: :darwin, node_name: node_name} = sandbox, work_id)
      when is_binary(node_name) and is_binary(work_id) do
    with {:ok, _data} <- node_call(sandbox, "release_residency", %{sandbox_id: sandbox.id, work_id: work_id}, []),
         do: :ok
  end

  def release_host_residency(%Sandbox{}, _work_id), do: :ok

  @doc """
  Clears the residency, bumps the epoch and schedules the pause that
  follows the grace period. The bump is what lets the scheduled job
  recognise that a newer residency started after it was enqueued.
  """
  def end_residency(%Sandbox{id: id} = sandbox) do
    timestamp = now()
    query = from(s in Sandbox, where: s.id == ^id and s.state != :deleted, select: s)

    query =
      if sandbox.platform == :darwin, do: where(query, [s], s.residency_epoch == ^sandbox.residency_epoch), else: query

    case Repo.update_all(query,
           set: [residency_work_id: nil, last_active_at: timestamp, updated_at: timestamp],
           inc: [residency_epoch: 1]
         ) do
      {1, [updated]} ->
        with {:ok, _job} <- schedule_pause(updated), do: {:ok, updated}

      {0, []} ->
        {:ok, sandbox}
    end
  end

  # A sandbox left running without a residency (created or resumed
  # through the API, or used by an exec) is paused once it has been idle
  # for the grace period, as one is after a residency ends. Each new use
  # replaces the pending pause, and a residency starting meanwhile bumps
  # the epoch, which turns the pending pause into a no-op.
  defp schedule_idle_pause(sandbox_or_result, after_work \\ nil)

  defp schedule_idle_pause({:ok, %Sandbox{} = sandbox}, after_work) do
    schedule_idle_pause(sandbox, after_work)
    {:ok, sandbox}
  end

  defp schedule_idle_pause({:error, _reason} = error, _after_work), do: error

  defp schedule_idle_pause(%Sandbox{state: :running, residency_work_id: nil} = sandbox, after_work) do
    case schedule_pause(sandbox, after_work) do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: could not schedule the idle pause", sandbox_id: sandbox.id, reason: inspect(reason))
        :ok
    end
  end

  defp schedule_idle_pause(%Sandbox{}, _after_work), do: :ok

  @doc """
  Marks a running sandbox active, as an exec does, so a session that runs
  no command through the server, such as an `ssh tuist.run` terminal, does
  not leave it to the idle pause.
  """
  def keep_active(%Sandbox{} = sandbox), do: record_activity(sandbox)

  defp record_activity(%Sandbox{id: id}) do
    timestamp = now()
    query = from(s in Sandbox, where: s.id == ^id and s.state == :running, select: s)

    case Repo.update_all(query, set: [last_active_at: timestamp, updated_at: timestamp]) do
      {1, [sandbox]} -> schedule_idle_pause(sandbox, :exec)
      {0, []} -> :ok
    end
  end

  # `after_work` is the residency that just ended, `:exec` after an exec
  # outside any residency, or `:start` after a create or resume.
  defp schedule_pause(%Sandbox{} = sandbox, after_work \\ nil) do
    %{sandbox_id: sandbox.id, residency_epoch: sandbox.residency_epoch}
    |> PauseSandboxWorker.new(
      schedule_in: pause_delay_seconds(sandbox, after_work),
      replace: [scheduled: [:args, :scheduled_at], available: [:args, :scheduled_at]]
    )
    |> Oban.insert()
  end

  # Hosts shared with CI get their memory back at once, except after the
  # last command or an exec ends on Linux: commands come in runs, such as a
  # sync and then a build, and their clients read output and write stdin
  # between them, each an exec. Anything started while its sandbox pauses
  # waits for the pause and a resume, so pausing after every exec turned a
  # client polling an ended command's logs into a pause and resume per read.
  # A create or resume gets 10 s: its client's first call follows at once,
  # and pausing in between made it wait 3 to 7 s for a resume (canary,
  # December 2026). CI pressure pauses an idle sandbox before its grace is
  # up, though not in those 10 s either. A macOS
  # sandbox's commands residency already outlived its last command by the
  # session lease (`Tuist.Sandboxes.Commands`).
  defp pause_delay_seconds(%Sandbox{} = sandbox, after_work) do
    cond do
      not (sandbox.platform == :darwin or Capacity.shared_node?(sandbox.node_name)) ->
        pause_grace_seconds(sandbox)

      after_work in [Commands.residency(), :exec] and sandbox.platform != :darwin ->
        @shared_command_pause_grace_seconds

      after_work == :start ->
        @shared_start_pause_grace_seconds

      true ->
        0
    end
  end

  defp pause_grace_seconds(%Sandbox{agent_environment_id: nil}), do: @default_pause_grace_seconds

  defp pause_grace_seconds(%Sandbox{agent_environment_id: agent_environment_id}) do
    case Repo.get(AgentEnvironment, agent_environment_id) do
      %AgentEnvironment{pause_grace_seconds: seconds} when is_integer(seconds) -> seconds
      _ -> @default_pause_grace_seconds
    end
  end

  # ----- Node events and reports -----

  def handle_node_event(node_name, %{"event" => "worker_exited", "sandbox_id" => sandbox_id} = event) do
    case get_sandbox_by_id(sandbox_id) do
      %Sandbox{state: state} = sandbox when state != :deleted ->
        Logger.info("sandboxes: worker exited",
          sandbox_id: sandbox.id,
          node: node_name,
          exit_code: event["exit_code"],
          duration_ms: event["duration_ms"]
        )

        worker_exited(sandbox, node_name, event)

      _ ->
        :ok
    end
  end

  def handle_node_event(node_name, %{"event" => "sandbox_died", "sandbox_id" => sandbox_id} = event) do
    case get_sandbox_by_id(sandbox_id) do
      %Sandbox{state: state} = sandbox when state != :deleted ->
        Logger.warning("sandboxes: sandbox died", sandbox_id: sandbox.id, node: node_name, reason: event["reason"])

        # Only the node the sandbox is placed on runs its VM; on macOS, only
        # that host's current generation.
        if sandbox.node_name == node_name and
             (sandbox.platform != :darwin or sandbox.node_uid == event["generation"]) do
          error_or_revert(sandbox, event["reason"] || "sandbox died")
        end

        :ok

      _ ->
        :ok
    end
  end

  def handle_node_event(node_name, %{"event" => "memory_loaded", "sandbox_id" => sandbox_id}) do
    case get_sandbox_by_id(sandbox_id) do
      %Sandbox{node_name: ^node_name} = sandbox ->
        Logger.info("sandboxes: restored memory loaded", sandbox_id: sandbox.id, node: node_name)
        Archives.memory_loaded(sandbox)
        # The node refuses to pause a restore whose lazy disks still load,
        # and those take minutes, past the pause job's retries: an idle one
        # gets its pause again now that it can.
        schedule_idle_pause(sandbox)
        :ok

      _ ->
        :ok
    end
  end

  def handle_node_event(node_name, %{"event" => "template_ready"} = event) do
    Logger.info("sandboxes: template ready", node: node_name, template: event["name"], tag: event["tag"])
    :ok
  end

  def handle_node_event(node_name, event) do
    Logger.warning("sandboxes: unknown node event", node: node_name, node_event: inspect(event))
    :ok
  end

  defp worker_exited(%Sandbox{platform: :darwin} = sandbox, node_name, event) do
    if sandbox.node_name == node_name and sandbox.node_uid == event["generation"] and
         sandbox.residency_work_id == event["work_id"],
       do: {:ok, _sandbox} = end_residency(sandbox)

    :ok
  end

  # Only the node the sandbox is placed on runs its worker.
  defp worker_exited(%Sandbox{node_name: assigned}, node_name, _event) when assigned != node_name, do: :ok

  # The node frees the worker's slot before this event reaches us, so the
  # next turn's worker can already hold the sandbox: end only the residency
  # of the worker that exited.
  defp worker_exited(%Sandbox{} = sandbox, _node_name, %{"work_id" => work_id}) when is_binary(work_id) do
    _ = end_residency(sandbox.id, work_id)
    :ok
  end

  # Daemons before `work_id` was echoed.
  defp worker_exited(%Sandbox{} = sandbox, _node_name, _event) do
    {:ok, _sandbox} = end_residency(sandbox)
    :ok
  end

  @doc """
  Aligns the database with a node's `hello` or `report`. Sandboxes the
  node lists take its node name and state (an `error` it reports marks
  the row errored); sandboxes we believe live on the node but it does not
  list are marked as errored; sandboxes the node lists that we no longer
  know are deleted from the node. A row left `creating` or `resuming` by a
  caller that died mid-operation is settled from the report once it has
  been stuck longer than any create or resume can take.
  Disk snapshots are reconciled the same way (`DiskSnapshots.reconcile_node_report/2`).
  """
  def reconcile_node_report(node_name, %{"sandboxes" => reported} = report)
      when is_binary(node_name) and is_list(reported) do
    :ok = DiskSnapshots.reconcile_node_report(node_name, report)

    reported_by_id =
      Map.new(
        for %{"id" => id} = sandbox <- reported,
            {:ok, uuid} <- [Ecto.UUID.cast(id)],
            do: {uuid, sandbox}
      )

    reported_ids = Map.keys(reported_by_id)
    known = Repo.all(from s in Sandbox, where: s.id in ^reported_ids)

    Enum.each(known, fn sandbox ->
      reconcile_known_report(sandbox, node_name, report["generation"], Map.fetch!(reported_by_id, sandbox.id))
    end)

    reported_ids
    |> Kernel.--(Enum.map(known, & &1.id))
    |> Enum.each(&delete_orphan(node_name, &1))

    reconcile_missing(node_name, reported_ids, report["generation"])

    # The macOS counterpart of a reclaim (`Capacity.reconcile_allocation/1`):
    # CI reserved the host, so its evicted sessions move to storage.
    if report["platform"] == "darwin" and MacosCapacity.ci_reserved?(node_name),
      do: Archives.move_off_node(node_name)

    :ok
  end

  def reconcile_node_report(_node_name, _report), do: :ok

  @doc """
  Releases the Linux sandboxes of nodes that left the cluster: a node that
  is not connected and whose Kubernetes Node is gone took its VMs and disks
  with it, so no report will ever settle their rows. A running row would
  otherwise keep refusing turns as if its node were full and keep charging
  the account's quota; a paused one could never resume. Each row becomes
  `error` with no node, which spawns and session routers replace with a
  fresh sandbox; an interrupted restore goes back to its archive. Any other
  answer from Kubernetes (an unreachable API, a server outside a cluster)
  leaves the rows alone. macOS hosts are virtual Nodes that can deregister
  and come back with their VMs, so their rows are left to recovery.
  """
  def release_removed_nodes do
    from(s in Sandbox,
      where:
        s.platform == :linux and s.purpose == :agent and not is_nil(s.node_name) and
          s.state in ^[:creating, :resuming, :running, :paused, :error],
      distinct: true,
      select: s.node_name
    )
    |> Repo.all()
    |> Enum.reject(&Nodes.connected?/1)
    |> Enum.filter(&(KubernetesClient.get_node(&1, timeout: 5_000) == {:error, :not_found}))
    |> Enum.each(&release_removed_node/1)
  end

  @doc """
  Errors the creates whose caller died before any node took them, such as one
  a deploy stopped while it waited for room. They name no node, so no report
  settles them, and they held the account's limit for as long as they stayed
  `creating` (production, 2026-12-26: a week). A node keeps its name on the row
  for as long as it works on the create, an image download included, and a wait
  at the account's limit comes before the row. `Archives.run/0` reverts an
  interrupted restore. Run every minute by `Workers.ExpireSandboxesWorker`.
  """
  def fail_abandoned_creates do
    before = DateTime.add(now(), -@abandoned_create_after_seconds, :second)
    message = "the create was interrupted before a host took the sandbox; create it again"

    {_count, abandoned} =
      Repo.update_all(
        from(s in Sandbox,
          where:
            s.state == :creating and is_nil(s.node_name) and is_nil(s.archived_at) and s.purpose == :agent and
              s.updated_at < ^before,
          select: s
        ),
        set: [state: :error, error_message: message, updated_at: now()]
      )

    Enum.each(abandoned, fn sandbox ->
      Logger.warning("sandboxes: failed a create whose caller died before a host took it", sandbox_id: sandbox.id)
      Events.record(sandbox, "failed")
    end)
  end

  @doc """
  The Linux agent sandboxes stranded on nodes whose daemon is away while the
  Kubernetes Node is still there, counted by node. No report settles them, and
  `release_removed_nodes/0` leaves them because the daemon may come back with
  them, as it did on 2026-12-11 once the disk-guard taint that kept it off
  `…-xnmp9` lifted. Every web pod publishes their total each minute
  (`Tuist.Sandboxes.PromExPlugin`) for the "Linux sandboxes stranded on a node
  without its daemon" alert. Nothing here changes them: a paused row's only
  copy is on that node, so a person decides.
  """
  def stranded_sandboxes do
    from(s in Sandbox,
      where:
        s.platform == :linux and s.purpose == :agent and not is_nil(s.node_name) and
          s.state in ^[:creating, :resuming, :running, :paused],
      group_by: s.node_name,
      select: {s.node_name, count(s.id)}
    )
    |> Repo.all()
    |> Enum.reject(fn {node_name, _count} -> Nodes.connected?(node_name) end)
    |> Enum.filter(fn {node_name, _count} ->
      match?({:ok, _node}, KubernetesClient.get_node(node_name, timeout: 5_000))
    end)
    |> Map.new()
  end

  defp release_removed_node(node_name) do
    from(s in Sandbox, where: s.node_name == ^node_name and s.platform == :linux and s.purpose == :agent)
    |> where([s], s.state in ^[:creating, :resuming, :running, :paused, :error])
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      Logger.warning("sandboxes: releasing a sandbox whose node left the cluster",
        sandbox_id: sandbox.id,
        node: node_name,
        state: sandbox.state
      )

      cond do
        Archives.cached?(sandbox) -> Archives.release_cached(sandbox)
        unfinished_restore?(sandbox) -> revert_restore(sandbox, "node left the cluster")
        true -> fail_on_removed_node(sandbox, node_name)
      end
    end)
  end

  defp fail_on_removed_node(sandbox, node_name) do
    {released, _} =
      Repo.update_all(
        from(s in Sandbox, where: s.id == ^sandbox.id and s.node_name == ^node_name and s.state == ^sandbox.state),
        set: [
          state: :error,
          node_name: nil,
          error_message: "node left the cluster",
          residency_work_id: nil,
          updated_at: now()
        ],
        inc: [residency_epoch: 1]
      )

    if released == 1 and sandbox.state != :error,
      do: Events.record(sandbox, "failed", %{error_message: "node left the cluster"})
  end

  defp reconcile_missing(node_name, reported_ids, generation) do
    stuck_before = DateTime.add(now(), -@stuck_after_seconds, :second)
    # A node builds a report before sending it, so one can arrive just after
    # a create or resume it predates and not list that sandbox. Only a row
    # unchanged for two report intervals is missing; a later report settles it.
    settled_before = DateTime.add(now(), -@report_settle_seconds, :second)

    Sandbox
    |> where([s], s.node_name == ^node_name and s.id not in ^reported_ids and s.purpose == :agent)
    |> where(
      [s],
      (s.state in ^[:running, :paused, :resuming] and s.updated_at < ^settled_before) or
        (s.state == :creating and s.updated_at < ^stuck_before)
    )
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      Logger.warning("sandboxes: sandbox missing on node", sandbox_id: sandbox.id, node: node_name, state: sandbox.state)

      if sandbox.platform != :darwin or sandbox.node_uid == generation do
        error_or_revert(sandbox, "missing on node", sandbox.state)
      end
    end)

    release_unlisted_macos_errors(node_name, reported_ids, generation, settled_before)
  end

  # An errored macOS VM its host no longer lists holds nothing there: the
  # host deleted it (it deletes a create that did not finish by itself) or
  # lost it. `resident` is only cleared by an error report, which such a
  # host never sends, so it is cleared here, and a failed create that never
  # ran also gives up its node, as `release_failed_create/1` does.
  defp release_unlisted_macos_errors(node_name, reported_ids, generation, settled_before) when is_binary(generation) do
    Sandbox
    |> where(node_name: ^node_name, node_uid: ^generation, platform: :darwin, state: :error)
    |> where(
      [s],
      s.id not in ^reported_ids and s.updated_at < ^settled_before and (s.resident or is_nil(s.last_active_at))
    )
    |> Repo.all()
    |> Enum.each(fn sandbox ->
      Logger.info("sandboxes: releasing an errored macOS sandbox its host no longer lists",
        sandbox_id: sandbox.id,
        node: node_name
      )

      if is_nil(sandbox.last_active_at) do
        release_failed_row(sandbox)
      else
        Repo.update_all(
          from(s in Sandbox, where: s.id == ^sandbox.id and s.state == :error and s.node_uid == ^generation),
          set: [resident: false]
        )
      end
    end)
  end

  defp release_unlisted_macos_errors(_node_name, _reported_ids, _generation, _settled_before), do: :ok

  # A failed macOS create the server released (`release_failed_row/1`) has no
  # node, so the clauses below never see a host that still lists it. Such a
  # row is never placed again (a retry creates a new one), so the host's copy
  # goes. On 2026-12-03 rack hosts still listed 46 creates refused for room
  # between 11-19 and 11-25, before hosts dropped a refused create's journal.
  # The wait leaves a create that is still being placed alone.
  defp reconcile_known_report(
         %Sandbox{platform: :darwin, state: :error, node_name: nil, last_active_at: nil} = sandbox,
         node_name,
         _generation,
         _reported
       ) do
    if DateTime.before?(sandbox.updated_at, DateTime.add(now(), -@stuck_after_seconds, :second)),
      do: delete_orphan(node_name, sandbox.id)
  end

  defp reconcile_known_report(sandbox, node_name, generation, reported) do
    if sandbox.platform != :darwin or sandbox.state == :archived or
         (sandbox.node_name == node_name and sandbox.node_uid == generation) do
      reconcile_reported(sandbox, node_name, reported)

      # Only the node the row is placed on ran its worker.
      if is_binary(sandbox.residency_work_id) and sandbox.node_name == node_name and
           reported["finished_work_id"] == sandbox.residency_work_id do
        # sandboxd reports it for a worker whose worker_exited never went
        # out, as one a shutdown or handover stopped after its connection
        # closed; the work id keeps a newer residency.
        if sandbox.platform == :darwin,
          do: end_residency(sandbox),
          else: end_residency(sandbox.id, sandbox.residency_work_id)
      end
    end
  end

  defp reconcile_reported(%Sandbox{state: :deleted}, _node_name, _reported), do: :ok

  # Execution VMs are tracked by their scheduler and lease, not node reports.
  defp reconcile_reported(%Sandbox{purpose: :remote_execution}, _node_name, _reported), do: :ok

  # A delete whose node call failed, such as on a node that disconnected
  # mid-call, left the row errored with the request on it. Its node lists it
  # again once it is back, so the delete goes again rather than the report
  # reviving the row: adopting a `running` report brought a deleted API
  # sandbox back up, where it stayed paused (production, 2026-12-07).
  # The first retry goes on the next report, so a node that reconnects
  # finishes the delete at once. Later ones wait as long as the delete has
  # already been failing, up to a minute: retrying on every report, every
  # 5 s, sent two sandboxes' deletes to their Macs 12,000 times while the
  # cluster's etcd refused writes for 7 hours (production, 2026-12-26).
  defp reconcile_reported(
         %Sandbox{state: :error, delete_requested_at: %DateTime{}, node_name: node_name, id: id} = sandbox,
         node_name,
         _reported
       ) do
    # Off the socket process, which `Nodes.call/4` would deadlock, and under
    # the lock so a delete that already removed the row is not repeated.
    if delete_retry_due?(sandbox), do: Tasks.run_async(fn -> retry_requested_delete(sandbox, id) end)

    :ok
  end

  # Archiving deletes the jail after the row is archived; a node that missed
  # that delete still lists it.
  defp reconcile_reported(%Sandbox{state: :archived, id: id}, node_name, _reported), do: delete_orphan(node_name, id)

  # A row with no node is either being placed (a create or restore, which
  # sets the node before any node hears of it) or holds nothing: a create
  # released after a timeout, disconnect or refusal, or a sandbox whose node
  # left the cluster, which spawns and routers delete and replace. No report
  # places it, whatever it says: adopting one handed any node the sandbox's
  # commands and credentials, and an `error` report reverted a restore in
  # flight. A failed create that never came up (every create that succeeds
  # sets `last_active_at`) holds no user state and is never placed again, so
  # once past any create still in flight its copy goes, as on macOS. Any
  # other copy stays until the row is deleted (then it is an orphan).
  defp reconcile_reported(%Sandbox{node_name: nil, id: id} = sandbox, node_name, reported) do
    if sandbox.state == :error and is_nil(sandbox.last_active_at) and
         DateTime.before?(sandbox.updated_at, DateTime.add(now(), -@stuck_after_seconds, :second)) do
      delete_orphan(node_name, id)
    else
      Logger.warning("sandboxes: ignoring a node's report of a sandbox placed on no node",
        sandbox_id: id,
        node: node_name,
        reported_state: inspect(reported["state"])
      )

      :ok
    end
  end

  # A paused copy left on a former node is not evidence that the current
  # node stopped the VM. In particular it cannot release a new residency.
  defp reconcile_reported(%Sandbox{node_name: assigned}, node_name, %{"state" => "paused"})
       when not is_nil(assigned) and assigned != node_name, do: :ok

  # Nor is an errored copy, such as the jail of a lazy-disk restore its
  # daemon's restart interrupted, after a respawn restored the sandbox on
  # another node. Erroring or reverting that row would strand or destroy
  # the live VM; only the stale copy goes.
  defp reconcile_reported(%Sandbox{node_name: assigned, id: id}, node_name, %{"state" => "error"})
       when not is_nil(assigned) and assigned != node_name, do: delete_orphan(node_name, id)

  # Nor is a running copy while the row is being created or runs on another
  # node, such as a restore the server stopped waiting for that its node
  # finished anyway while a retry restores elsewhere. Adopting it made the
  # row running, so the archive the retry still read was deleted under it
  # (production, 2026-11-26); only the stale copy goes.
  defp reconcile_reported(%Sandbox{state: state, node_name: assigned, id: id}, node_name, %{"state" => "running"})
       when state in [:creating, :running] and not is_nil(assigned) and assigned != node_name,
       do: delete_orphan(node_name, id)

  defp reconcile_reported(%Sandbox{} = sandbox, _node_name, %{"state" => "error"} = reported) do
    if sandbox.platform == :darwin and is_boolean(reported["resident"]) do
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id and s.node_uid == ^sandbox.node_uid),
        set: [resident: reported["resident"]]
      )
    end

    # A row already errored for an interrupted lazy-disk restore is still
    # reverted, so an Orb the server errored before this rule spawns again.
    cond do
      sandbox.state != :error or Archives.loading_disks?(sandbox) ->
        Logger.warning("sandboxes: node reports sandbox in error", sandbox_id: sandbox.id, reason: reported["error"])
        error_or_revert(sandbox, reported["error"] || "error on the node", sandbox.state)

      # A failed macOS create its host still holds, such as one whose host
      # could not be reached when it failed or that failed before this rule:
      # the host deletes it off the socket process.
      match?(%Sandbox{platform: :darwin, last_active_at: nil}, sandbox) ->
        Tasks.run_async(fn -> release_failed_create(sandbox) end)

      true ->
        :ok
    end

    :ok
  end

  # Placement records the node on the row before any create, restore or
  # resume, so no other node's report moves the row, whatever state it
  # names (none, `creating`, or a running copy of a row now paused or
  # errored elsewhere). Adopting one routed the sandbox's commands and
  # credentials to the reporting node and had the node running the VM
  # delete it. The reporter's copy is stale; only it goes.
  defp reconcile_reported(%Sandbox{node_name: assigned, id: id}, node_name, reported)
       when not is_nil(assigned) and assigned != node_name do
    Logger.warning("sandboxes: deleting a node's copy of a sandbox placed on another node",
      sandbox_id: id,
      node: node_name,
      assigned_node: assigned,
      reported_state: inspect(reported["state"])
    )

    delete_orphan(node_name, id)
  end

  defp reconcile_reported(%Sandbox{} = sandbox, node_name, reported) do
    attrs =
      %{node_name: node_name}
      |> maybe_put(:resident, reported["resident"])
      |> maybe_put(:template_tag, reported["template_tag"])
      |> maybe_put_state(reported["state"])
      |> keep_in_flight_state(sandbox, reported["state"])
      |> keep_restore_archive(sandbox)
      |> start_reported_lifetime(sandbox)
      |> put_reported_pause(sandbox)
      |> put_guest_activity(sandbox, reported)

    {attrs, usage} = meter(attrs, sandbox, reported)

    if Enum.any?(attrs, fn {key, value} -> Map.get(sandbox, key) != value end) and
         apply_report(sandbox, attrs) == :updated do
      if usage && sandbox.account_id, do: UsageEvent.Buffer.insert(usage)
      if bursting?(sandbox, attrs), do: Tasks.run_async(fn -> Capacity.grow_for_bursts(node_name) end)
    end

    if idle_orb?(sandbox, attrs), do: enqueue_idle_orb_pause(sandbox)

    :ok
  end

  defp retry_requested_delete(sandbox, id) do
    # An expiring Mac that crashed may still hold simulators whose saved
    # copy is whole; deleting it would take their rows.
    if sandbox.simulator_host, do: Simulators.settle_host(sandbox)

    with_sandbox_lock(id, fn ->
      case get_sandbox_by_id(id) do
        %Sandbox{state: :error, delete_requested_at: %DateTime{}} = sandbox -> delete(sandbox)
        _ -> :ok
      end
    end)
  end

  # A sandbox whose VM holds more than its request, which may need its
  # node's carve-out to grow.
  defp bursting?(sandbox, %{metered_memory_bytes: used}) when is_integer(sandbox.memory_limit_mb),
    do: used > Capacity.request_bytes(sandbox)

  defp bursting?(_sandbox, _attrs), do: false

  # A report's raw write keeps `running_since` as `Sandbox.update_changeset/2` does.
  defp with_running_since(%{state: :running} = attrs, :running), do: attrs
  defp with_running_since(%{state: :running} = attrs, _from), do: Map.put(attrs, :running_since, now())
  defp with_running_since(%{state: state} = attrs, _from) when is_atom(state), do: Map.put(attrs, :running_since, nil)
  defp with_running_since(attrs, _from), do: attrs

  # Reports run on the socket, which cannot take the lifecycle lock.
  # Never let a report read before a resume, delete or new turn overwrite
  # it, even when both writes land within the same timestamp second.
  defp apply_report(sandbox, attrs) do
    query =
      from(s in Sandbox,
        where:
          s.id == ^sandbox.id and s.state == ^sandbox.state and s.residency_epoch == ^sandbox.residency_epoch and
            s.updated_at == ^sandbox.updated_at,
        select: s
      )

    attrs = with_running_since(attrs, sandbox.state)
    updates = [set: Map.to_list(Map.put(attrs, :updated_at, now()))]

    updates =
      if attrs[:state] == :paused and (sandbox.state != :paused or not is_nil(sandbox.residency_work_id)),
        do: Keyword.put(updates, :inc, residency_epoch: 1),
        else: updates

    case Repo.update_all(query, updates) do
      {1, [updated]} ->
        Events.record_transition(sandbox, updated)
        :updated

      {0, []} ->
        :stale
    end
  end

  # A running Linux agent sandbox is billed, at each report, the larger of
  # its guarantee (`Sandbox.guaranteed_cpu_milli/1`) over the time since the
  # previous report and the CPU its VM used in that time (`cpu_ms` counts
  # from the VM process's start), and its pause bills the time since the
  # last report the same way (`pause_usage/2`), as does a report that tells
  # the server of a pause it did not make, such as a daemon shutdown's,
  # from the reading the node took at that pause. The first report of a run
  # bills the CPU used so far; a lower reading than the last one comes from
  # a new VM process. An interval longer than two reports, such as across a
  # server restart, bills the guarantee for two. The usage row is written
  # only when the row update wins its race, so a lost update is metered by
  # the next report instead.
  defp meter(
         attrs,
         %Sandbox{state: :running, purpose: :agent, platform: :linux} = sandbox,
         %{"state" => "running", "cpu_ms" => cpu_ms} = reported
       )
       when is_integer(cpu_ms) and cpu_ms >= 0 do
    at = DateTime.utc_now()
    memory_bytes = resident_bytes(reported)

    {attrs |> Map.merge(%{metered_cpu_ms: cpu_ms, metered_at: at}) |> maybe_put(:metered_memory_bytes, memory_bytes),
     usage(sandbox, cpu_ms, at, memory_bytes)}
  end

  # Daemons before the paused reading, and a VM the daemon lost rather than
  # paused, report none: that last interval goes unbilled.
  defp meter(attrs, %Sandbox{state: :running, purpose: :agent, platform: :linux} = sandbox, %{
         "state" => "paused",
         "cpu_ms" => cpu_ms
       })
       when is_integer(cpu_ms) and cpu_ms > 0 do
    {attrs, usage(sandbox, cpu_ms, DateTime.utc_now())}
  end

  defp meter(attrs, _sandbox, _reported), do: {attrs, nil}

  # What the VM's process holds of the host's memory (`Pss`, anonymous and
  # file-backed): the guest memory it touched and its VMM, each shared page
  # counted once across VMs. Clean page cache its cgroup is also charged for
  # (`memory_current_bytes`) is not use: the host drops it under pressure.
  # Daemons before the reading send neither field.
  defp resident_bytes(reported) do
    case {reported["memory_anon_bytes"], reported["memory_file_bytes"]} do
      {anon, file} when is_integer(anon) and is_integer(file) and anon >= 0 and file >= 0 -> anon + file
      _ -> nil
    end
  end

  # The usage row billing a running Linux agent sandbox's VM from its
  # previous meter reading to `cpu_ms`, read at `at` with the VM holding
  # `memory_bytes` (nil when the node did not read it). Memory is billed
  # max(request, use): every running session's request comes from its
  # lifecycle events (`Analytics.compute/2`), and this row adds what the VM
  # held past its request and the VMM's overhead (`Capacity.request_bytes/1`)
  # over the interval, in MiB-milliseconds.
  defp usage(sandbox, cpu_ms, at, memory_bytes \\ nil) do
    {duration_ms, used_ms} =
      case sandbox do
        %Sandbox{metered_at: %DateTime{} = last_at, metered_cpu_ms: last_ms} when is_integer(last_ms) ->
          {at |> DateTime.diff(last_at, :millisecond) |> max(0) |> min(@max_metered_interval_ms),
           if(cpu_ms >= last_ms, do: cpu_ms - last_ms, else: cpu_ms)}

        _first ->
          {0, cpu_ms}
      end

    guaranteed = Sandbox.guaranteed_cpu_milli(sandbox)
    excess_bytes = max((memory_bytes || 0) - Capacity.request_bytes(sandbox), 0)

    %{
      id: UUIDv7.generate(),
      account_id: sandbox.account_id,
      sandbox_id: sandbox.id,
      source: Events.source(sandbox),
      vcpus: sandbox.vcpus,
      memory_mb: sandbox.memory_mb,
      guaranteed_cpu_milli: guaranteed,
      duration_ms: duration_ms,
      used_cpu_ms: used_ms,
      billed_cpu_ms: max(div(guaranteed * duration_ms, 1000), used_ms),
      used_memory_bytes: memory_bytes || 0,
      excess_memory_mib_ms: div(excess_bytes, 1024 * 1024) * duration_ms,
      stored_mib_ms: 0,
      inserted_at: DateTime.to_naive(at)
    }
  end

  # A pause bills the time since the last report from the CPU time and
  # memory the node read as it paused the VM, which daemons before those
  # readings leave out; their last interval goes unbilled, or bills no
  # memory past the request.
  defp pause_usage(%Sandbox{purpose: :agent, platform: :linux} = sandbox, %{"cpu_ms" => cpu_ms} = data)
       when is_integer(cpu_ms) and cpu_ms >= 0, do: usage(sandbox, cpu_ms, DateTime.utc_now(), resident_bytes(data))

  defp pause_usage(_sandbox, _data), do: nil

  # A daemon shutdown (or a pause whose caller lost the result) can leave
  # the VM paused without a server pause. Repeated reports also heal old
  # paused rows, without continually moving their archive age forward.
  defp put_reported_pause(%{state: :paused} = attrs, sandbox) do
    paused_at = if sandbox.state == :paused, do: sandbox.paused_at || now(), else: now()

    Map.merge(attrs, %{
      paused_at: paused_at,
      residency_work_id: nil,
      guest_cpu_ms: nil,
      metered_cpu_ms: nil,
      metered_at: nil
    })
  end

  defp put_reported_pause(%{state: :running} = attrs, _sandbox), do: Map.put(attrs, :paused_at, nil)
  defp put_reported_pause(attrs, _sandbox), do: attrs

  # Guest CPU is the idle backstop for Amp Orbs only. On another Mac,
  # `last_active_at` measures the session lease (`Commands.end_lease/1`), and
  # a guest that keeps its CPU busy on its own (indexing, a booted simulator)
  # would hold the VM and its CI slot for as long as nobody uses it.
  defp put_guest_activity(attrs, %Sandbox{platform: :darwin, amp_orb_id: nil}, _reported), do: attrs

  # A running guest is active when it used more than @active_cpu_ms_per_second
  # of CPU since the last report that found it active. A smaller reading
  # than that one comes from a new VM process.
  defp put_guest_activity(attrs, %Sandbox{state: :running} = sandbox, %{"state" => "running", "cpu_ms" => cpu_ms})
       when is_integer(cpu_ms) do
    if guest_active?(sandbox, cpu_ms),
      do: Map.merge(attrs, %{guest_cpu_ms: cpu_ms, last_active_at: now()}),
      else: attrs
  end

  defp put_guest_activity(attrs, _sandbox, _reported), do: attrs

  defp guest_active?(%Sandbox{guest_cpu_ms: last, last_active_at: %DateTime{} = since}, cpu_ms) when is_integer(last) do
    cpu_ms < last or cpu_ms - last > DateTime.diff(now(), since, :second) * @active_cpu_ms_per_second
  end

  defp guest_active?(%Sandbox{}, _cpu_ms), do: true

  # Amp pauses an Orb when its thread goes idle. A running Orb whose guest
  # stayed quiet for @orb_idle_pause_after_seconds is paused here in case
  # that pause never arrives.
  defp idle_orb?(%Sandbox{state: :running, amp_orb_id: orb_id, guest_cpu_ms: cpu_ms} = sandbox, attrs)
       when is_binary(orb_id) and is_integer(cpu_ms) do
    Map.get(attrs, :state) == :running and not Map.has_key?(attrs, :guest_cpu_ms) and
      is_struct(sandbox.last_active_at, DateTime) and
      DateTime.diff(now(), sandbox.last_active_at, :second) >= @orb_idle_pause_after_seconds
  end

  defp idle_orb?(_sandbox, _attrs), do: false

  defp enqueue_idle_orb_pause(%Sandbox{} = sandbox) do
    %{sandbox_id: sandbox.id, last_active_at: DateTime.to_iso8601(sandbox.last_active_at)}
    |> PauseIdleOrbWorker.new()
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: could not schedule the idle Orb pause",
          sandbox_id: sandbox.id,
          reason: inspect(reason)
        )
    end
  end

  # A resume in flight holds its memory reservation through `resuming`, and
  # the node lists the sandbox as paused until the restore completes, so
  # that report must not release the reservation early, unless the resume
  # has been stuck longer than one can take (its caller died). A node that
  # already reports the sandbox running settles it either way.
  defp keep_in_flight_state(attrs, %Sandbox{state: :resuming} = sandbox, "paused") do
    if stuck?(sandbox), do: attrs, else: Map.drop(attrs, [:state, :error_message])
  end

  defp keep_in_flight_state(attrs, %Sandbox{state: :creating} = sandbox, reported_state)
       when reported_state != "running" do
    if stuck?(sandbox), do: attrs, else: Map.drop(attrs, [:state, :error_message])
  end

  # A report captured before a pause or resume finished can arrive after its
  # result. Let a later report confirm an opposing state before adopting it.
  defp keep_in_flight_state(attrs, %Sandbox{state: state} = sandbox, reported_state)
       when (state == :running and reported_state == "paused") or (state == :paused and reported_state == "running") do
    if DateTime.diff(now(), sandbox.updated_at, :second) > @report_settle_seconds,
      do: attrs,
      else: Map.drop(attrs, [:state, :error_message])
  end

  defp keep_in_flight_state(attrs, _sandbox, _reported_state), do: attrs

  # A restore's node can report it running before the server records the
  # create answer, such as when the replica waiting on that answer shuts
  # down. Adopting the report keeps the archive as `mark_created/4` would:
  # a warm restore still reads its memory and lazy disks from it until
  # `memory_loaded`. Without this, `Archives.run/0` deleted it under a
  # resumed sandbox (production, 2026-11-28).
  defp keep_restore_archive(%{state: :running} = attrs, %Sandbox{state: :creating, archived_at: %DateTime{}} = sandbox),
    do: Map.merge(attrs, Archives.memory_loading_attrs(sandbox))

  defp keep_restore_archive(attrs, _sandbox), do: attrs

  # A restore or resume whose caller never recorded the node's answer, such
  # as a dashboard restore whose page went away, comes up through a report.
  # It starts a new lifetime, as `start_lifetime/1` does for one that
  # answered. Without it the row kept the lifetime that had ended before the
  # pause, and the next expiry sweep paused the sandbox a second after it
  # came back (production, 2026-12-10).
  defp start_reported_lifetime(%{state: :running} = attrs, %Sandbox{state: state, lifetime_seconds: seconds})
       when state in [:creating, :resuming] and is_integer(seconds),
       do: Map.put(attrs, :expires_at, DateTime.add(now(), seconds))

  defp start_reported_lifetime(attrs, _sandbox), do: attrs

  defp stuck?(%Sandbox{updated_at: updated_at}) do
    DateTime.diff(now(), updated_at, :second) > @stuck_after_seconds
  end

  # A restore that fails on the node leaves the sandbox archived: its archive
  # is still the only copy. A cached sandbox whose jail the node lost or
  # errored is archived too: its archive holds all the jail did.
  defp error_or_revert(sandbox, message, from_state \\ nil)

  defp error_or_revert(%Sandbox{} = sandbox, message, from_state) do
    cond do
      Archives.cached?(sandbox) ->
        Archives.release_cached(sandbox)
        :ok

      unfinished_restore?(sandbox) ->
        revert_restore(sandbox, message)

      true ->
        if mark_error(sandbox.id, message, from_state) == 1 and sandbox.state != :error,
          do: Events.record(sandbox, "failed", %{error_message: message})

        :ok
    end
  end

  # A restore still being created, or running on lazy disks its node had
  # not finished loading: the archive is its only complete copy, and an
  # errored row on a node is never restored again, which strands its Orb.
  defp unfinished_restore?(%Sandbox{state: :creating, archived_at: %DateTime{}}), do: true
  defp unfinished_restore?(%Sandbox{} = sandbox), do: Archives.loading_disks?(sandbox)

  # Guarded by the node the row was read on, so a restore that moved on to
  # another node meanwhile is left alone. A restore that had started running
  # gets the stop event `mark_error` would have recorded; one still being
  # created never started, and an errored one already stopped. The event
  # keeps why: the row read before the revert holds no error, and on
  # 2026-12-16 both Linux `failed` events of the day had an empty message
  # (a sandboxd rollout restarted the daemon while their disks loaded).
  defp revert_restore(sandbox, message) do
    if Archives.revert_restore(sandbox.id, sandbox.state, sandbox.node_name) == 1 and
         sandbox.state in [:running, :paused, :resuming],
       do: Events.record(sandbox, "failed", %{error_message: message})

    :ok
  end

  # Errors a sandbox from outside its lock (the node's socket process must
  # never wait on one), so it only applies when the row is still in the
  # state it was read in, and the epoch is incremented in SQL.
  defp mark_error(id, message, from_state) do
    query =
      then(from(s in Sandbox, where: s.id == ^id and s.state != :deleted), fn query ->
        if from_state, do: where(query, [s], s.state == ^from_state), else: query
      end)

    {count, _} =
      Repo.update_all(query,
        set: [state: :error, error_message: message, residency_work_id: nil, updated_at: now()],
        inc: [residency_epoch: 1]
      )

    count
  end

  @max_delete_retry_wait_seconds 60

  # `delete/1` keeps the first request's time, and each failure updates the
  # row, so the wait doubles from the first retry to the cap.
  defp delete_retry_due?(%Sandbox{delete_requested_at: requested_at, updated_at: failed_at}) do
    failing_for = DateTime.diff(failed_at, requested_at, :second)
    DateTime.diff(now(), failed_at, :second) >= min(failing_for, @max_delete_retry_wait_seconds)
  end

  defp maybe_put(attrs, _key, nil), do: attrs
  defp maybe_put(attrs, key, value), do: Map.put(attrs, key, value)

  defp maybe_put_state(attrs, "running"), do: Map.merge(attrs, %{state: :running, error_message: nil})
  defp maybe_put_state(attrs, "paused"), do: Map.merge(attrs, %{state: :paused, error_message: nil})
  defp maybe_put_state(attrs, _state), do: attrs

  # Runs off the socket process: `Nodes.call/4` blocks on a message the
  # socket itself has to deliver, so calling it inline would deadlock.
  defp delete_orphan(node_name, sandbox_id) do
    Logger.warning("sandboxes: deleting sandbox unknown to the server", sandbox_id: sandbox_id, node: node_name)

    Tasks.run_async(fn ->
      case Nodes.call(node_name, "delete", orphan_args(node_name, sandbox_id), []) do
        {:ok, _data} ->
          :ok

        {:error, reason} ->
          Logger.warning("sandboxes: failed to delete orphaned sandbox",
            sandbox_id: sandbox_id,
            node: node_name,
            reason: inspect(reason)
          )
      end
    end)
  end

  # ----- Helpers -----

  defp update_sandbox(%Sandbox{} = sandbox, attrs, event_attrs \\ %{}) do
    with {:ok, updated} <- sandbox |> Sandbox.update_changeset(attrs) |> Repo.update() do
      Events.record_transition(sandbox, updated, event_attrs)
      {:ok, updated}
    end
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp error_message(reason) when is_binary(reason), do: reason
  defp error_message(:no_node), do: "no node with the template ready is connected"
  defp error_message(:no_capacity), do: "no node has memory or disk left for the sandbox"

  defp error_message({:host_busy, :archived_image_room}),
    do: "no Mac has the disk room to pull the image the archive was made on"

  defp error_message({:host_busy, :archived_image_pulling}), do: "a Mac is downloading the image the archive was made on"

  defp error_message(:locked), do: "another operation on the sandbox is in progress"
  defp error_message(:not_connected), do: "node is not connected"
  defp error_message(:node_disconnected), do: "node disconnected during the operation"
  defp error_message(:timeout), do: "node did not answer in time"
  defp error_message(reason), do: inspect(reason)

  defp node_call(%Sandbox{platform: :linux} = sandbox, "create", args, opts),
    do: create_call(sandbox.node_name, args, opts)

  defp node_call(sandbox, "create", args, opts),
    do: stamp_create_sent(fn -> do_node_call(sandbox, "create", args, opts) end)

  defp node_call(sandbox, op, args, opts), do: do_node_call(sandbox, op, args, opts)

  defp do_node_call(sandbox, op, args, opts) do
    args = if sandbox.platform == :darwin, do: Map.put(args, :node_uid, sandbox.node_uid), else: args

    case Nodes.call(sandbox.node_name, op, args, opts) do
      # This exact native sentinel means admission refused the operation.
      # Joined cleanup/fencing errors must remain failures, not retryable
      # capacity denials. This also works with already-deployed host versions.
      {:error, "macOS sandbox capacity unavailable"} when sandbox.platform == :darwin -> {:error, :no_capacity}
      result -> result
    end
  end

  # Every Linux create goes through here. Of a new sandbox's caches (`:caches`,
  # best first, from `Tuist.Runners.CacheVolumes.sandbox_caches/2`), the first
  # whose master the node advertises becomes the create's `cache_grant`, if the
  # node accepts grants and can attach one to this kind of create; otherwise
  # the sandbox is created without one. The choice waits for the node because
  # a disk snapshot's holders are few and may lack the best volume. A cache is
  # never worth failing a create for: one the node could not copy (the master
  # went since its label was read) is retried without it. sandboxd resolves the grant before it creates
  # anything, so the retry reuses the id. The answer names the attached cache
  # under "cache", or why none was under "cache_skipped".
  defp create_call(node_name, args, opts) do
    {caches, args} = Map.pop(args, :caches, [])
    args = with_egress(args, node_name)

    case pick_cache(node_name, args, caches) do
      {:skip, reason} ->
        node_name |> send_create(args, opts) |> cache_skipped(reason)

      {:ok, cache} ->
        case send_create(node_name, Map.put(args, :cache_grant, cache_grant(args, cache)), opts) do
          {:ok, data} ->
            {:ok, Map.put(data, "cache", cache)}

          {:error, reason} = error ->
            if is_binary(reason) and String.contains?(reason, "cache image") do
              Logger.warning("sandboxes: cache not attached, creating without it",
                sandbox_id: args.sandbox_id,
                node: node_name,
                cache_volume_id: cache.volume_id,
                reason: reason
              )

              node_name |> send_create(args, opts) |> cache_skipped("node_refused")
            else
              error
            end
        end
    end
  end

  # A restricted sandbox's commands still reach the Tuist URL and the cache
  # endpoint they get on this node (`tuist_env/2`), so the node's policy
  # names their hosts too (`Tuist.Sandboxes.Egress`).
  defp with_egress(args, node_name) do
    case Map.pop(args, :egress_sandbox) do
      {nil, args} -> args
      {sandbox, args} -> Map.put(args, :egress, node_egress(%{sandbox | node_name: node_name}, sandbox.egress))
    end
  end

  defp node_egress(_sandbox, nil), do: nil

  defp node_egress(sandbox, egress) do
    sandbox = Repo.preload(sandbox, :account)
    urls = sandbox.account |> tuist_env(sandbox) |> Map.values()
    Egress.node_policy(egress, urls, sandbox.agent_hosts || [])
  end

  @doc """
  Replaces a Linux sandbox's egress policy (`Tuist.Sandboxes.Egress`; nil
  opens it) under its lock. A running sandbox's guest gets it at once and
  loses the connections it no longer allows; a paused one on its node gets
  it at its next resume, through the node, which keeps the policy; an
  archived one restores with it. `policy_id` names the egress policy
  (`EgressPolicies`) the rules were copied from, nil for rules of its own.
  Refused on macOS and for a sandbox on a node that is away or predates
  changes (`egress_changes`). `actor` is recorded with the change
  (`Tuist.Sandboxes.EgressChange`).
  """
  def update_egress(%Sandbox{id: id}, egress, actor, policy_id \\ nil) do
    with {:ok, egress} <- normalize_egress(egress) do
      with_sandbox_lock(id, fn -> with_fresh(id, &do_update_egress(&1, egress, actor, policy_id)) end)
    end
  end

  defp normalize_egress(egress) do
    case Egress.normalize(egress) do
      {:ok, egress} -> {:ok, egress}
      {:error, message} -> {:error, {:invalid_input, "`egress` #{message}"}}
    end
  end

  defp do_update_egress(%Sandbox{platform: :darwin}, _egress, _actor, _policy_id), do: {:error, :egress_linux_only}

  defp do_update_egress(%Sandbox{state: state}, _egress, _actor, _policy_id)
       when state not in [:running, :paused, :archived], do: {:error, {:invalid_state, state}}

  defp do_update_egress(%Sandbox{egress: egress, egress_policy_id: policy_id} = sandbox, egress, _actor, policy_id),
    do: {:ok, sandbox}

  # Following another policy with the same rules changes nothing on the node.
  defp do_update_egress(sandbox, egress, actor, policy_id) do
    change =
      "from #{inspect(sandbox.egress)} to #{inspect(egress)}#{if actor, do: " by #{guest_actor(actor, nil)}"}"

    with :ok <- EgressPolicies.allow_change(sandbox.account_id, [sandbox.egress, egress]),
         :ok <- if(sandbox.egress == egress, do: :ok, else: set_node_egress(sandbox, egress)),
         {:ok, updated} <- store_egress(sandbox, egress, actor, policy_id) do
      Logger.info("sandboxes: egress policy of sandbox #{sandbox.id} changed #{change}")
      {:ok, updated}
    else
      # The node may have applied it and only its answer got lost, which no
      # `EgressChange` row then shows.
      {:error, {:egress_change_failed, reason}} = error ->
        Logger.warning(
          "sandboxes: egress policy change of sandbox #{sandbox.id} #{change} failed and may be in force: #{inspect(reason)}"
        )

        error

      error ->
        error
    end
  end

  defp store_egress(sandbox, egress, actor, policy_id) do
    state = &%{"egress" => &1.egress, "egress_policy_id" => &1.egress_policy_id}

    Repo.transaction(fn ->
      case sandbox |> Ecto.Changeset.change(egress: egress, egress_policy_id: policy_id) |> Repo.update() do
        {:ok, updated} ->
          EgressPolicies.record_change(
            :sandbox_updated,
            %{
              account_id: sandbox.account_id,
              sandbox_id: sandbox.id,
              policy_id: policy_id,
              before: state.(sandbox),
              after: state.(updated)
            },
            actor
          )

          updated

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  # An archived sandbox's node no longer holds it: its restore sends the
  # policy the row has (`create_call/3`).
  defp set_node_egress(%Sandbox{node_name: nil}, _egress), do: :ok
  defp set_node_egress(%Sandbox{state: :archived}, _egress), do: :ok

  defp set_node_egress(sandbox, egress) do
    case Nodes.lookup(sandbox.node_name) do
      {:ok, _pid, %{egress_changes: true}} ->
        case node_call(sandbox, "set_egress", %{sandbox_id: sandbox.id, egress: node_egress(sandbox, egress)}, []) do
          {:ok, _data} -> :ok
          {:error, reason} -> {:error, {:egress_change_failed, reason}}
        end

      {:ok, _pid, _node} ->
        {:error, :egress_change_unsupported}

      _away ->
        {:error, :node_unavailable}
    end
  end

  # sandboxd keeps the policy in the sandbox's metadata, but a daemon without
  # egress support would drop it and resume the guest open.
  defp egress_enforced(%Sandbox{egress: nil}), do: :ok

  defp egress_enforced(%Sandbox{node_name: node_name}) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, %{egress: true}} -> :ok
      {:ok, _pid, _node} -> {:error, :egress_unsupported}
      # The resume's own call answers for a node that is away.
      _not_connected -> :ok
    end
  end

  defp send_create(node_name, args, opts), do: stamp_create_sent(fn -> Nodes.call(node_name, "create", args, opts) end)

  # The part of a boot's duration before the create that booted the VM was
  # sent: room, placement, and failed attempts before it.
  defp create_wait_ms(%{"create_sent_ms" => sent_ms}, started_at) when is_integer(sent_ms),
    do: max(sent_ms - started_at, 0)

  defp create_wait_ms(_data, _started_at), do: 0

  # Stamps a successful create's answer with when it was sent (monotonic ms,
  # "create_sent_ms"), so `boot/5` can tell how much of a boot's duration
  # passed before the create that booted the VM: waits for room, placement
  # and failed attempts before a fallback.
  defp stamp_create_sent(call) do
    sent_ms = System.monotonic_time(:millisecond)

    case call.() do
      {:ok, data} when is_map(data) -> {:ok, Map.put(data, "create_sent_ms", sent_ms)}
      result -> result
    end
  end

  # A cache drive cannot join a restored memory snapshot, so a template
  # create takes one only where shape snapshots carry its placeholder; a
  # disk snapshot clone cold boots and always can, and so does a new
  # sandbox restored from a disk snapshot's archive (no memory image) on a
  # daemon that takes grants with archives. Only those creates carry a
  # cache with `from_archive`: an archived session's restore never does
  # (`with_caches/4`).
  defp pick_cache(_node_name, _args, []), do: {:skip, nil}

  defp pick_cache(node_name, args, caches) do
    with {:grants, {:ok, _pid, %{cache_grants: true} = node}} <- {:grants, Nodes.lookup(node_name)},
         {:attachable, true} <- {:attachable, cache_drive_attachable?(node, args)},
         %{} = cache <- Enum.find(caches, &VolumeAffinities.holds_volume?(node_name, &1.scope)) do
      {:ok, cache}
    else
      {:grants, _} -> {:skip, "node_takes_no_grants"}
      {:attachable, _} -> {:skip, "node_cannot_attach"}
      nil -> {:skip, "node_holds_none"}
    end
  end

  defp cache_grant(args, cache) do
    %{
      id: args.sandbox_id,
      scope: cache.scope,
      base_generation: cache.base_generation,
      image_digest: cache.image_digest,
      content_digest: cache.content_digest
    }
  end

  defp cache_skipped({:ok, data}, reason) when is_binary(reason), do: {:ok, Map.put(data, "cache_skipped", reason)}
  defp cache_skipped(result, _reason), do: result

  # A disk snapshot's archive has a tail only for its lazy disks, and
  # still cold boots.
  defp cache_drive_attachable?(node, %{from_archive: source}),
    do:
      Map.get(node, :cache_grants_from_archive) == true and
        (not Map.has_key?(source, :tail_offset) or
           (source[:lazy_disks] == true and Map.get(node, :lazy_disk_snapshots) == true))

  defp cache_drive_attachable?(node, args),
    do: Map.has_key?(args, :from_disk_snapshot) or Map.get(node, :cache_drive_in_template) == true

  defp orphan_args(node_name, sandbox_id) do
    case Nodes.lookup(node_name) do
      {:ok, _pid, %{platform: "darwin", generation: generation}} -> %{sandbox_id: sandbox_id, node_uid: generation}
      _ -> %{sandbox_id: sandbox_id}
    end
  end
end
