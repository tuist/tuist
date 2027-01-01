defmodule Tuist.Runners.InteractiveSessions do
  @moduledoc """
  Creates and closes interactive runner access sessions.

  This context deliberately stores only server/control-plane session
  state. Browser clients receive short-lived session tokens through the
  eventual gateway path, while relay metadata and Tart VNC credentials
  remain host/server data.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Checks
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Claims
  alias Tuist.Runners.InteractiveSession
  alias Tuist.Runners.InteractiveSessionConnection
  alias Tuist.Runners.InteractiveShellBroker
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Workers.CloseDisconnectedInteractiveSessionWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Secrets

  require Logger

  @default_ttl_seconds 60 * 60
  @disconnect_grace_seconds 60
  @vnc_session_id_annotation "tuist.dev/vnc-session-id"
  @vnc_requested_at_annotation "tuist.dev/vnc-requested-at"
  @vnc_relay_token_hash_annotation "tuist.dev/vnc-relay-token-hash"
  @vnc_state_annotation "tuist.dev/vnc-state"
  @vnc_relay_host_annotation "tuist.dev/vnc-relay-host"
  @vnc_relay_port_annotation "tuist.dev/vnc-relay-port"
  @vnc_relay_ready_at_annotation "tuist.dev/vnc-relay-ready-at"
  # One port per guest from `DashboardVNCRelayPort` (infra/cluster-api-provider-tuist),
  # below the sandbox port relay's 5910.
  @vnc_relay_ports 5900..5909

  def vnc_session_id_annotation, do: @vnc_session_id_annotation
  def vnc_requested_at_annotation, do: @vnc_requested_at_annotation
  def vnc_relay_token_hash_annotation, do: @vnc_relay_token_hash_annotation
  def vnc_state_annotation, do: @vnc_state_annotation
  def vnc_relay_host_annotation, do: @vnc_relay_host_annotation
  def vnc_relay_port_annotation, do: @vnc_relay_port_annotation
  def vnc_relay_ready_at_annotation, do: @vnc_relay_ready_at_annotation

  def request_vnc(job, account, user), do: request(job, account, user, :vnc)
  def request_shell(job, account, user), do: request(job, account, user, :shell)

  defp request(
         %{workflow_job_id: workflow_job_id, account_id: account_id} = job,
         %Account{id: account_id} = account,
         %User{id: user_id} = user,
         kind
       ) do
    with :ok <- validate_job(job, kind), :ok <- authorize_secrets(workflow_job_id, account, user) do
      case current_for_job(account_id, workflow_job_id, kind) do
        %InteractiveSession{} = session ->
          session
          |> refresh_pod_from_job(job)
          |> refresh_token(user_id)

        nil ->
          create_session(job, user_id, kind)
      end
    end
  end

  defp request(_job, _account, _user, _kind), do: {:error, :account_mismatch}

  @doc """
  Whether `user` may reach into the job as far as the account's secrets go:
  `:ok` or `{:error, :secrets_access_required}`. A job that received any takes
  `:secrets_update`, on top of the interactive access callers check. So does an
  API job that is only claimed: Tuist hasn't decided yet what it receives, and
  what someone starts in the VM before that could read it afterwards.

  As GitLab does for jobs of protected branches, so does any job of a trusted
  check run, secrets or not: it can write the cache the default branch's
  builds read, and its plan decides what the jobs that receive secrets do. And
  a job Tuist started, of a check run or a remote build, opens without it only
  to the user who started it: one GitHub, a token or an agent without a user
  started has none.

  Asked again whenever either side of a session connects, because a job can be
  claimed again and receive secrets after its session was opened.
  """
  def authorize_secrets(workflow_job_id, account, user) do
    if needs_secrets_access?(workflow_job_id, account, user) and
         Authorization.authorize(:secrets_update, user, account) != :ok,
       do: {:error, :secrets_access_required},
       else: :ok
  end

  @doc "What to tell someone `authorize_secrets/3` refused."
  def secrets_message do
    "This job may hold the account's secrets, runs trusted code, or someone else started it, so reaching into it needs the account:secrets:write permission."
  end

  defp needs_secrets_access?(workflow_job_id, account, %User{id: user_id}) do
    holds_secrets?(workflow_job_id) or
      case started_by(workflow_job_id, account) do
        :trusted -> true
        # Nil when GitHub, a token or an agent without a user started it.
        {:user, starter_id} -> is_nil(starter_id) or starter_id != user_id
        # GitHub Actions jobs: Tuist doesn't know who started them.
        nil -> false
      end
  end

  defp may_hold_secrets?(workflow_job_id),
    do: holds_secrets?(workflow_job_id) or match?(%{trusted: true}, Checks.job_run(workflow_job_id))

  # The state first: a job runs only once its delivery is in the log.
  defp holds_secrets?(workflow_job_id) do
    undecided? =
      Repo.exists?(
        from(j in WorkflowJob,
          where: j.workflow_job_id == ^workflow_job_id and j.provider == "api" and j.status in ["queued", "claimed"]
        )
      )

    undecided? or Secrets.delivered?(workflow_job_id)
  end

  defp started_by(workflow_job_id, account) do
    case Checks.job_run(workflow_job_id) do
      %{trusted: true} ->
        :trusted

      %{created_by_user_id: user_id} ->
        {:user, user_id}

      nil ->
        case RemoteBuilds.get(account.id, workflow_job_id) do
          %RemoteBuild{created_by_user_id: user_id} -> {:user, user_id}
          nil -> nil
        end
    end
  end

  # Its requester's account was deleted.
  defp secrets_allow?(%InteractiveSession{requested_by_user_id: nil}), do: false

  defp secrets_allow?(%InteractiveSession{} = session) do
    session = Repo.preload(session, [:account, :requested_by_user])
    authorize_secrets(session.workflow_job_id, session.account, session.requested_by_user) == :ok
  end

  def current_for_job(account_id, workflow_job_id, kind)
      when is_integer(account_id) and is_integer(workflow_job_id) and kind in [:vnc, :shell] do
    InteractiveSession
    |> where(
      [session],
      session.account_id == ^account_id and session.workflow_job_id == ^workflow_job_id and
        session.kind == ^kind and is_nil(session.closed_at)
    )
    |> order_by([session], desc: session.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  def open?(session_id) when is_integer(session_id) do
    now = now()

    InteractiveSession
    |> where(
      [session],
      session.id == ^session_id and is_nil(session.closed_at) and session.expires_at > ^now
    )
    |> Repo.exists?()
  end

  def current_shell_for_pod(pod_name) when is_binary(pod_name) and pod_name != "" do
    now = now()
    binding = binding_for_pod(pod_name)

    InteractiveSession
    |> where(
      [session],
      session.kind == :shell and is_nil(session.closed_at) and
        session.expires_at > ^now
    )
    |> where_session_belongs_to_pod_or_binding(pod_name, binding)
    |> order_by([session], desc: session.inserted_at)
    |> limit(1)
    |> Repo.one()
    |> then(&if(&1 && secrets_allow?(&1), do: &1))
    |> refresh_pod_from_binding(pod_name, binding)
  end

  def current_shell_for_pod(_pod_name), do: nil

  def shell_discovery_miss_context(pod_name) when is_binary(pod_name) and pod_name != "" do
    now = now()

    open_sessions =
      InteractiveSession
      |> where(
        [session],
        session.kind == :shell and is_nil(session.closed_at) and session.expires_at > ^now
      )
      |> order_by([session], desc: session.inserted_at)
      |> limit(5)
      |> select([session], %{
        id: session.id,
        workflow_job_id: session.workflow_job_id,
        account_id: session.account_id,
        pod_name: session.pod_name,
        fleet_name: session.fleet_name,
        state: session.state,
        inserted_at: session.inserted_at
      })
      |> Repo.all()

    %{binding: binding_for_pod(pod_name), open_sessions: open_sessions}
  end

  def shell_discovery_miss_context(_pod_name), do: %{binding: nil, open_sessions: []}

  def validate_token(token, %Account{id: account_id}, %User{id: user_id}) when is_binary(token) and token != "" do
    now = now()
    hash = token_hash(token)

    InteractiveSession
    |> where(
      [session],
      session.token_hash == ^hash and session.account_id == ^account_id and
        session.requested_by_user_id == ^user_id and is_nil(session.closed_at) and session.expires_at > ^now
    )
    |> Repo.one()
    |> usable_session()
  end

  def validate_token(_token, %Account{}, %User{}), do: {:error, :invalid_or_expired}

  def validate_token(token, %User{id: user_id}) when is_binary(token) and token != "" do
    now = now()
    hash = token_hash(token)

    InteractiveSession
    |> where(
      [session],
      session.token_hash == ^hash and session.requested_by_user_id == ^user_id and is_nil(session.closed_at) and
        session.expires_at > ^now
    )
    |> Repo.one()
    |> usable_session()
  end

  def validate_token(_token, %User{}), do: {:error, :invalid_or_expired}

  defp usable_session(%InteractiveSession{} = session),
    do: if(secrets_allow?(session), do: {:ok, session}, else: {:error, :invalid_or_expired})

  defp usable_session(nil), do: {:error, :invalid_or_expired}

  def validate_shell_pod(session_id, pod_name) when is_integer(session_id) and is_binary(pod_name) and pod_name != "" do
    binding = binding_for_pod(pod_name)

    case shell_session_for_pod(session_id, pod_name, binding) do
      %InteractiveSession{} = session ->
        if secrets_allow?(session), do: refresh_valid_shell_pod(session, pod_name, binding), else: {:error, :not_found}

      nil ->
        {:error, :not_found}
    end
  end

  def validate_shell_pod(_session_id, _pod_name), do: {:error, :not_found}

  defp shell_session_for_pod(session_id, pod_name, binding) do
    now = now()

    InteractiveSession
    |> where(
      [session],
      session.id == ^session_id and session.kind == :shell and
        is_nil(session.closed_at) and session.expires_at > ^now
    )
    |> where_session_belongs_to_pod_or_binding(pod_name, binding)
    |> Repo.one()
  end

  defp refresh_valid_shell_pod(session, pod_name, binding) do
    case refresh_pod_from_binding(session, pod_name, binding) do
      %InteractiveSession{} = refreshed -> {:ok, refreshed}
      nil -> {:error, :not_found}
    end
  end

  def mark_shell_ready(%InteractiveSession{kind: :shell, closed_at: nil} = session) do
    transition(session, :ready)
  end

  def mark_shell_ready(%InteractiveSession{}), do: {:error, :closed_session}

  def request_vnc_relay(%InteractiveSession{kind: :vnc, closed_at: nil} = session) do
    now = now()

    Environment.runners_namespace()
    |> K8sClient.patch_pod(session.pod_name, %{
      "metadata" => %{
        "annotations" => %{
          @vnc_session_id_annotation => Integer.to_string(session.id),
          @vnc_requested_at_annotation => DateTime.to_iso8601(now),
          @vnc_relay_token_hash_annotation => Base.url_encode64(session.token_hash, padding: false)
        }
      }
    })
    |> case do
      {:ok, _pod} ->
        :ok

      {:error, :not_found} ->
        _ = close(session, "pod_not_found")
        {:error, :pod_unavailable}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def request_vnc_relay(_session), do: {:error, :unsupported_session}

  def sync_vnc_relay_state(%InteractiveSession{kind: :vnc, closed_at: nil} = session) do
    case K8sClient.get_pod(Environment.runners_namespace(), session.pod_name) do
      {:ok, pod} ->
        sync_vnc_relay_state_from_pod(session, pod)

      {:error, :not_found} ->
        close(session, "pod_not_found")

      {:error, reason} ->
        {:error, reason}
    end
  end

  def sync_vnc_relay_state(%InteractiveSession{} = session), do: {:ok, session}

  def mark_vnc_relay_ready(%InteractiveSession{kind: :vnc, closed_at: nil} = session, relay_host, relay_port)
      when is_binary(relay_host) and relay_host != "" and is_integer(relay_port) and relay_port > 0 and
             relay_port <= 65_535 do
    transition(session, {:relay_ready, relay_host, relay_port})
  end

  def mark_vnc_relay_ready(%InteractiveSession{}, _relay_host, _relay_port), do: {:error, :closed_session}

  def disconnect_grace_seconds, do: @disconnect_grace_seconds

  def mark_active(session, connection_id \\ Ecto.UUID.generate())

  def mark_active(%InteractiveSession{closed_at: nil} = session, connection_id)
      when is_binary(connection_id) and connection_id != "" do
    transition(session, {:connect, connection_id})
  end

  def mark_active(%InteractiveSession{}, _connection_id), do: {:error, :closed_session}

  def schedule_disconnect_close(session, connection_id, opts \\ [])

  def schedule_disconnect_close(%InteractiveSession{id: id}, connection_id, opts)
      when is_binary(connection_id) and connection_id != "" do
    now = now()
    grace_seconds = Keyword.get(opts, :grace_seconds, @disconnect_grace_seconds)

    InteractiveSessionConnection
    |> where(
      [connection],
      connection.interactive_session_id == ^id and connection.connection_id == ^connection_id and
        is_nil(connection.disconnected_at)
    )
    |> Repo.update_all(set: [disconnected_at: now, updated_at: now])

    %{session_id: id, connection_id: connection_id}
    |> CloseDisconnectedInteractiveSessionWorker.new(schedule_in: grace_seconds)
    |> Oban.insert()
  end

  def schedule_disconnect_close(%InteractiveSession{}, _connection_id, _opts), do: {:ok, :inactive_session}

  def close_disconnected_connection(%InteractiveSession{id: id}, connection_id)
      when is_binary(connection_id) and connection_id != "" do
    now = now()

    InteractiveSessionConnection
    |> where(
      [connection],
      connection.interactive_session_id == ^id and connection.connection_id == ^connection_id and
        is_nil(connection.disconnected_at)
    )
    |> Repo.update_all(set: [disconnected_at: now, updated_at: now])

    close_if_disconnected(id, connection_id)
  end

  def close_disconnected_connection(%InteractiveSession{}, _connection_id), do: {:ok, :inactive_session}

  def close_if_disconnected(session_id, connection_id)
      when is_integer(session_id) and is_binary(connection_id) and connection_id != "" do
    case close_disconnected(session_id, connection_id) do
      {:ok, %InteractiveSession{} = closed} ->
        with :ok <- clear_vnc_relay_request(closed) do
          {:ok, closed}
        end

      {:ok, result} ->
        {:ok, result}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def close(%InteractiveSession{} = session, reason \\ "user") do
    # Pod events belong to the pod, but a client's timer belongs to its grant.
    query = from(s in InteractiveSession, where: s.id == ^session.id and s.pod_name == ^session.pod_name)

    query =
      if reason in ["shell_exit", "pod_not_found"],
        do: query,
        else: where(query, [s], s.token_hash == ^session.token_hash)

    case close_open(query, reason, now()) do
      [closed] ->
        {:ok, closed}

      [] ->
        case Repo.get(InteractiveSession, session.id) do
          %InteractiveSession{state: :closed} = closed -> {:ok, closed}
          _ -> {:ok, :no_open_session}
        end
    end
  end

  @doc """
  Closes the job's open session on behalf of the user who currently holds
  it. `requested_by_user_id` tracks the latest requester (see
  `refresh_token/2`), so scoping the lookup to it means a stale or forged
  client cannot end a session another user is working in.
  """
  def close_for_job(account_id, workflow_job_id, kind, %User{id: user_id}, reason \\ "user")
      when is_integer(account_id) and is_integer(workflow_job_id) and kind in [:vnc, :shell] do
    case current_for_job_and_user(account_id, workflow_job_id, kind, user_id) do
      nil ->
        {:ok, :no_open_session}

      %InteractiveSession{} = session ->
        with :ok <- clear_vnc_relay_request(session) do
          close(session, reason)
        end
    end
  end

  defp current_for_job_and_user(account_id, workflow_job_id, kind, user_id) do
    InteractiveSession
    |> where(
      [session],
      session.account_id == ^account_id and session.workflow_job_id == ^workflow_job_id and
        session.kind == ^kind and session.requested_by_user_id == ^user_id and
        is_nil(session.closed_at)
    )
    |> order_by([session], desc: session.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  def close_by_pod_name(pod_name, %DateTime{} = closed_at, reason \\ "pod_exit")
      when is_binary(pod_name) and pod_name != "" do
    sessions =
      InteractiveSession
      |> where([session], session.pod_name == ^pod_name)
      |> close_open(reason, closed_at)

    for %{kind: :shell} = session <- sessions do
      :ok = InteractiveShellBroker.broadcast_to_client(session.id, :runner_disconnected)
    end

    {:ok, List.last(sessions, :no_open_session)}
  end

  def close_expired(now \\ now()) do
    sessions =
      InteractiveSession
      |> where([session], is_nil(session.closed_at) and session.expires_at <= ^now)
      |> Repo.all()

    Enum.reduce_while(sessions, {:ok, 0}, fn session, {:ok, count} ->
      result =
        with :ok <- clear_vnc_relay_request(session) do
          InteractiveSession
          |> where([s], s.id == ^session.id and s.expires_at <= ^now)
          |> close_open("expired", now)
        end

      case result do
        closed when is_list(closed) ->
          {:cont, {:ok, count + length(closed)}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  def vnc_requestable?(job), do: validate_job(job, :vnc) == :ok
  def shell_requestable?(job), do: validate_job(job, :shell) == :ok

  defp sync_vnc_relay_state_from_pod(session, pod) do
    annotations = get_in(pod, ["metadata", "annotations"]) || %{}
    session_id = Integer.to_string(session.id)

    # tart-kubelet annotates the relay's host and port, but the host is
    # derived from the Pod's Node (`Tuist.Environment.macos_relay_host/1`)
    # and the port must be one the node's egress Service declares, so a
    # compromised host cannot point the server at anything else, unless the
    # kill switch (`FeatureFlags.macos_relay_derived_address_enabled?/1`) is on.
    with ^session_id <- annotations[@vnc_session_id_annotation],
         "ready" <- annotations[@vnc_state_annotation],
         relay_port_raw when is_binary(relay_port_raw) <- annotations[@vnc_relay_port_annotation],
         {relay_port, ""} <- Integer.parse(relay_port_raw),
         {:ok, relay_host, relay_port} <-
           vnc_relay_target(session, pod, annotations[@vnc_relay_host_annotation], relay_port) do
      if {relay_host, relay_port} != {session.relay_host, session.relay_port} do
        Logger.info(
          "runners: VNC session #{session.id} of account #{session.account_id} requested by user #{session.requested_by_user_id} relays through #{relay_host}:#{relay_port}"
        )
      end

      transition(session, {:relay_ready, relay_host, relay_port})
    else
      _ -> {:ok, session}
    end
  end

  defp vnc_relay_target(session, pod, reported_host, relay_port) do
    derived? = FeatureFlags.macos_relay_derived_address_enabled?()
    node_name = get_in(pod, ["spec", "nodeName"])
    derived_host = Environment.macos_relay_host(node_name)
    target = resolve_vnc_relay(derived?, derived_host, reported_host, relay_port)

    # Polled on every refresh of the job page: warn once per target, or on
    # every poll while the session is refused.
    if (reported_host != derived_host or relay_port not in @vnc_relay_ports) and vnc_relay_changed?(session, target) do
      Logger.warning(
        "runners: node #{inspect(node_name)} reported VNC relay #{inspect(reported_host)}:#{relay_port} for session #{session.id}, " <>
          "derived #{inspect(derived_host)} with a port in #{inspect(@vnc_relay_ports)}, " <>
          if(target == :error, do: "refusing it", else: "dialing the #{if derived?, do: "derived", else: "reported"} one")
      )
    end

    target
  end

  defp resolve_vnc_relay(true = _derived?, derived_host, _reported_host, relay_port)
       when is_binary(derived_host) and relay_port in @vnc_relay_ports, do: {:ok, derived_host, relay_port}

  defp resolve_vnc_relay(true = _derived?, _derived_host, _reported_host, _relay_port), do: :error

  defp resolve_vnc_relay(false = _derived?, _derived_host, reported_host, relay_port)
       when is_binary(reported_host) and reported_host != "" and relay_port in 1..65_535,
       do: {:ok, reported_host, relay_port}

  defp resolve_vnc_relay(false = _derived?, _derived_host, _reported_host, _relay_port), do: :error

  defp vnc_relay_changed?(session, {:ok, host, port}), do: {host, port} != {session.relay_host, session.relay_port}
  defp vnc_relay_changed?(_session, :error), do: true

  # A relay or socket can answer after a connection, pod change or close.
  # Decide from the locked row, including the TTL after waiting for the lock.
  defp transition(snapshot, event) do
    Repo.transact(fn ->
      session =
        InteractiveSession
        |> where(
          [s],
          s.id == ^snapshot.id and s.pod_name == ^snapshot.pod_name and s.kind == ^snapshot.kind and
            s.token_hash == ^snapshot.token_hash and is_nil(s.closed_at)
        )
        |> lock("FOR UPDATE")
        |> Repo.one()

      now = now()

      if session && DateTime.after?(session.expires_at, now) do
        apply_event(%{session | token: snapshot.token}, event, now)
      else
        {:error, :closed_session}
      end
    end)
  end

  defp apply_event(session, {:connect, connection_id}, now) do
    attrs = %{state: :active, connected_at: session.connected_at || now, last_activity_at: now, updated_at: now}

    with {:ok, active} <- Repo.update(InteractiveSession.changeset(session, attrs)),
         {:ok, _connection} <- create_connection(active.id, connection_id, now) do
      if may_hold_secrets?(active.workflow_job_id) do
        Audit.record!(
          active.account_id,
          "connected",
          "interactive_session",
          active.id,
          %User{id: active.requested_by_user_id},
          %{
            "name" => "#{active.kind} • #{active.workflow_job_id}",
            "kind" => to_string(active.kind),
            "workflow_job_id" => active.workflow_job_id
          }
        )
      end

      {:ok, %{active | token: nil}}
    end
  end

  defp apply_event(session, event, now) do
    state = if session.state == :requested, do: :ready, else: session.state
    attrs = %{state: state, last_activity_at: now, updated_at: now}

    attrs =
      case event do
        :ready ->
          attrs

        {:relay_ready, host, port} ->
          Map.merge(attrs, %{relay_host: host, relay_port: port, relay_ready_at: session.relay_ready_at || now})
      end

    Repo.update(InteractiveSession.changeset(session, attrs))
  end

  defp validate_job(%{fleet_name: fleet_name, status: status, pod_name: pod_name}, kind) do
    platforms = if kind == :vnc, do: [:macos], else: [:macos, :linux]

    cond do
      Catalog.fleet_platform(fleet_name) not in platforms ->
        {:error, :unsupported_platform}

      status not in ["claimed", "running"] ->
        {:error, :job_not_running}

      not is_binary(pod_name) or pod_name == "" ->
        {:error, :pod_unavailable}

      true ->
        :ok
    end
  end

  defp validate_job(_job, _kind), do: {:error, :unsupported_platform}

  defp close_open(query, reason, closed_at) do
    {_count, closed} =
      query
      |> where([s], is_nil(s.closed_at))
      |> select([s], s)
      |> Repo.update_all(
        set: [state: :closed, closed_at: DateTime.truncate(closed_at, :second), close_reason: reason, updated_at: now()]
      )

    closed
  end

  defp close_disconnected(session_id, connection_id) do
    Repo.transaction(fn ->
      session =
        InteractiveSession
        |> where([candidate], candidate.id == ^session_id)
        |> lock("FOR UPDATE")
        |> Repo.one()

      cond do
        is_nil(session) ->
          :no_open_session

        not is_nil(session.closed_at) and session.close_reason == "browser_disconnect" ->
          session

        not is_nil(session.closed_at) ->
          :no_open_session

        true ->
          close_if_last_disconnected_connection(session, connection_id)
      end
    end)
  end

  defp close_if_last_disconnected_connection(%InteractiveSession{} = session, connection_id) do
    connection =
      Repo.get_by(InteractiveSessionConnection,
        interactive_session_id: session.id,
        connection_id: connection_id
      )

    cond do
      is_nil(connection) ->
        :no_open_connection

      is_nil(connection.disconnected_at) ->
        :still_connected

      active_connection?(session.id) ->
        :active_connections

      newer_disconnected_connection?(connection) ->
        :newer_disconnect_pending

      true ->
        {:ok, closed} = close(session, "browser_disconnect")
        closed
    end
  end

  @doc """
  `:attached` while a client (a browser terminal, `tuist runner ssh` or an
  MCP command) is connected to the session, else since when nobody has been:
  its last client's disconnect, or its last activity when none ever connected.
  The reconnect grace (`disconnect_grace_seconds/0`) counts from it.
  """
  def unattended_since(%InteractiveSession{id: id} = session) do
    if active_connection?(id) do
      :attached
    else
      InteractiveSessionConnection
      |> where([connection], connection.interactive_session_id == ^id)
      |> select([connection], max(connection.disconnected_at))
      |> Repo.one() || session.last_activity_at || session.inserted_at
    end
  end

  defp active_connection?(interactive_session_id) do
    InteractiveSessionConnection
    |> where(
      [connection],
      connection.interactive_session_id == ^interactive_session_id and is_nil(connection.disconnected_at)
    )
    |> Repo.exists?()
  end

  defp newer_disconnected_connection?(%InteractiveSessionConnection{
         id: id,
         interactive_session_id: interactive_session_id,
         disconnected_at: disconnected_at
       }) do
    InteractiveSessionConnection
    |> where(
      [connection],
      connection.interactive_session_id == ^interactive_session_id and not is_nil(connection.disconnected_at) and
        (connection.disconnected_at > ^disconnected_at or
           (connection.disconnected_at == ^disconnected_at and connection.id > ^id))
    )
    |> Repo.exists?()
  end

  defp clear_vnc_relay_request(%InteractiveSession{kind: :vnc, pod_name: pod_name} = session)
       when is_binary(pod_name) and pod_name != "" do
    case K8sClient.get_pod(Environment.runners_namespace(), pod_name) do
      {:ok, pod} ->
        annotations = get_in(pod, ["metadata", "annotations"]) || %{}

        # A renewal keeps the session id but replaces the grant. Pin the pod
        # version too, so a renewal between this lookup and the patch wins.
        if annotations[@vnc_session_id_annotation] == Integer.to_string(session.id) and
             annotations[@vnc_relay_token_hash_annotation] == Base.url_encode64(session.token_hash, padding: false) do
          clear_vnc_relay_annotations(pod_name, get_in(pod, ["metadata", "resourceVersion"]))
        else
          :ok
        end

      {:error, :not_found} ->
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp clear_vnc_relay_request(%InteractiveSession{}), do: :ok

  defp clear_vnc_relay_annotations(pod_name, resource_version) do
    Environment.runners_namespace()
    |> K8sClient.patch_pod(pod_name, %{
      "metadata" => %{
        "resourceVersion" => resource_version,
        "annotations" => %{
          @vnc_session_id_annotation => nil,
          @vnc_requested_at_annotation => nil,
          @vnc_relay_token_hash_annotation => nil,
          @vnc_state_annotation => nil,
          @vnc_relay_host_annotation => nil,
          @vnc_relay_port_annotation => nil,
          @vnc_relay_ready_at_annotation => nil
        }
      }
    })
    |> case do
      {:ok, _pod} -> :ok
      {:error, :not_found} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp create_session(job, user_id, kind) do
    {token, hash} = build_token()
    now = now()
    binding = binding_for_job(job)

    attrs = %{
      account_id: job.account_id,
      workflow_job_id: job.workflow_job_id,
      pod_name: session_pod_name(job, binding),
      fleet_name: session_fleet_name(job, binding),
      kind: kind,
      state: :requested,
      token_hash: hash,
      requested_by_user_id: user_id,
      expires_at: DateTime.add(now, @default_ttl_seconds, :second),
      last_activity_at: now
    }

    %InteractiveSession{}
    |> InteractiveSession.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, session} ->
        {:ok, %{session | token: token}}

      {:error, changeset} ->
        case current_for_job(job.account_id, job.workflow_job_id, kind) do
          %InteractiveSession{} = session ->
            session
            |> refresh_pod_from_binding()
            |> refresh_token(user_id)

          nil ->
            {:error, changeset}
        end
    end
  end

  defp refresh_pod_from_binding(%InteractiveSession{} = session) do
    refresh_pod_from_binding(session, nil, binding_for_session(session))
  end

  defp refresh_pod_from_job(%InteractiveSession{} = session, job) do
    binding = binding_for_job(job)

    refresh_pod_from_candidate(session, session_pod_name(job, binding), session_fleet_name(job, binding))
  end

  defp refresh_pod_from_binding(nil, _pod_name, _binding), do: nil

  defp refresh_pod_from_binding(%InteractiveSession{} = session, pod_name, binding) do
    if binding_refreshable?(session, pod_name, binding) do
      refresh_pod_from_candidate(session, binding.pod_name, binding.fleet_name)
    else
      session
    end
  end

  defp binding_refreshable?(_session, _pod_name, nil), do: false

  defp binding_refreshable?(session, pod_name, binding) do
    binding_matches_session?(binding, session) and requested_pod_matches_binding?(pod_name, binding)
  end

  defp requested_pod_matches_binding?(pod_name, _binding) when not is_binary(pod_name), do: true
  defp requested_pod_matches_binding?("", _binding), do: true
  defp requested_pod_matches_binding?(pod_name, binding), do: pod_name == binding.pod_name

  defp refresh_pod_from_candidate(%InteractiveSession{} = session, pod_name, fleet_name)
       when is_binary(pod_name) and pod_name != "" and is_binary(fleet_name) and fleet_name != "" do
    if session.pod_name == pod_name and session.fleet_name == fleet_name do
      session
    else
      session
      |> InteractiveSession.changeset(%{
        pod_name: pod_name,
        fleet_name: fleet_name,
        updated_at: now()
      })
      |> Repo.update()
      |> case do
        {:ok, updated} ->
          updated

        {:error, changeset} ->
          Logger.warning("runners: failed to reconcile interactive session pod",
            session_id: session.id,
            workflow_job_id: session.workflow_job_id,
            changeset_errors: inspect(changeset.errors)
          )

          session
      end
    end
  end

  defp refresh_pod_from_candidate(%InteractiveSession{} = session, _pod_name, _fleet_name), do: session

  defp refresh_token(%InteractiveSession{} = session, user_id) do
    {token, hash} = build_token()
    now = now()

    session
    |> InteractiveSession.changeset(%{
      token_hash: hash,
      requested_by_user_id: user_id,
      expires_at: DateTime.add(now, @default_ttl_seconds, :second),
      last_activity_at: now,
      updated_at: now
    })
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:ok, %{updated | token: token}}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp refresh_token(nil, _user_id), do: {:error, :not_found}

  defp binding_for_pod(pod_name) do
    case Claims.by_pod_name(pod_name) do
      {:ok, binding} ->
        binding

      :error ->
        runner_session_for_pod(pod_name)
    end
  end

  defp claim_for_workflow_job(workflow_job_id) when is_integer(workflow_job_id) do
    case Claims.by_workflow_job_id(workflow_job_id) do
      {:ok, binding} -> binding
      :error -> nil
    end
  end

  defp binding_for_job(%{workflow_job_id: workflow_job_id, account_id: account_id}) do
    case claim_for_workflow_job(workflow_job_id) do
      %{account_id: ^account_id} = binding -> binding
      _binding -> runner_session_for_workflow_job(workflow_job_id, account_id)
    end
  end

  defp binding_for_session(%InteractiveSession{} = session) do
    binding_for_job(%{workflow_job_id: session.workflow_job_id, account_id: session.account_id})
  end

  defp runner_session_for_pod(pod_name) do
    case RunnerSessions.live_for_pod(pod_name) do
      {:ok, binding} -> binding
      :error -> nil
    end
  end

  defp runner_session_for_workflow_job(workflow_job_id, account_id) do
    case RunnerSessions.live_for_workflow_job(workflow_job_id, account_id) do
      {:ok, binding} -> binding
      :error -> nil
    end
  end

  defp binding_matches_session?(binding, %InteractiveSession{} = session) do
    session.workflow_job_id == binding.workflow_job_id and session.account_id == binding.account_id
  end

  defp where_session_belongs_to_pod_or_binding(query, pod_name, nil) do
    where(query, [session], session.pod_name == ^pod_name)
  end

  # A claim is keyed by Pod and outlives the job it was minted for, so its
  # `workflow_job_id` is NULL between a displaced job being detached and the
  # next one binding. The Pod still holds the session, so it matches on
  # `pod_name` alone. An `== nil` comparison raises instead.
  defp where_session_belongs_to_pod_or_binding(query, pod_name, %{workflow_job_id: nil}) do
    where(query, [session], session.pod_name == ^pod_name)
  end

  defp where_session_belongs_to_pod_or_binding(query, pod_name, binding) do
    where(
      query,
      [session],
      session.pod_name == ^pod_name or
        (session.workflow_job_id == ^binding.workflow_job_id and session.account_id == ^binding.account_id)
    )
  end

  defp session_pod_name(_job, %{pod_name: claim_pod_name}) when is_binary(claim_pod_name) and claim_pod_name != "" do
    claim_pod_name
  end

  defp session_pod_name(%{pod_name: pod_name}, _claim), do: pod_name

  defp session_fleet_name(_job, %{fleet_name: claim_fleet_name})
       when is_binary(claim_fleet_name) and claim_fleet_name != "" do
    claim_fleet_name
  end

  defp session_fleet_name(%{fleet_name: fleet_name}, _claim), do: fleet_name

  defp create_connection(interactive_session_id, connection_id, connected_at) do
    %InteractiveSessionConnection{}
    |> InteractiveSessionConnection.changeset(%{
      interactive_session_id: interactive_session_id,
      connection_id: connection_id,
      connected_at: connected_at
    })
    |> Repo.insert()
  end

  defp build_token do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    {token, token_hash(token)}
  end

  defp token_hash(token), do: :crypto.hash(:sha256, token)

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
