defmodule Tuist.Tests.Coverage.Receipts do
  @moduledoc """
  What each writer stored in ClickHouse for a commit's fold, recorded in
  PostgreSQL (`coverage_receipts`, `Tuist.Tests.CoverageReceipt`): one row
  per writer, so a fold finds every input of its commit in one indexed read.

  A shard's report opens its row before it writes anything a fold could find
  (`open_report/3`), adds each table's rows as they are written (`put/4`)
  and closes it once done (`close/1`). A test report accepted to be written
  by a job holds the commit the same way (`open_accepted/4`, `close_accepted/3`),
  and a command event records its targets in one go (`event/4`). A row that
  is open is still being written; a closed one is an input once every replica
  holds every table's rows, which the gate (`Tuist.Tests.Coverage.RunInputs`)
  counts and marks with `replicated_at`.

  Recording is best effort: a failure costs the fold its wait, never the run
  its data, as with `Tuist.ClickHouse.Inserts`, which these rows replace.
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Tests.CoverageReceipt

  require Logger

  @retention_hours 24

  @doc """
  Opens the receipt of a shard's report of `test` for its commit, before the
  report writes anything a fold reads. Returns the handle `put/4` and
  `close/1` take.
  """
  def open_report(test, shard_index, sha) do
    shard = shard_index || 0

    handle = %{
      project_id: test.project_id,
      key: "#{test.id}/#{shard}",
      kind: "report",
      test_run_id: test.id,
      shard_index: shard,
      git_commit_sha: sha
    }

    if upsert(handle, %{}, written: false) == :ok, do: handle
  end

  @doc """
  Opens the receipt of a test report accepted to be written later, under its
  id, for its commit's fold to wait for the job that writes it.
  """
  def open_accepted(project_id, test_run_id, report_id, sha) do
    handle = %{
      project_id: project_id,
      key: to_string(report_id),
      kind: "accepted",
      test_run_id: test_run_id,
      shard_index: nil,
      git_commit_sha: sha
    }

    if upsert(handle, %{}, written: false) == :ok, do: handle
  end

  @doc "Closes an accepted report's receipt: the job wrote the run, whose own report receipt took over."
  def close_accepted(_project_id, _report_id, nil), do: :ok

  def close_accepted(project_id, report_id, sha) do
    close(%{project_id: project_id, key: to_string(report_id), git_commit_sha: sha})
  end

  @doc """
  Records the rows of `table` the handle's writer wrote: `rows` of them, all
  with `inserted_at` at or after `at`.
  """
  def put(handle, table, at, rows, opts \\ [])

  def put(nil, _table, _at, _rows, _opts), do: :ok

  # `closes_with:` closes the receipt once it holds every table named: a
  # report is written once its run's row and its test case runs are.
  def put(handle, table, at, rows, opts) do
    receipt = %{table => %{"at" => micro(at), "rows" => rows}}
    closes_with = Keyword.get(opts, :closes_with, [])

    attempt(handle, fn ->
      Repo.update_all(
        from(r in CoverageReceipt,
          where: r.project_id == ^handle.project_id and r.key == ^handle.key,
          update: [
            set: [
              receipts: fragment("? || ?::jsonb", r.receipts, ^receipt),
              replicated_at: nil,
              written_at:
                fragment(
                  "CASE WHEN ?::text[] <> '{}' AND (? || ?::jsonb) \\?& ?::text[] THEN coalesce(?, now()) ELSE ? END",
                  ^closes_with,
                  r.receipts,
                  ^receipt,
                  ^closes_with,
                  r.written_at,
                  r.written_at
                )
            ]
          ]
        ),
        []
      )
    end)
  end

  @doc "Records the shard totals a report's gate publishes (`Tuist.Tests.Coverage.Workers.TotalsWorker`)."
  def put_totals(nil, _totals), do: :ok

  def put_totals(handle, totals) do
    attempt(handle, fn ->
      Repo.update_all(
        from(r in CoverageReceipt, where: r.project_id == ^handle.project_id and r.key == ^handle.key),
        set: [totals: totals]
      )
    end)
  end

  @doc "Closes the handle's receipt: its writer wrote everything it records."
  def close(nil), do: :ok

  def close(handle) do
    attempt(handle, fn ->
      Repo.update_all(
        from(r in CoverageReceipt, where: r.project_id == ^handle.project_id and r.key == ^handle.key),
        set: [written_at: DateTime.utc_now()]
      )
    end)
  end

  @doc """
  Records a command event's row and the targets its graph stored, closed:
  under the commit when the fold derives something from them (`sha`), or
  under no commit (`""`) until a report of the run takes them in
  (`attach_events/3`).
  """
  def event(event, %{targets: targets, inserted_at: inserted_at}, run_id, sha) do
    handle = %{
      project_id: event.project_id,
      key: to_string(event.id),
      kind: "event",
      test_run_id: run_id,
      shard_index: nil,
      git_commit_sha: sha || ""
    }

    receipts = %{
      "command_events" => %{"at" => micro(event.created_at), "rows" => 1},
      "xcode_targets" => %{"at" => micro(inserted_at), "rows" => targets}
    }

    upsert(handle, receipts, written: true)
  end

  @doc "Puts the run's command events recorded under no commit under `sha`."
  def attach_events(project_id, run_id, sha) do
    attempt(%{key: run_id}, fn ->
      Repo.update_all(
        from(r in CoverageReceipt,
          where: r.project_id == ^project_id and r.test_run_id == ^run_id and r.kind == "event" and r.git_commit_sha == ""
        ),
        set: [git_commit_sha: sha]
      )
    end)
  end

  @doc "Whether a report of the run opened a receipt under `sha`."
  def report_opened?(project_id, sha, run_id) do
    Repo.exists?(
      from(r in CoverageReceipt,
        where:
          r.project_id == ^project_id and r.git_commit_sha == ^sha and r.test_run_id == ^run_id and r.kind == "report"
      )
    )
  end

  @doc "The commit's receipts no gate has seen on every replica yet."
  def pending(project_id, sha) do
    Repo.all(
      from(r in CoverageReceipt,
        where: r.project_id == ^project_id and r.git_commit_sha == ^sha and is_nil(r.replicated_at)
      )
    )
  end

  @doc "Whether a receipt of the commit not seen on every replica was opened at or after `since`."
  def opened_since?(project_id, sha, since) do
    Repo.exists?(
      from(r in CoverageReceipt,
        where:
          r.project_id == ^project_id and r.git_commit_sha == ^sha and is_nil(r.replicated_at) and
            r.inserted_at >= ^since
      )
    )
  end

  @doc """
  Marks the receipts replicated, each as of the receipts it was counted with:
  a table recorded since then keeps it pending.
  """
  def mark_replicated(receipts) do
    now = DateTime.utc_now()

    for %CoverageReceipt{} = receipt <- receipts do
      Repo.update_all(
        from(r in CoverageReceipt,
          where:
            r.project_id == ^receipt.project_id and r.key == ^receipt.key and r.receipts == ^receipt.receipts and
              not is_nil(r.written_at)
        ),
        set: [replicated_at: now]
      )
    end

    :ok
  end

  @doc "Drops the receipts no fold waits for any more, daily."
  def prune do
    cutoff = DateTime.add(DateTime.utc_now(), -@retention_hours, :hour)
    {count, _} = Repo.delete_all(from(r in CoverageReceipt, where: r.inserted_at < ^cutoff))
    count
  end

  # A retried writer reopens its receipt: what it records replaces the
  # earlier attempt's, which a retry's rows supersede.
  defp upsert(handle, receipts, written: written?) do
    now = DateTime.utc_now()

    row =
      Map.merge(handle, %{
        receipts: receipts,
        totals: nil,
        written_at: if(written?, do: now),
        replicated_at: nil,
        inserted_at: now
      })

    attempt(handle, fn ->
      Repo.insert_all(CoverageReceipt, [row],
        on_conflict:
          {:replace, [:kind, :test_run_id, :shard_index, :git_commit_sha] ++ Map.keys(Map.drop(row, Map.keys(handle)))},
        conflict_target: [:project_id, :key]
      )
    end)
  end

  defp attempt(handle, fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.warning("Recording the coverage receipt #{handle.key} failed: #{Exception.message(error)}")
      :error
  end

  defp micro(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> micro()
  defp micro(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
end
