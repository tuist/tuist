defmodule Tuist.Sandboxes.Concurrency do
  @moduledoc """
  Account-wide sandbox admission, independent of CI limits, with one budget
  per platform: Linux sandboxes never use the macOS budget and the other way
  around, so a burst of one cannot lock the other out.

  Linux counts what sandboxes are guaranteed (`Sandbox.guaranteed_cpu_milli/1`),
  not the vCPUs they burst to: a quarter vCPU per GiB of memory, or the
  creator's pick if more, against `sandbox_vcpus_limit` in cores, and their
  memory against `sandbox_memory_gb_limit`.

  macOS counts vCPUs against `sandbox_macos_vcpus_limit`, each Mac at least
  half a host (`macos_vcpus/1`): a rack host has 16 vCPUs and runs at most two
  VMs, so a Mac of fewer vCPUs still takes one of its two slots. Memory is not
  limited separately, since every Mac shape fits in half a host's memory.

  The account row serializes the usage check and reservation across web replicas
  and nodes. Only database work belongs inside `admit/3`; boot, resize and resume
  commands run after commit. Creating and resuming rows reserve their budget
  before a guest starts; paused sandboxes release it. Execution VMs count
  against the account's execution concurrency instead.

  Disk is not an account limit: each node budgets it (`Tuist.Sandboxes.Capacity`)
  and the archive tier frees it.
  """
  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes.Sandbox

  @fields [:sandbox_vcpus_limit, :sandbox_memory_gb_limit, :sandbox_macos_vcpus_limit]
  @busy_wait_ms 3_000
  @busy_poll_ms 50
  @limit_poll_ms 2_000
  @limit_reasons [:sandbox_concurrency_limit, :sandbox_macos_concurrency_limit]

  # Half a rack host (16 vCPUs, two VMs at most): what the smallest Mac takes.
  @macos_half_host_vcpus 8

  # Runners' macOS defaults (`Tuist.Runners.Concurrency.default_limits/1`):
  # two of today's 8-vCPU Macs on Air, six on the paid plans. The column's
  # database default is Air's.
  @paid_macos_vcpus 48
  @paid_plans [:pro, :enterprise]

  def change_limits(account, attrs \\ %{}) do
    account
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:sandbox_vcpus_limit, greater_than: 0)
    |> validate_number(:sandbox_memory_gb_limit, greater_than: 0)
    |> validate_number(:sandbox_macos_vcpus_limit, greater_than: 0)
    |> check_constraint(:sandbox_vcpus_limit, name: :accounts_sandbox_vcpus_limit_positive)
    |> check_constraint(:sandbox_memory_gb_limit, name: :accounts_sandbox_memory_gb_limit_positive)
    |> check_constraint(:sandbox_macos_vcpus_limit, name: :accounts_sandbox_macos_vcpus_limit_positive)
  end

  # Used only by the operator UI, never by account settings/API changesets.
  def update_limits(account, attrs), do: account |> change_limits(attrs) |> Repo.update()

  @doc """
  Raises `account`'s macOS sandbox limit to at least `plan`'s default. Never
  lowers it, so a downgrade keeps what the account had, as runner limits do
  (`Tuist.Runners.Concurrency.raise_to_plan_defaults/2`).
  """
  def raise_to_plan_defaults(%Account{id: account_id}, plan) when plan in @paid_plans do
    Repo.update_all(
      from(a in Account, where: a.id == ^account_id and a.sandbox_macos_vcpus_limit < ^@paid_macos_vcpus),
      set: [sandbox_macos_vcpus_limit: @paid_macos_vcpus]
    )

    :ok
  end

  def raise_to_plan_defaults(%Account{}, _plan), do: :ok

  @doc "The vCPUs a Mac counts against the macOS limit: its own, but at least half a host."
  def macos_vcpus(%{vcpus: vcpus}), do: max(vcpus, @macos_half_host_vcpus)

  # Tuist threads' sandboxes are hidden from the account and so do not use
  # its limits (`Tuist.Sandboxes.not_thread/0`).
  @doc """
  What the account's sandboxes of `platform` use of its budget for that
  platform: guaranteed vCPUs (in cores) and memory on `:linux`, vCPUs as
  `macos_vcpus/1` counts them on `:darwin`.
  """
  def usage(account_id, platform) when platform in [:linux, :darwin] do
    charged =
      Repo.all(
        from s in Sandbox,
          as: :sandbox,
          where:
            s.account_id == ^account_id and s.purpose == :agent and s.platform == ^platform and
              s.state in [:creating, :resuming, :running],
          where: ^Tuist.Sandboxes.not_thread(),
          select: %{
            platform: s.platform,
            vcpus: s.vcpus,
            memory_mb: s.memory_mb,
            guaranteed_cpu_milli: s.guaranteed_cpu_milli
          }
      )

    case platform do
      :linux ->
        %{
          vcpus: charged |> Enum.map(&Sandbox.guaranteed_cpu_milli/1) |> Enum.sum() |> Kernel./(1000),
          memory_mb: charged |> Enum.map(& &1.memory_mb) |> Enum.sum()
        }

      :darwin ->
        %{vcpus: charged |> Enum.map(&macos_vcpus/1) |> Enum.sum()}
    end
  end

  # An inexpensive preflight for pollers and before reclaim/resize. The locked
  # admission below remains authoritative when concurrent starts race it.
  def check(account_id, requested), do: check_limits(Repo.get!(Account, account_id), requested)

  defp check_limits(account, %{platform: :darwin} = requested) do
    used = usage(account.id, :darwin)

    if used.vcpus + macos_vcpus(requested) > account.sandbox_macos_vcpus_limit,
      do: {:error, :sandbox_macos_concurrency_limit},
      else: :ok
  end

  defp check_limits(account, %{memory_mb: memory_mb} = requested) do
    used = usage(account.id, :linux)

    if used.vcpus * 1000 + Sandbox.guaranteed_cpu_milli(requested) > account.sandbox_vcpus_limit * 1000 or
         used.memory_mb + memory_mb > account.sandbox_memory_gb_limit * 1024,
       do: {:error, :sandbox_concurrency_limit},
       else: :ok
  end

  @doc """
  Checks the limits and runs `reserve` under the account row's lock.

  The lock is taken with `SKIP LOCKED`, so an admission never waits inside a
  transaction that may hold other locks (a node's, during a resume). Any
  transaction holding the account row, not only another admission, makes
  that answer `:sandbox_account_busy`, which concurrent creates of one account
  hit. So an admission outside a transaction tries again for up to
  #{@busy_wait_ms} ms, holding nothing while it waits, before it answers that.
  """
  def admit(account_id, requested, reserve) do
    if Repo.in_transaction?() do
      admit_locked(account_id, requested, reserve)
    else
      deadline = System.monotonic_time(:millisecond) + busy_wait_ms()
      admit_waiting(account_id, requested, reserve, deadline)
    end
  end

  defp admit_waiting(account_id, requested, reserve, deadline) do
    case admit_locked(account_id, requested, reserve) do
      {:error, :sandbox_account_busy} = busy ->
        if System.monotonic_time(:millisecond) + @busy_poll_ms < deadline do
          Process.sleep(@busy_poll_ms)
          admit_waiting(account_id, requested, reserve, deadline)
        else
          busy
        end

      result ->
        result
    end
  end

  @doc """
  Runs `attempt` and, while it answers an account limit refusal, runs it
  again every 2 s until the monotonic `deadline` (milliseconds), for a
  start that should wait for a sandbox to pause or end instead of failing
  at once. Nothing is held between attempts; each one is admitted afresh.
  """
  def retry_at_limit(deadline, attempt) do
    case attempt.() do
      {:error, reason} = refused when reason in @limit_reasons ->
        poll_ms = :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:limit_poll_ms, @limit_poll_ms)

        if System.monotonic_time(:millisecond) + poll_ms < deadline do
          Process.sleep(poll_ms)
          retry_at_limit(deadline, attempt)
        else
          refused
        end

      result ->
        result
    end
  end

  defp busy_wait_ms, do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:busy_wait_ms, @busy_wait_ms)

  defp admit_locked(account_id, requested, reserve) do
    Repo.transaction(fn ->
      account = Repo.one(from a in Account, where: a.id == ^account_id, lock: "FOR UPDATE SKIP LOCKED")
      if is_nil(account), do: Repo.rollback(:sandbox_account_busy)

      case check_limits(account, requested) do
        :ok -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end

      case reserve.() do
        {:ok, value} -> value
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end
end
