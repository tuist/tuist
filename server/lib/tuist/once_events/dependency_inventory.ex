defmodule Tuist.OnceEvents.DependencyInventory do
  @moduledoc "Durable Struo dependency projection and build-scoped inventory reads."

  import Ecto.Query

  alias Once.Events.V1.DependencyInventoryChunk
  alias Once.Events.V1.DependencyInventoryCompleted
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.Dependency
  alias Tuist.OnceEvents.DependencyReceipt
  alias Tuist.OnceEvents.DependencyScan
  alias Tuist.OnceEvents.DependencyScope
  alias Tuist.OnceEvents.Run
  alias Tuist.Repo

  @resolver_families ~w(cargo.v1 javascript.v1 gradle.v1 mix.v1 swiftpm.v1 go.v1 zig.v1 bazel.v1)
  @osv_ecosystems ~w(crates.io npm Maven Hex Go)
  @limit 50
  @max_event_bytes 512 * 1024

  def ingest(project_id, run_id, events) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        # Serialize inventory writers for this run, including reconnects on other replicas.
        run = Repo.one!(from r in Run, where: r.project_id == ^project_id and r.run_id == ^run_id, lock: "FOR UPDATE")
        Enum.each(events, &ingest_event(run, &1))
      end)
  end

  def mark_lost(project_id, run_id) do
    Repo.update_all(
      from(r in Run, where: r.project_id == ^project_id and r.run_id == ^run_id and not r.dependency_inventory_lost),
      set: [dependency_inventory_lost: true]
    )
  end

  defp ingest_event(run, %{seq: seq}) when seq < 1 or seq > 9_223_372_036_854_775_807,
    do: mark_lost(run.project_id, run.run_id)

  defp ingest_event(run, %{seq: seq, payload: {_, payload}} = event) do
    cond do
      seq <= run.acked_seq or Repo.get_by(DependencyReceipt, once_run_id: run.id, seq: seq) ->
        :ok

      not text?(payload.scope_id) or byte_size(Protobuf.encode(event)) > @max_event_bytes ->
        mark_lost(run.project_id, run.run_id)

      true ->
        project_event(run, seq, payload)
    end
  end

  defp project_event(run, seq, payload) do
    scope = scope_for(run, payload.scope_id)

    {valid?, chunk_index} =
      case payload do
        %DependencyInventoryChunk{chunk_index: index} -> {record_chunk(run, scope, payload), index}
        %DependencyInventoryCompleted{} -> {record_completion(scope, payload), nil}
      end

    if not scope.invalid and (not valid? or Protobuf.get_unknown_fields(payload) != []) do
      Repo.update!(Ecto.Changeset.change(scope, invalid: true))
    end

    Repo.insert!(%DependencyReceipt{
      once_run_id: run.id,
      seq: seq,
      scope_record_id: scope.id,
      chunk_index: chunk_index
    })
  end

  defp scope_for(run, scope_id) do
    Repo.get_by(DependencyScope, once_run_id: run.id, scope_id: scope_id) ||
      Repo.insert!(%DependencyScope{once_run_id: run.id, scope_id: scope_id})
  end

  defp record_chunk(run, scope, payload) do
    duplicate? =
      Repo.exists?(
        from r in DependencyReceipt, where: r.scope_record_id == ^scope.id and r.chunk_index == ^payload.chunk_index
      )

    if duplicate? do
      false
    else
      {valid?, rows} =
        Enum.reduce(payload.dependencies, {true, %{}}, fn dependency, {valid?, rows} ->
          case dependency_row(scope, dependency) do
            nil ->
              {false, rows}

            {row, valid_record?} ->
              first = Map.get(rows, row.id, row)
              {valid? and valid_record? and same_metadata?(first, row), Map.put_new(rows, row.id, row)}
          end
        end)

      existing =
        Repo.all(from d in Dependency, where: d.id in ^Map.keys(rows), select: map(d, [:id, :osv, :declared_license]))

      new_rows = rows |> Map.drop(Enum.map(existing, & &1.id)) |> Map.values()
      scans = schedule_scans(run, new_rows)

      new_rows
      |> Enum.map(&Map.put(&1, :scan_id, Map.get(scans, &1.osv)))
      |> Enum.chunk_every(1_000)
      |> Enum.each(&Repo.insert_all(Dependency, &1))

      valid? and Enum.all?(existing, &same_metadata?(&1, rows[&1.id]))
    end
  end

  defp same_metadata?(first, second), do: first.osv == second.osv and first.declared_license == second.declared_license

  defp dependency_row(scope, dependency) do
    %{namespace: namespace, name: name, version: version, revision: revision, osv: osv} = dependency
    source_id = dependency.source_id

    if byte_size(source_id) == 32 and text?(namespace) and text?(name) and text?(version, true) and
         text?(revision, true) do
      id = stable_id([scope.id, namespace, name, version, source_id, revision])
      coordinate = coordinate(osv)

      row =
        Map.merge(Map.take(dependency, [:namespace, :name, :version, :source_id, :revision]), %{
          id: id,
          scope_record_id: scope.id,
          osv: coordinate,
          declared_license: declared_license(dependency.declared_license)
        })

      {row, Protobuf.get_unknown_fields(dependency) == [] and (is_nil(osv) or not is_nil(coordinate))}
    end
  end

  defp schedule_scans(run, rows) do
    scans =
      rows
      |> Enum.map(& &1.osv)
      |> Enum.filter(&(&1 && &1["ecosystem"] in @osv_ecosystems))
      |> Map.new(&{&1, stable_id([run.id, &1])})

    now = DateTime.utc_now(:second)

    scans
    |> Enum.map(fn {coordinate, id} -> %{id: id, once_run_id: run.id, coordinate: coordinate, next_scan_at: now} end)
    |> Enum.chunk_every(1_000)
    |> Enum.each(&Repo.insert_all(DependencyScan, &1, on_conflict: :nothing, conflict_target: :id))

    scans
  end

  defp record_completion(scope, payload) do
    coverage =
      payload.coverage
      |> Enum.filter(
        &(text?(&1.resolver_family) and fingerprint?(&1.resolver_id) and Protobuf.get_unknown_fields(&1) == [])
      )
      |> Enum.map(&%{"resolver_id" => &1.resolver_id, "resolver_family" => &1.resolver_family})
      |> Enum.sort()

    valid_coverage? =
      coverage != [] and length(coverage) == length(payload.coverage) and
        Enum.uniq_by(coverage, & &1["resolver_id"]) == coverage and
        Enum.all?(coverage, &(&1["resolver_family"] in @resolver_families))

    completion = %{
      "chunk_count" => payload.chunk_count,
      "dependency_count" => payload.dependency_count,
      "complete" => payload.state in [:INVENTORY_STATE_COMPLETE, 1],
      "coverage" => coverage
    }

    if is_nil(scope.completion), do: Repo.update!(Ecto.Changeset.change(scope, completion: completion))
    valid_coverage? and (is_nil(scope.completion) or scope.completion == completion)
  end

  defp coordinate(%{ecosystem: ecosystem, name: name, version: version} = osv) do
    if text?(ecosystem) and text?(name) and text?(version) and Protobuf.get_unknown_fields(osv) == [],
      do: %{"ecosystem" => ecosystem, "name" => name, "version" => version}
  end

  defp coordinate(nil), do: nil

  defp declared_license(%{declaration: declaration, provenance: provenance} = license) do
    if license_text?(declaration) and license_text?(provenance) and Protobuf.get_unknown_fields(license) == [] do
      %{"declaration" => declaration, "provenance" => provenance}
    end
  end

  defp declared_license(nil), do: nil

  # text?/1 already rejects controls, leaving Unicode separators as the only whitespace.
  defp license_text?(value), do: text?(value) and Regex.match?(~r/[^\p{Z}]/u, value)

  defp fingerprint?(value), do: Regex.match?(~r/\A[0-9a-fA-F]{64}\z/, value)

  defp text?(value, allow_empty? \\ false) do
    (allow_empty? or value != "") and byte_size(value) <= 1_024 and String.valid?(value) and
      not Regex.match?(~r/\p{Cc}/u, value)
  end

  defp stable_id(key), do: OnceEvents.uuid_from_seed(:erlang.term_to_binary(key, [:deterministic]))

  def list_scopes(%Run{id: run_id}, page) do
    DependencyScope
    |> where([s], s.once_run_id == ^run_id)
    |> order_by([s], s.scope_id)
    |> page(page)
  end

  def get_scope(%Run{id: run_id}, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get_by(DependencyScope, id: id, once_run_id: run_id)
      :error -> nil
    end
  end

  def list_dependencies(%DependencyScope{id: id}, page) do
    Dependency
    |> where([d], d.scope_record_id == ^id)
    |> order_by([d], d.id)
    |> preload(:scan)
    |> page(page)
  end

  def summary(%Run{id: run_id}) do
    Repo.one(
      from d in Dependency,
        join: s in assoc(d, :scope),
        left_join: scan in assoc(d, :scan),
        where: s.once_run_id == ^run_id,
        select: %{
          total: count(),
          checked: filter(count(), d.update_kind in ~w(current major minor patch)),
          major: filter(count(), d.update_kind == "major"),
          minor: filter(count(), d.update_kind == "minor"),
          patch: filter(count(), d.update_kind == "patch"),
          affected: filter(count(), fragment("cardinality(?) > 0", scan.advisories)),
          scanned: filter(count(), scan.status == "succeeded")
        }
    )
  end

  def table(%Run{id: run_id}, opts) do
    query =
      from d in Dependency,
        join: s in assoc(d, :scope),
        left_join: scan in assoc(d, :scan),
        where: s.once_run_id == ^run_id

    query =
      case String.trim(opts[:search]) do
        "" ->
          query

        term ->
          pattern = search_pattern(term)

          where(
            query,
            [d, s],
            ilike(d.name, ^pattern) or ilike(d.namespace, ^pattern) or ilike(d.version, ^pattern) or
              ilike(s.scope_id, ^pattern) or ilike(fragment("?->>'declaration'", d.declared_license), ^pattern)
          )
      end

    query = Enum.reduce(opts[:filters], query, &filter_dependencies/2)
    pages = max(1, ceil(Repo.aggregate(query, :count) / @limit))
    page = min(opts[:page], pages)
    direction = if opts[:sort_order] == "desc", do: :desc_nulls_last, else: :asc_nulls_last
    order = [{direction, column(opts[:sort_by])}]

    rows =
      query
      |> order_by(^order)
      |> order_by([d, s], [d.name, s.scope_id, d.id])
      |> limit(@limit)
      |> offset(^((page - 1) * @limit))
      |> preload([d, s, scan], scope: s, scan: scan)
      |> Repo.all()

    %{dependencies: rows, page: page, total_pages: pages}
  end

  defp filter_dependencies(%{field: field, op: op, value: value}, query) do
    column = column(to_string(field))

    case op do
      :== -> where(query, ^dynamic(^column == ^value))
      :!= -> where(query, ^dynamic(^column != ^value))
      :=~ -> where(query, ^dynamic(ilike(^column, ^search_pattern(value))))
      :not_ilike -> where(query, ^dynamic(not ilike(^column, ^search_pattern(value))))
    end
  end

  defp search_pattern(term), do: "%" <> String.replace(term, ["\\", "%", "_"], &("\\" <> &1)) <> "%"

  defp column("scope"), do: dynamic([_, s], s.scope_id)
  defp column("namespace"), do: dynamic([d], d.namespace)
  defp column("version"), do: dynamic([d], d.version)
  defp column("license"), do: dynamic([d], fragment("?->>'declaration'", d.declared_license))
  defp column("scanned_at"), do: dynamic([_, _, scan], scan.scanned_at)

  defp column("freshness") do
    dynamic(
      [d],
      fragment(
        "CASE WHEN ? IN ('major','minor','patch') THEN 'outdated' WHEN ? = 'current' THEN 'current' ELSE 'unknown' END",
        d.update_kind,
        d.update_kind
      )
    )
  end

  defp column("vulnerabilities") do
    dynamic(
      [d, _, scan],
      fragment(
        "CASE WHEN cardinality(?) > 0 THEN 'known' WHEN ? IS NULL THEN 'unmapped' ELSE coalesce(?, 'unsupported') END",
        scan.advisories,
        d.osv,
        scan.status
      )
    )
  end

  defp column(_), do: dynamic([d], fragment("lower(?)", d.name))

  defp page(query, page) do
    {rows, rest} = query |> limit(^(@limit + 1)) |> offset(^((page - 1) * @limit)) |> Repo.all() |> Enum.split(@limit)
    {rows, rest != []}
  end

  def coverage(%Run{id: run_id}, %DependencyScope{id: scope_id, once_run_id: run_id}) do
    run_id |> coverage_query() |> where([s], s.id == ^scope_id) |> Repo.one!() |> coverage_result()
  end

  def coverage(%Run{id: run_id}) do
    scopes = Repo.all(coverage_query(run_id))

    if scopes != [] do
      results = Enum.map(scopes, &coverage_result/1)

      %{
        scopes: Enum.sort(Enum.map(scopes, & &1.scope_id)),
        complete?: Enum.all?(results, & &1.complete?),
        coverage: results |> Enum.flat_map(& &1.coverage) |> Enum.uniq_by(& &1["resolver_family"]),
        dependencies: Enum.sum_by(results, & &1.dependencies),
        unscanned: Enum.sum_by(results, & &1.unscanned)
      }
    end
  end

  def status(%Run{id: run_id}) do
    case Repo.all(coverage_query(run_id)) do
      [] -> "not_reported"
      scopes -> if Enum.all?(scopes, &coverage_result(&1).complete?), do: "complete", else: "partial"
    end
  end

  defp coverage_query(run_id) do
    # Evaluate the declaration, chunk set, distinct identity count and loss at one database snapshot.
    from(s in DependencyScope,
      join: r in Run,
      on: r.id == s.once_run_id,
      left_join: e in DependencyReceipt,
      on: e.scope_record_id == s.id,
      where: r.id == ^run_id,
      group_by: [s.id, r.id],
      select: %{
        scope_id: s.scope_id,
        completion: s.completion,
        usable:
          not s.invalid and not r.dependency_inventory_lost and r.finalization == "finalized" and
            max(e.seq) <= r.acked_seq,
        chunks: count(e.chunk_index),
        first: min(e.chunk_index),
        last: max(e.chunk_index),
        dependencies: fragment("(SELECT count(*) FROM once_dependencies WHERE scope_record_id = ?)", s.id),
        unscanned:
          fragment(
            """
            (SELECT count(*) FROM once_dependencies d LEFT JOIN once_dependency_scans scan ON scan.id = d.scan_id
            WHERE d.scope_record_id = ? AND scan.status IS DISTINCT FROM 'succeeded')
            """,
            s.id
          )
      }
    )
  end

  defp coverage_result(result) do
    completion = result.completion || %{}
    count = completion["chunk_count"]

    complete? =
      result.usable == true and completion["complete"] == true and
        completion["dependency_count"] == result.dependencies and result.chunks == count and
        (count == 0 or (result.first == 0 and result.last == count - 1))

    %{
      complete?: complete?,
      coverage: completion["coverage"] || [],
      dependencies: result.dependencies,
      unscanned: result.unscanned
    }
  end
end
