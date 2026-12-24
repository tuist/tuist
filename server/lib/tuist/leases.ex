defmodule Tuist.Leases do
  @moduledoc """
  Short-lived claims on a key, shared by every node through PostgreSQL's
  `leases` table, for work that must not overlap but runs too long to sit
  inside a transaction (ClickHouse reads and writes, object storage).

  Taking a lease is one statement that commits at once: it inserts the key,
  or takes over a row whose `expires_at` passed. No transaction, lock or
  connection is held while the holder works, so a holder that crashes or
  loses its node leaves nothing behind but a row that expires.

  Each claim gets its own `holder` token, and renewing or releasing only
  touches the row while it still carries that token, so a holder whose lease
  expired and was taken over can neither extend nor drop the new holder's.
  Work whose result must not land after the lease was lost checks
  `held?/2` (or renews) right before it publishes.
  """
  alias Tuist.Repo

  @default_ttl_ms 15_000
  # Waiters poll: nothing wakes them on release (the app keeps no LISTEN
  # connection), so the gap between one holder releasing and the next
  # taking over is at most one poll. Each try is one primary-key statement
  # and holds no connection between tries; the jitter spreads waiters out.
  @poll_ms 10
  @max_poll_ms 250

  @doc """
  Takes the lease on `key` for `ttl_ms` milliseconds. Returns
  `{:ok, holder}` or `:busy` when someone else holds an unexpired lease.
  """
  def acquire(key, ttl_ms \\ @default_ttl_ms) do
    holder = Ecto.UUID.generate()

    %{rows: rows} =
      Repo.query!(
        """
        INSERT INTO leases (key, holder, expires_at, acquired_at)
        VALUES ($1, $2::uuid, clock_timestamp() + $3 * interval '1 millisecond', clock_timestamp())
        ON CONFLICT (key) DO UPDATE
          SET holder = excluded.holder, expires_at = excluded.expires_at, acquired_at = excluded.acquired_at
          WHERE leases.expires_at < clock_timestamp()
        RETURNING holder::text
        """,
        [key, Ecto.UUID.dump!(holder), ttl_ms]
      )

    case rows do
      [[^holder]] -> {:ok, holder}
      [] -> :busy
    end
  end

  @doc "Extends the lease by `ttl_ms` from now while `holder` still holds it: `:ok` or `:lost`."
  def renew(key, holder, ttl_ms \\ @default_ttl_ms) do
    %{num_rows: count} =
      Repo.query!(
        """
        UPDATE leases SET expires_at = clock_timestamp() + $3 * interval '1 millisecond'
        WHERE key = $1 AND holder = $2::uuid AND expires_at >= clock_timestamp()
        """,
        [key, Ecto.UUID.dump!(holder), ttl_ms]
      )

    if count == 1, do: :ok, else: :lost
  end

  @doc "Whether `holder` still holds an unexpired lease on `key`."
  def held?(key, holder) do
    %{rows: rows} =
      Repo.query!(
        "SELECT 1 FROM leases WHERE key = $1 AND holder = $2::uuid AND expires_at >= clock_timestamp()",
        [key, Ecto.UUID.dump!(holder)]
      )

    rows != []
  end

  @doc "Drops the lease if `holder` still holds it; another holder's is left alone."
  def release(key, holder) do
    Repo.query!("DELETE FROM leases WHERE key = $1 AND holder = $2::uuid", [key, Ecto.UUID.dump!(holder)])
    :ok
  end

  @doc """
  Runs `fun` (given the holder token) holding the lease on `key`, releasing
  it after, whatever `fun` does. Returns `fun`'s value, or `:busy` when the
  lease could not be taken within `:wait` milliseconds (0, the default,
  tries once). While waiting it polls with backoff, holding no connection
  between tries. `:ttl` bounds how long a crashed holder blocks the key;
  the lease is renewed every third of it while `fun` runs, so long work
  keeps it.
  """
  def with_lease(key, fun, opts \\ []) do
    ttl = Keyword.get(opts, :ttl, @default_ttl_ms)
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :wait, 0)

    case acquire_until(key, ttl, deadline, @poll_ms) do
      :busy -> :busy
      {:ok, holder} -> run(key, holder, ttl, fun)
    end
  end

  defp acquire_until(key, ttl, deadline, poll) do
    case acquire(key, ttl) do
      {:ok, holder} ->
        {:ok, holder}

      :busy ->
        remaining = deadline - System.monotonic_time(:millisecond)

        if remaining <= 0 do
          :busy
        else
          Process.sleep(min(div(poll, 2) + :rand.uniform(max(div(poll, 2), 1)), remaining))
          acquire_until(key, ttl, deadline, min(poll * 2, @max_poll_ms))
        end
    end
  end

  defp run(key, holder, ttl, fun) do
    caller = self()
    callers = [caller | Process.get(:"$callers", [])]

    # The guardian renews the lease while `fun` runs and releases it the
    # moment the caller dies without releasing it (killed past an Oban
    # timeout, say), so the next holder doesn't wait out the TTL. Releasing
    # is safe then: the dead caller's transaction can no longer commit. Only
    # a lost node leaves the lease to expire.
    # The guardian monitors its caller and stops with it.
    # credo:disable-for-lines:3 Credo.Checks.DisallowUnsupervisedProcesses
    guardian =
      spawn(fn ->
        Process.put(:"$callers", callers)
        guard(key, holder, ttl, Process.monitor(caller))
      end)

    try do
      fun.(holder)
    after
      stop_guardian(guardian)
      release(key, holder)
    end
  end

  # Killing the guardian could land mid-renew, dropping the connection it
  # had checked out (in tests, the caller's sandboxed one), so ask it to stop
  # between statements and wait until it has.
  defp stop_guardian(guardian) do
    ref = Process.monitor(guardian)
    send(guardian, :stop)

    receive do
      {:DOWN, ^ref, :process, _pid, _reason} -> :ok
    end
  end

  defp guard(key, holder, ttl, monitor) do
    receive do
      {:DOWN, ^monitor, :process, _pid, _reason} -> release(key, holder)
      :stop -> :ok
    after
      div(ttl, 3) ->
        case renew(key, holder, ttl) do
          :ok -> guard(key, holder, ttl, monitor)
          :lost -> :ok
        end
    end
  end
end
