defmodule Tuist.OnceEvents.RunEventService do
  @moduledoc """
  gRPC server implementation of `once.events.v1.RunEventService` for the
  Tuist server.

  Handles the four RPCs the client uses to negotiate capabilities, obtain a
  project-scoped argv hash key, stream run events, and probe run
  acknowledgement state on reconnect. The bearer token in the
  `authorization` metadata is resolved by the same code as the HTTP API, so a
  signed-in user, an account token or a project token all work. A project token
  already identifies its project. Every other credential names the project it
  reports to in the `once-project-id` metadata (`account/project`), and must be
  allowed to create runs in it.
  """
  use GRPC.Server, service: Once.Events.V1.RunEventService.Service

  alias Once.Events.V1.AckDisposition
  alias Once.Events.V1.ArgvHashKey
  alias Once.Events.V1.BatchAck
  alias Once.Events.V1.RunCompleted
  alias Once.Events.V1.RunEventAck
  alias Once.Events.V1.RunFinalization
  alias Once.Events.V1.ServerCapabilities
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Authentication.SubjectCache
  alias Tuist.Authorization
  alias Tuist.Checks.Logs
  alias Tuist.Checks.Targets
  alias Tuist.Environment
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyInventory
  alias Tuist.OnceEvents.Projector
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Telemetry

  require Logger

  @protocol_version "1.0"
  # Bumped alongside RFC 0009. `v2` clients may emit `SafeLiteral` for
  # workspace-manifest tokens (target labels, feature names) in
  # addition to the frozen tool/verb allowlist. Older clients keep
  # declaring `v1` and continue to hash those tokens.
  @safe_literal_allowlist_version "2026.09.15-v2"
  @max_batch_bytes 4 * 1024 * 1024
  @max_event_bytes 512 * 1024
  @max_unacked_events 4096
  @max_log_chunk_bytes 64 * 1024
  @finalization_grace_ms 15_000
  @dedup_retention_seconds 86_400
  @argv_hash_key_ttl_ms 24 * 60 * 60 * 1000
  @argv_hash_key_grace_ms 24 * 60 * 60 * 1000
  @project_header "once-project-id"
  @max_project_id_bytes 256

  # ---- GetServerCapabilities -----------------------------------------

  @supported_features ["dependency_inventory.v1", "dependency_inventory.declared_license.v1"]

  def get_server_capabilities(_req, stream) do
    # Only a check job's page draws the graph of its targets and shows what they
    # print, so no other client is asked to send either.
    check_job? = check_job?(stream)

    %ServerCapabilities{
      supported_protocol_versions: [@protocol_version],
      max_batch_bytes: @max_batch_bytes,
      max_event_bytes: @max_event_bytes,
      max_unacked_events: @max_unacked_events,
      max_log_chunk_bytes: @max_log_chunk_bytes,
      required_features: [],
      supported_features: if(check_job?, do: @supported_features ++ ["graph_plan.v1"], else: @supported_features),
      log_ingestion_available: check_job?,
      raw_event_retention_available: false,
      finalization_grace_ms: @finalization_grace_ms,
      dedup_retention_seconds: @dedup_retention_seconds,
      safe_literal_allowlist_version: @safe_literal_allowlist_version
    }
  end

  defp check_job?(stream) do
    case resolve_identity(stream, nil) do
      {:ok, _project, _account_id, snapshot} -> Targets.reporter(snapshot.subject) != nil
      _ -> false
    end
  rescue
    # Every client asks for the capabilities, and none needs the database for
    # the rest of them.
    error ->
      Logger.warning("checks: couldn't tell whether a stream is a check job's: #{Exception.message(error)}")
      false
  end

  # ---- GetArgvHashKey ------------------------------------------------

  def get_argv_hash_key(req, stream) do
    case resolve_project(stream, req.project_id) do
      {:ok, project} ->
        key = derive_argv_hash_key(project)

        %ArgvHashKey{
          key_id: key.key_id,
          key_bytes: key.key_bytes,
          expires_at_epoch_ms: key.expires_at_epoch_ms,
          grace_after_expiry_ms: @argv_hash_key_grace_ms
        }

      {:error, reason} ->
        refuse!(:get_argv_hash_key, :admission, reason)
    end
  end

  # ---- PublishRunEvents ---------------------------------------------

  # Recheck by the original subject deadline, never by a new stream-relative
  # interval. Hot batches cannot renew stale permissions or credential expiry.
  def publish_run_events(request_stream, stream) do
    {project, account_id, freshness} =
      case resolve_identity(stream, nil) do
        {:ok, project, account_id, freshness} -> {project, account_id, freshness}
        {:error, reason} -> refuse!(:publish_run_events, :admission, reason)
      end

    check_job = Targets.reporter(freshness.subject)

    _last_check =
      Enum.reduce(request_stream, freshness, fn batch, checked_at ->
        checked_at = reauthenticate!(stream, project, checked_at)
        ack = handle_batch(batch, project, account_id, check_job)
        GRPC.Server.send_reply(stream, ack)
        checked_at
      end)

    :ok
  end

  defp reauthenticate!(stream, project, freshness) do
    if now_ms() < freshness.valid_until and
         (is_nil(freshness.expires_at) or System.system_time(:millisecond) < freshness.expires_at * 1_000) do
      freshness
    else
      case resolve_identity(stream, nil) do
        {:ok, refreshed, _account_id, snapshot} when refreshed.id == project.id -> snapshot
        {:error, reason} -> refuse!(:publish_run_events, :recheck, reason)
        _ -> refuse!(:publish_run_events, :recheck, "missing or invalid bearer or project access")
      end
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp handle_batch(batch, project, account_id, check_job) do
    # An empty batch carries `gap_advances` instead of events, and its
    # `seq_from` is one past the last dropped sequence, so the arithmetic
    # below lands on that sequence and lets the client retire the lost
    # range. Either way the ack never regresses below what we already
    # hold, which the client treats as a fatal protocol violation.
    {stored_seq, expired?} = OnceEvents.admit_batch(project.id, batch.run_id)
    batch_last_seq = batch.seq_from + length(batch.events) - 1

    if expired? do
      # A lost acknowledgement can be replayed after details expire. Never
      # recreate the rows or advance the mark past what was actually stored.
      disposition = if batch_last_seq > stored_seq, do: :ACK_DISPOSITION_REJECTED_STALE, else: :ACK_DISPOSITION_ACCEPTED
      ack(batch, project, disposition, stored_seq)
    else
      project_live_batch(batch, project, account_id, check_job, stored_seq, batch_last_seq)
    end
  end

  defp project_live_batch(batch, project, account_id, check_job, stored_seq, batch_last_seq) do
    loss? =
      batch.gap_advances != [] or batch.producer_dropped_events > 0 or batch.seq_from > stored_seq + 1 or
        Enum.any?(Enum.with_index(batch.events, batch.seq_from), &event_loss?/1)

    case project_events(batch, project, account_id, check_job, loss?) do
      :ok ->
        {:ok, committed_seq} =
          OnceEvents.observe_acked_seq(project.id, batch.run_id, max(stored_seq, batch_last_seq))

        if committed_seq >= batch_last_seq do
          if loss? or Enum.any?(batch.events, &Projector.inventory_event?/1) do
            OnceEvents.notify_inventory_updated(project.id, batch.run_id)
          end

          ack(batch, project, :ACK_DISPOSITION_ACCEPTED, committed_seq)
        else
          # Nothing was stored, so there is no run row holding the mark.
          # Acking a sequence the database does not have would make the next
          # `GetRunAck` regress, which the client treats as fatal.
          ack(batch, project, :ACK_DISPOSITION_NEEDS_RESYNC, committed_seq)
        end

      {:error, _reason} ->
        # Nothing durable happened for the failing event, so the ack must
        # not move the high-water mark past it. `NEEDS_RESYNC` makes the
        # client reopen the stream and resend from where it last saw us,
        # and every projector write is idempotent, so the events in this
        # batch that did land simply replay.
        # Exactly what the database holds. `seq_from - 1` invents a mark that
        # was never persisted, which the next `GetRunAck` contradicts, and
        # `min/2` would regress below the stored mark when the client is
        # replaying an earlier batch. Resending from the stored mark is safe
        # because every projector write is idempotent.
        ack(batch, project, :ACK_DISPOSITION_NEEDS_RESYNC, stored_seq)
    end
  end

  defp event_loss?({%{seq: event_seq}, seq}) when event_seq != seq, do: true

  defp event_loss?({%{payload: {:run_completed, %RunCompleted{producer_dropped_events: dropped}}}, _seq}), do: dropped > 0

  defp event_loss?(_event), do: false

  defp ack(batch, project, disposition, acked_seq) do
    %BatchAck{
      run_id: batch.run_id,
      batch_id: batch.batch_id,
      disposition: AckDisposition.value(disposition),
      acked_seq: acked_seq,
      expected_next_seq: acked_seq + 1,
      observed_high_water_seq: acked_seq,
      retry_after_ms: 0,
      max_in_flight_batches: 0,
      finalization: finalization_state(batch.run_id, project.id),
      dashboard_url: dashboard_url(project, batch.run_id)
    }
  end

  defp project_events(batch, project, account_id, check_job, loss?) do
    case project_batch(batch, project.id, account_id, check_job, loss?) do
      :ok ->
        :ok

      {:error, error} ->
        Logger.error(
          "Once event projector failed: " <>
            inspect(error) <>
            " (run_id=" <> to_string(batch.run_id) <> ")"
        )

        {:error, error}
    end
  end

  # The projector reaches Ecto, which raises rather than returning a tagged
  # tuple. This is the transport boundary, so an unexpected crash is turned
  # into a retryable ack instead of taking the stream (and the run) down.
  # Events projected before the crash replay idempotently.
  defp project_batch(batch, project_id, account_id, check_job, loss?) do
    if loss?, do: DependencyInventory.mark_lost(project_id, batch.run_id)
    Projector.project_all(without_output(batch.events, check_job), project_id, batch.run_id, account_id)
    Targets.ingest(check_job, batch.events)
    Logs.ingest(check_job, batch.run_id, batch.events)
    # The run may have been created in this batch. Persist loss before acknowledging it.
    if loss?, do: DependencyInventory.mark_lost(project_id, batch.run_id)
    :ok
  rescue
    error -> {:error, error}
  end

  # Any user can open a public project's test cases, but only members read what
  # checks print (`Tuist.Checks.logs_readable?/2`), and a failure quotes it.
  defp without_output(events, nil), do: events

  defp without_output(events, _check_job) do
    Enum.map(events, fn
      %{payload: {:test_case_completed, completed}} = event ->
        %{event | payload: {:test_case_completed, %{completed | failure: nil}}}

      event ->
        event
    end)
  end

  # ---- GetRunAck -----------------------------------------------------

  def get_run_ack(req, stream) do
    project = require_project!(stream, :get_run_ack, :admission)

    acked_seq = OnceEvents.acked_seq(project.id, req.run_id)

    %RunEventAck{
      run_id: req.run_id,
      acked_seq: acked_seq,
      expected_next_seq: acked_seq + 1,
      observed_high_water_seq: acked_seq,
      finalization: finalization_state(req.run_id, project.id),
      dashboard_url: dashboard_url(project, req.run_id)
    }
  end

  # ---- Support ------------------------------------------------------

  defp finalization_state(run_id, project_id) do
    case OnceEvents.get_run(project_id, run_id) do
      %{finalization: "finalized"} ->
        RunFinalization.value(:RUN_FINALIZATION_FINALIZED)

      %{finalization: "finalizing"} ->
        RunFinalization.value(:RUN_FINALIZATION_FINALIZING)

      %{finalization: "finalization_pending"} ->
        RunFinalization.value(:RUN_FINALIZATION_FINALIZATION_PENDING)

      %{finalization: "lost"} ->
        RunFinalization.value(:RUN_FINALIZATION_LOST)

      %{} ->
        RunFinalization.value(:RUN_FINALIZATION_ACTIVE)

      nil ->
        RunFinalization.value(:RUN_FINALIZATION_ACTIVE)
    end
  end

  defp require_project!(stream, rpc, stage) do
    case resolve_project(stream, nil) do
      {:ok, project} -> project
      {:error, reason} -> refuse!(rpc, stage, reason)
    end
  end

  # A refusal is the caller's problem, not the server's, so the endpoint keeps it
  # out of error reporting (see `Tuist.OnceEvents.GRPCExceptionFilter`). The
  # counter keeps a spike of refusals, such as tokens expiring under long runs,
  # visible and alertable.
  defp refuse!(rpc, stage, reason) do
    {status, reason} =
      case reason do
        {:unavailable, message} -> {:unavailable, message}
        message -> {:unauthenticated, message}
      end

    :telemetry.execute(Telemetry.event_name_once_events_refused(), %{count: 1}, %{
      rpc: rpc,
      stage: stage,
      status: status
    })

    raise GRPC.RPCError, status: status, message: to_string(reason)
  end

  defp resolve_project(stream, hint_project_id) do
    case resolve_identity(stream, hint_project_id) do
      {:ok, project, _account_id, _freshness} -> {:ok, project}
      error -> error
    end
  end

  defp actor(%User{account: account, id: id}), do: {account && account.id, id}
  defp actor(%AuthenticatedAccount{account: account, issued_by: user}), do: {account && account.id, user && user.id}
  defp actor(_subject), do: nil

  defp resolve_identity(stream, hint_project_id) do
    headers =
      try do
        GRPC.Stream.get_headers(stream) || %{}
      rescue
        _ -> %{}
      end

    with token when is_binary(token) <- extract_bearer(headers),
         {:ok, snapshot} when not is_nil(snapshot) <- SubjectCache.fetch(token),
         # A token bound to one HTTP resource, such as the MCP endpoint, is no
         # credential here.
         true <- Authentication.resource_allowed?(snapshot.subject, nil) do
      subject = snapshot.subject

      case project_for(subject, present(hint_project_id) || present(header_value(headers, @project_header))) do
        {:ok, project} -> {:ok, project, actor(subject), snapshot}
        error -> error
      end
    else
      {:error, :unavailable} ->
        {:error, {:unavailable, "Authentication temporarily unavailable."}}

      _ ->
        {:error, "missing or invalid bearer"}
    end
  end

  defp project_for(%Project{} = project, hint) do
    handle = "#{project.account.name}/#{project.name}"

    cond do
      is_nil(hint) -> {:ok, project}
      to_string(project.id) == hint -> {:ok, project}
      String.downcase(handle) == String.downcase(hint) -> {:ok, project}
      true -> {:error, "project token does not match requested project"}
    end
  end

  defp project_for(_subject, nil), do: {:error, "no project named for the events"}

  # An unknown project runs the same permission check, against a placeholder, so
  # it does about the same work and takes about the same time as a project the
  # caller cannot access, and neither reveals whether a handle exists.
  defp project_for(subject, hint) do
    with {:ok, handle} <- parse_handle(hint),
         project = find_project(handle),
         :ok <- Authorization.authorize(:run_create, subject, project || missing_project()),
         %Project{} <- project do
      {:ok, project}
    else
      _ -> {:error, "no access to the requested project"}
    end
  end

  defp find_project(handle) do
    case Projects.get_project_by_slug(handle) do
      {:ok, project} -> project
      _ -> nil
    end
  end

  defp missing_project, do: %Project{id: -1, account_id: -1}

  # Handles reach the database, which rejects what it cannot store, so shape is
  # checked first: printable text without NUL, `account/project`, bounded length.
  defp parse_handle(hint) do
    with true <- byte_size(hint) <= @max_project_id_bytes,
         true <- String.printable?(hint) and not String.contains?(hint, <<0>>),
         [account, project] when account != "" and project != "" <- String.split(hint, "/") do
      {:ok, "#{account}/#{project}"}
    else
      _ -> :error
    end
  end

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_), do: nil

  defp header_value(map, name) when is_map(map) do
    Enum.find_value(map, fn {key, value} -> if String.downcase(to_string(key)) == name, do: value end)
  end

  defp extract_bearer(map) when is_map(map) do
    case header_value(map, "authorization") do
      "Bearer " <> token -> String.trim(token)
      "bearer " <> token -> String.trim(token)
      _ -> nil
    end
  end

  defp extract_bearer(_), do: nil

  defp derive_argv_hash_key(project) do
    salt = System.get_env("TUIST_ONCE_ARGV_HASH_SALT") || "once-events-argv-salt"

    key_bytes = :crypto.mac(:hmac, :sha256, salt, "argv:#{project.id}")
    key_id = "argv-v1-#{key_bytes |> Base.url_encode64(padding: false) |> binary_part(0, 16)}"

    %{
      key_id: key_id,
      key_bytes: binary_part(key_bytes, 0, 32),
      expires_at_epoch_ms: System.system_time(:millisecond) + @argv_hash_key_ttl_ms
    }
  end

  # The client prints this as the run's "See it live" link. It replaced the
  # templated `ServerCapabilities.live_url_template`, which the protocol
  # reserved so the server, not the client, owns the path shape.
  defp dashboard_url(%Project{} = project, run_id) do
    origin = Environment.app_url(route_type: :app)
    "#{origin}/#{project.account.name}/#{project.name}/once/runs/#{run_id}"
  end
end
