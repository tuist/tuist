defmodule Tuist.OnceEvents.Details do
  @moduledoc "Stores Struo run details in ClickHouse and confirms roll-ups before acknowledging batches."
  import Ecto.Query

  alias Tuist.ClickHouse.Inserts
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.OnceEvents.Action
  alias Tuist.OnceEvents.CacheEvent
  alias Tuist.OnceEvents.Run
  alias Tuist.OnceEvents.SystemSample
  alias Tuist.Repo

  def query(schema, run) do
    from d in schema, hints: ["FINAL"], where: d.project_id == ^run.project_id and d.once_run_id == ^run.id
  end

  def cutoff, do: DateTime.add(DateTime.utc_now(), -90, :day)

  # Commit ownership before the first insert. Even if its confirmation times
  # out, an old server must not accept the retry into PostgreSQL.
  defp claim_run(%Run{legacy_detail_totals: nil, id: id}) do
    {:ok, totals} =
      Repo.transaction(fn ->
        run = Repo.one!(from r in Run, where: r.id == ^id, lock: "FOR UPDATE")

        if is_nil(run.legacy_detail_totals) do
          fields = Keyword.keys(aggregates(Action) ++ aggregates(CacheEvent))

          baseline =
            for field <- fields,
                value = Map.fetch!(run, field),
                is_integer(value),
                value != 0,
                into: %{},
                do: {Atom.to_string(field), value}

          Repo.update_all(from(r in Run, where: r.id == ^id), set: [legacy_detail_totals: baseline])
          baseline
        else
          run.legacy_detail_totals
        end
      end)

    totals
  end

  defp claim_run(run), do: run.legacy_detail_totals

  # A crash after the ClickHouse insert but before the PostgreSQL commit
  # replays the same IDs. Replace totals from FINAL rather than incrementing
  # them: neither a replay nor a failed commit can double-count a batch.
  def write!(%Run{} = run, schema, rows) do
    baseline = claim_run(run)

    {:ok, _} =
      Repo.transaction(
        fn ->
          Repo.one!(from r in Run, where: r.id == ^run.id, select: r.id, lock: "FOR UPDATE")

          # ReplacingMergeTree keeps the largest version. Invert the database
          # clock after locking so the first observation wins across hosts.
          %{rows: [[version]]} =
            Repo.query!("SELECT 9223372036854775807 - (extract(epoch FROM clock_timestamp()) * 1000000)::bigint")

          totals =
            rows
            |> Enum.uniq_by(& &1.id)
            |> Enum.chunk_every(2_000)
            |> Enum.reduce([], fn chunk, _ ->
              insert(schema, chunk, run.inserted_at, version)
              confirm!(schema, run, Enum.map(chunk, & &1.id), 4)
            end)
            |> Enum.map(fn
              {:action_failure_category, _} = category -> category
              {field, value} -> {field, value + Map.get(baseline, Atom.to_string(field), 0)}
            end)

          Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [heartbeat_at: DateTime.utc_now()] ++ totals)
        end,
        timeout: 60_000
      )
  end

  defp confirm!(schema, run, ids, retries) do
    aggregates = aggregates(schema)

    sql = """
    SELECT countIf(id IN {ids:Array(UUID)}) AS received,
           groupBitXor(cityHash64(id, version)) AS fingerprint#{Enum.map_join(aggregates, fn {_, expr} -> ", " <> expr end)}
    FROM #{Inserts.database()}.#{schema.__schema__(:source)} FINAL
    WHERE project_id = {project:Int64} AND once_run_id = {run:UUID}
    """

    params = %{project: run.project_id, run: run.id, ids: ids}
    %{rows: rows} = ClickHouseRepo.query!(Inserts.on_every_replica(sql), params)
    expected = length(ids)
    replicas = max(1, Inserts.replicas())

    case rows |> Enum.map(&tl/1) |> Enum.uniq() do
      [[^expected, _fingerprint | values]] when length(rows) == replicas ->
        Enum.zip(Keyword.keys(aggregates), values)

      _ when retries > 0 ->
        Process.sleep(25)
        confirm!(schema, run, ids, retries - 1)

      _ ->
        Repo.rollback(:replication_pending)
    end
  end

  defp aggregates(Action) do
    [
      total_actions: "countIf(capability != '_phase')",
      cached_actions: "countIf(capability != '_phase' AND was_cached)",
      executed_actions: "countIf(capability != '_phase' AND NOT was_cached)",
      failed_actions: "countIf(capability != '_phase' AND result = 'failed')",
      cached_action_ms_total: "sumIf(duration_ms, capability != '_phase' AND was_cached)",
      executed_action_ms_total: "sumIf(duration_ms, capability != '_phase' AND NOT was_cached)",
      action_failure_category: """
      multiIf(countIf(result = 'infrastructure_error') > 0, 'infrastructure_tooling',
              countIf(result = 'failed' AND capability IN ('compile','link','test','lint','check')) > 0,
              'verification', NULL)
      """
    ]
  end

  defp aggregates(CacheEvent) do
    [
      cache_event_count: "count()",
      cache_bytes_downloaded: "sumIf(bytes_transferred, kind = 'download')",
      cache_bytes_uploaded: "sumIf(bytes_transferred, kind = 'upload')",
      cache_bytes_saved: "sumIf(content_size_bytes, kind = 'reused')",
      cache_action_read_count: "countIf(kind = 'download')",
      cache_action_write_count: "countIf(kind = 'upload')",
      cache_action_read_ms_total: "sumIf(duration_ms, kind = 'download')",
      cache_action_write_ms_total: "sumIf(duration_ms, kind = 'upload')"
    ]
  end

  defp aggregates(SystemSample), do: []

  defp insert(schema, chunk, retention_at, version) do
    table = schema.__schema__(:source)
    fields = schema.__schema__(:fields)
    types = Map.new(fields, fn field -> {field, column_type(field, schema.__schema__(:type, field))} end)
    types = if schema == CacheEvent, do: Map.put(types, :target_execution_id, {:nullable, :string}), else: types
    types = Map.merge(types, %{retention_at: {:datetime64, 6}, version: :u64})

    rows =
      Enum.map(chunk, fn row ->
        row
        |> Map.take(fields)
        |> Map.update!(:id, &Ecto.UUID.dump!/1)
        |> Map.update!(:once_run_id, &Ecto.UUID.dump!/1)
        |> Map.merge(%{retention_at: retention_at, version: version})
      end)

    # Wait for replication inside the insert. Polling immediately after a local
    # write can exhaust the confirmation retries before the other replica fetches
    # the part, and each client replay then creates another part to replicate.
    settings =
      case Inserts.replicas() do
        n when n > 1 -> [async_insert: 0, insert_quorum: n, insert_quorum_timeout: 5_000]
        _ -> [async_insert: 0]
      end

    IngestRepo.insert_all(table, rows, types: types, settings: settings)
  end

  defp column_type(field, _) when field in [:result, :kind, :capability], do: {:low_cardinality, :string}
  defp column_type(:started_at, _), do: {:nullable, {:datetime64, 6}}

  defp column_type(field, :string)
       when field in [:identifier, :display_name, :cache_decision_id, :tier, :category, :content_hash, :outcome],
       do: {:nullable, :string}

  defp column_type(_, Ecto.UUID), do: :uuid
  defp column_type(_, :utc_datetime_usec), do: {:datetime64, 6}
  defp column_type(_, :integer), do: :i64
  defp column_type(_, :float), do: :f64
  defp column_type(_, type), do: type
end
