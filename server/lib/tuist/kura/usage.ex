defmodule Tuist.Kura.Usage do
  @moduledoc """
  Persists and queries Kura node usage rollups.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.KeyValueStore.LoadLimiter
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Server
  alias Tuist.Kura.StorageTelemetry
  alias Tuist.Kura.UsageEvent
  alias Tuist.Projects
  alias Tuist.Repo

  @max_events_per_batch 5_000
  @batch_timeout 3_000
  @admission __MODULE__.Admission

  # One insert per replica bounds ClickHouse work. Two short waiting slots
  # absorb batches that merely overlap; a held slot still sheds within a second.
  def child_spec(opts) do
    [
      name: @admission,
      max_concurrency: 1,
      max_pending_loads: 3,
      queue_timeout: 1_000,
      load_timeout: @batch_timeout,
      on_error: &report_error/1
    ]
    |> Keyword.merge(opts)
    |> LoadLimiter.child_spec()
  end

  defp report_error({:exception, exception, stacktrace}), do: Sentry.capture_exception(exception, stacktrace: stacktrace)
  defp report_error(_reason), do: :ok

  @doc """
  Admits one complete HTTP batch per replica at a time, without coalescing.
  Overlapping batches wait briefly within the same deadline. Only completed
  inserts acknowledge the node's durable outbox. A soft timeout retains
  admission until the worker exits; it does not cancel remote writes.
  """
  def ingest_batch(events, evictions, snapshots, account, opts \\ []) do
    arrays = [events, evictions, snapshots]

    cond do
      Enum.any?(arrays, &(length(&1) > @max_events_per_batch)) ->
        {:error, :too_many_events}

      not Enum.all?(arrays, &Enum.all?(&1, fn event -> is_map(event) end)) ->
        {:error, :invalid_payload}

      true ->
        deadline = System.monotonic_time(:millisecond) + @batch_timeout

        # Ch can replay disconnected inserts inside DBConnection independently
        # of our retry helper. Kura owns retries, including ambiguous commits.
        insert_opts = [
          retry: false,
          checkout_retries: 0,
          queue: false,
          deadline: deadline,
          settings: [async_insert: 0]
        ]

        evictions = if account, do: [], else: evictions
        snapshots = if account, do: [], else: snapshots

        loader = fn ->
          with {:ok, count} <- create_events(events, account, insert_opts),
               {:ok, _} <- StorageTelemetry.create_eviction_events(evictions, insert_opts),
               {:ok, _} <- StorageTelemetry.create_storage_snapshots(snapshots, insert_opts) do
            {:ok, count}
          end
        end

        case LoadLimiter.run(Keyword.get(opts, :limiter, @admission), make_ref(), loader, @batch_timeout) do
          {:ok, result} -> result
          {:error, _} = error -> error
        end
    end
  end

  @doc """
  Persists usage rollups from managed nodes. Each is attributed to the account
  named by `tenant_id` and to that account's project named by `namespace_id`,
  whatever the casing of either handle. Anything that does not resolve lands on 0
  and is treated as unattributable traffic.
  """
  def create_events(events), do: create_events(events, nil, [])

  @doc """
  Persists usage rollups from a self-hosted node, attributed to the `account` its
  credential authenticated as. Origins are dropped: placement reads them as
  evidence about hosted regions, which a self-hosted node does not speak for.
  """
  def create_events(events, %Account{} = account), do: create_events(events, account, [])

  def create_events(events, nil, opts) when is_list(events) and length(events) <= @max_events_per_batch do
    account_ids_by_handle = events |> Enum.map(& &1["tenant_id"]) |> Identity.account_ids()
    result = insert_events(events, &Map.get(account_ids_by_handle, &1["tenant_id"], 0), true, opts)
    record_managed_demand(events, account_ids_by_handle)
    result
  end

  # The table keeps one row per event id across every account, and readers take
  # the newest. A node's ids carry no secret, so a self-hosted node could reuse
  # another tenant's (or its own account's managed nodes') ids and replace their
  # rows. Its ids are kept in a namespace of their own, per credential account,
  # a missing id included.
  def create_events(events, %Account{id: account_id}, opts)
      when is_list(events) and length(events) <= @max_events_per_batch do
    events
    |> Enum.map(&Map.put(&1, "event_id", "self-hosted:#{account_id}:#{&1["event_id"]}"))
    |> insert_events(fn _event -> account_id end, false, opts)
  end

  def create_events(events, _account, _opts) when is_list(events), do: {:error, :too_many_events}

  @doc """
  Binds a managed pod's event ids to the account its tenant-bound credential
  authenticated as, before the batch goes through trusted managed ingestion.

  Usage, eviction and snapshot tables each keep one row per event id across
  every account, so a pod reusing another tenant's ids would replace that
  tenant's rows. An id the pod provably owns is kept byte for byte, so a batch
  redelivered across a deploy still dedupes against what an earlier server
  stored: a usage id whose tenant field (`<node>:<window>:<tenant>:…`) is one of
  the account's handles, and an eviction or snapshot id (`evict:<node>:…`,
  `snapshot:<node>:…`) whose node is a pod of one of the account's own
  instances (`<instance>-<n>.<instance>-headless.…`, the instance being a
  `kura_servers.provisioner_node_ref`). Any other id is moved into a namespace
  of the account's own, `managed:<account_id>:<id>`, where it can only replace
  rows the same account wrote that way. `handles` are the account's
  `Identity.handles/1`.

  An instance name another account also holds is not trusted, so ids from
  its pods are namespaced. `Tuist.Kura` refuses new servers whose name another
  account holds, which keeps such shared names to rows that predate the rule.
  """
  def bind_managed_event_ids(%Account{} = account, handles, {events, evictions, snapshots}) do
    handles = MapSet.new(handles)
    namespaced = &"managed:#{account.id}:#{&1}"

    headless =
      if evictions == [] and snapshots == [] do
        MapSet.new()
      else
        from(s in Server,
          as: :server,
          where: s.account_id == ^account.id and not is_nil(s.provisioner_node_ref),
          where:
            not exists(
              from(o in Server,
                where: o.provisioner_node_ref == parent_as(:server).provisioner_node_ref,
                where: o.account_id != ^account.id,
                select: 1
              )
            ),
          select: s.provisioner_node_ref
        )
        |> Repo.all()
        |> MapSet.new(&"#{&1}-headless")
      end

    bind = fn items, owned? ->
      Enum.map(items, fn item ->
        id = item["event_id"]
        if is_binary(id) and owned?.(id), do: item, else: Map.put(item, "event_id", namespaced.(id))
      end)
    end

    {bind.(events, &usage_id_owned?(&1, handles)), bind.(evictions, &node_id_owned?(&1, "evict", headless)),
     bind.(snapshots, &node_id_owned?(&1, "snapshot", headless))}
  end

  defp usage_id_owned?(id, handles) do
    case String.split(id, ":") do
      [node, _window, tenant | _rest] when node not in ["self-hosted", "managed"] ->
        MapSet.member?(handles, String.downcase(tenant))

      _other ->
        false
    end
  end

  defp node_id_owned?(id, kind, headless) do
    with [^kind, node, _rest] <- String.split(id, ":", parts: 3),
         [pod, service | _domain] <- String.split(node, "."),
         true <- MapSet.member?(headless, service),
         prefix = String.replace_suffix(service, "-headless", "-"),
         true <- String.starts_with?(pod, prefix) do
      String.match?(String.replace_prefix(pod, prefix, ""), ~r/\A\d+\z/)
    else
      _ -> false
    end
  end

  # Only trusted managed-node traffic refreshes hosted capacity. Replayed old
  # rollups, replication, storage snapshots and self-hosted reports do not.
  # This is the traffic clock's main source: bytes a client actually moved.
  defp record_managed_demand(events, account_ids) do
    now = System.system_time(:second)

    events
    |> Enum.filter(fn event ->
      started = event["window_start_unix_seconds"]
      count = event["request_count"]

      event["traffic_plane"] == "public" and is_integer(count) and count > 0 and
        is_integer(started) and started >= now - 300 and started <= now + 30
    end)
    |> Enum.map(&Map.get(account_ids, &1["tenant_id"]))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.each(&Demand.record(&1, nil, traffic: true))
  end

  defp insert_events(events, account_id_for, trust_origin?, opts) do
    attributed = Enum.map(events, &{&1, account_id_for.(&1)})

    project_ids =
      attributed
      |> Enum.flat_map(fn
        {%{"namespace_id" => namespace}, account_id} when account_id != 0 and is_binary(namespace) ->
          [{account_id, namespace}]

        _unattributed ->
          []
      end)
      |> Projects.project_ids_by_account_and_handle()

    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    rows =
      Enum.map(attributed, fn {event, account_id} ->
        event = if trust_origin?, do: event, else: Map.delete(event, "origin")
        build_row(event, account_id, project_ids, now)
      end)

    if rows != [] do
      IngestRepo.insert_all(UsageEvent, rows, opts)
    end

    {:ok, length(rows)}
  end

  defp build_row(event, account_id, project_ids, now) do
    %{
      event_id: event["event_id"],
      account_id: account_id,
      project_id: Map.get(project_ids, {account_id, event["namespace_id"]}, 0),
      node_id: event["node_id"],
      region: event["region"],
      traffic_plane: event["traffic_plane"],
      direction: event["direction"],
      operation: event["operation"],
      protocol: event["protocol"],
      artifact_kind: event["artifact_kind"],
      bytes: event["bytes"],
      request_count: event["request_count"],
      origin: origin(event["origin"]),
      window_start: unix_seconds_to_naive_datetime(event["window_start_unix_seconds"]),
      window_seconds: event["window_seconds"],
      inserted_at: now
    }
  end

  # A label a node read off a credential the control plane signed, checked for
  # shape here as well so nothing else reaches a column placement groups on.
  defp origin(origin) when is_binary(origin) do
    if origin =~ ~r/\A[A-Z]{2}(-[A-Z0-9]{1,3})?\z/, do: origin, else: ""
  end

  defp origin(_origin), do: ""

  defp unix_seconds_to_naive_datetime(seconds) when is_integer(seconds) do
    seconds
    |> DateTime.from_unix!()
    |> DateTime.to_naive()
    |> NaiveDateTime.truncate(:second)
  end

  @doc """
  Total deduped request count per account over the trailing `days`
  window, for every account in `account_ids`. Used by
  `Tuist.Kura.Rollouts` to order accounts into waves by recent usage
  ascending; accounts with no usage are absent from the result and read
  as zero.
  """
  def recent_request_counts_by_account(account_ids, days \\ 7)

  def recent_request_counts_by_account([], _days), do: %{}

  def recent_request_counts_by_account(account_ids, days) when is_list(account_ids) do
    cutoff =
      NaiveDateTime.utc_now()
      |> NaiveDateTime.add(-days * 86_400, :second)
      |> NaiveDateTime.truncate(:second)

    deduped =
      from(e in UsageEvent,
        where: e.account_id in ^account_ids and e.window_start >= ^cutoff,
        group_by: [e.account_id, e.event_id],
        select: %{
          account_id: e.account_id,
          request_count: fragment("argMax(?, ?)", e.request_count, e.inserted_at)
        }
      )

    from(e in subquery(deduped),
      group_by: e.account_id,
      select: {e.account_id, fragment("sum(?)", e.request_count)}
    )
    |> ClickHouseRepo.all()
    |> Map.new(fn {account_id, count} -> {account_id, zeroed(count)} end)
  end

  defp zeroed(nil), do: 0
  defp zeroed(%Decimal{} = d), do: Decimal.to_integer(d)
  defp zeroed(n) when is_integer(n), do: n
  defp zeroed(n) when is_float(n), do: trunc(n)
end
