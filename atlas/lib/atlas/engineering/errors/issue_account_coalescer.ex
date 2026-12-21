defmodule Atlas.Engineering.Errors.IssueAccountCoalescer do
  @moduledoc """
  Folds account impacts in the issue coalescer's window. Only the issue
  coalescer flushes these rows, after their parent issues have been saved.
  """

  import Ecto.Query

  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.Engineering.Errors.IssueAccount
  alias Atlas.Repo

  require Logger

  def observe(accounts, _issue_id, nil, _ts), do: accounts

  def observe(accounts, issue_id, account_id, ts) do
    key = {issue_id, account_id}
    initial = %{event_count: 1, first_seen: ts, last_seen: ts}

    Map.update(accounts, key, initial, fn entry ->
      %{
        event_count: entry.event_count + 1,
        first_seen: if(DateTime.before?(ts, entry.first_seen), do: ts, else: entry.first_seen),
        last_seen: if(DateTime.after?(ts, entry.last_seen), do: ts, else: entry.last_seen)
      }
    end)
  end

  def flush(accounts, _now) when map_size(accounts) == 0, do: :ok

  def flush(accounts, now) do
    rows =
      for {{issue_id, account_id}, entry} <- accounts do
        Map.merge(entry, %{
          id: Ecto.UUID.generate(),
          issue_id: issue_id,
          account_id: account_id,
          inserted_at: now,
          updated_at: now
        })
      end

    Repo.insert_all(IssueAccount, rows, on_conflict: on_conflict_query(), conflict_target: [:issue_id, :account_id])
  rescue
    error ->
      count = Enum.sum_by(accounts, fn {_, entry} -> entry.event_count end)
      DropAlerter.report_counter_failure(:issue_account_failure, count)
      Logger.warning("issue_account_coalescer: dropped #{count} account bumps: #{inspect(error.__struct__)}")
  end

  defp on_conflict_query do
    from existing in IssueAccount,
      update: [
        set: [
          event_count: fragment("? + EXCLUDED.event_count", existing.event_count),
          first_seen: fragment("LEAST(?, EXCLUDED.first_seen)", existing.first_seen),
          last_seen: fragment("GREATEST(?, EXCLUDED.last_seen)", existing.last_seen),
          updated_at: fragment("CURRENT_TIMESTAMP")
        ]
      ]
  end
end
