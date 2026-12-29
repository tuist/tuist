defmodule Tuist.JobClaims do
  @moduledoc """
  Enqueues at most one job per key in a time window, for jobs enqueued from
  request paths.

  Oban's `unique` option checks for a duplicate with `args @> ... LIMIT 1` on
  `oban_jobs`, served by the GIN index `oban_jobs_args_index`. That is a cost
  decision the planner can change: on 2026-12-16 it switched those checks to
  full scans of `oban_jobs`, and with about 15 checks a second the connection
  pool ran dry. A claim is one upsert on `job_claims`' primary key, which has
  no other plan.

  The claim and the job are written in one transaction, so a failed insert
  leaves no claim behind. The window starts when the job is enqueued and does
  not end when it completes, which differs from Oban's `states` option. A
  claim's row is reused once it expires, so the table holds one row per key
  ever used.
  """

  alias Tuist.Repo

  @doc """
  Inserts `changeset` unless a job with `key` was enqueued in the last
  `seconds`. Returns `{:ok, job}` or `{:ok, :duplicate}`.
  """
  def insert(%Ecto.Changeset{} = changeset, key, seconds) when is_binary(key) and is_integer(seconds) and seconds >= 0 do
    Repo.transaction(fn ->
      if claim?(key, seconds) do
        case Oban.insert(changeset) do
          {:ok, job} -> job
          {:error, reason} -> Repo.rollback(reason)
        end
      else
        :duplicate
      end
    end)
  end

  # ON CONFLICT takes a row lock on the existing claim, so of two concurrent
  # callers the second waits for the first to commit and then sees its
  # unexpired claim.
  defp claim?(key, seconds) do
    %{num_rows: rows} =
      Repo.query!(
        """
        INSERT INTO job_claims (key, expires_at)
        VALUES ($1, now() + make_interval(secs => $2))
        ON CONFLICT (key) DO UPDATE SET expires_at = EXCLUDED.expires_at
        WHERE job_claims.expires_at <= now()
        """,
        [key, seconds]
      )

    rows == 1
  end
end
