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
  Cloud iOS simulators' Macs (`simulator_host`) never count against it: the
  account's simulators have a limit of their own,
  `simulator_concurrency_limit`, which `Tuist.Sandboxes.Simulators` admits.

  The account row serializes the usage check and reservation across web replicas
  and nodes. Only database work belongs inside `admit/3`; boot, resize and resume
  commands run after commit. Creating and resuming rows reserve their budget
  before a guest starts; paused sandboxes release it. Execution VMs count
  against the account's execution concurrency instead.

  Disk is not an account limit: each node budgets it (`Tuist.Sandboxes.Capacity`)
  and the archive tier frees it.

  Account admins can also cap how many sandboxes each member runs at once,
  Linux and macOS together (`sandbox_member_running_limit`, applied while
  `sandbox_member_limit_enabled`). A sandbox counts against its
  `created_by_user_id`, on create and on every resume, under the same
  account lock. Amp Orbs whose creator is not captured yet share one
  member's limit. Any other sandbox no person can be named for (an account
  token nobody signed in for, a Claude Code session, an Orb whose captured
  creator is no member) counts only against the account. Member refusals are not
  recorded as demand: the account had room, so they must not grow its limits.
  """
  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Sandbox

  require Logger

  @fields [:sandbox_vcpus_limit, :sandbox_memory_gb_limit, :sandbox_macos_vcpus_limit, :simulator_concurrency_limit]
  @busy_wait_ms 3_000
  @busy_poll_ms 50
  @limit_poll_ms 2_000
  @member_fields [:sandbox_member_limit_enabled, :sandbox_member_running_limit, :sandbox_creator_only_access]
  @limit_reasons [:sandbox_concurrency_limit, :sandbox_macos_concurrency_limit]

  # Half a rack host (16 vCPUs, two VMs at most): what the smallest Mac takes.
  @macos_half_host_vcpus 8

  # Runners' macOS defaults (`Tuist.Runners.Concurrency.default_limits/1`):
  # two of today's 8-vCPU Macs on Air, six on the paid plans. The column's
  # database default is Air's.
  @paid_macos_vcpus 48
  # Two Macs of four iOS simulators; the column's database default, the
  # free plan's, is one.
  @paid_simulators 8
  @paid_plans [:pro, :enterprise]

  def change_limits(account, attrs \\ %{}) do
    account
    |> cast(attrs, @fields)
    |> validate_required(@fields)
    |> validate_number(:sandbox_vcpus_limit, greater_than: 0)
    |> validate_number(:sandbox_memory_gb_limit, greater_than: 0)
    |> validate_number(:sandbox_macos_vcpus_limit, greater_than: 0)
    |> validate_number(:simulator_concurrency_limit, greater_than: 0)
    |> check_constraint(:sandbox_vcpus_limit, name: :accounts_sandbox_vcpus_limit_positive)
    |> check_constraint(:sandbox_memory_gb_limit, name: :accounts_sandbox_memory_gb_limit_positive)
    |> check_constraint(:sandbox_macos_vcpus_limit, name: :accounts_sandbox_macos_vcpus_limit_positive)
    |> check_constraint(:simulator_concurrency_limit, name: :accounts_simulator_concurrency_limit_positive)
  end

  # Used only by the operator UI, never by account settings/API changesets.
  def update_limits(account, attrs), do: account |> change_limits(attrs) |> Repo.update()

  @doc """
  The per-member limit, which account admins set (unlike the account's own
  limits, which only operators change). Turning it off keeps the number, so
  turning it back on restores it; it can only be on with a number.
  """
  def change_member_limits(account, attrs \\ %{}) do
    changeset =
      account
      |> cast(attrs, @member_fields, empty_values: [""])
      |> validate_number(:sandbox_member_running_limit, greater_than: 0, message: "must be at least 1")
      |> check_constraint(:sandbox_member_running_limit, name: :accounts_sandbox_member_running_limit_positive)
      |> check_constraint(:sandbox_member_running_limit, name: :accounts_sandbox_member_limit_set_when_enabled)

    if get_field(changeset, :sandbox_member_limit_enabled),
      do: validate_required(changeset, [:sandbox_member_running_limit], message: "is required while the limit is on"),
      else: changeset
  end

  @doc """
  Saves the per-member settings `actor` (whoever `Sandboxes.guest_actor/2`
  names) changed and logs who changed what: no row records it, and
  `sandbox_creator_only_access` decides who reaches inside sandboxes.
  """
  def update_member_limits(account, attrs, actor) do
    changeset = change_member_limits(account, attrs)

    with {:ok, updated} <- Repo.update(changeset) do
      if changeset.changes != %{} do
        Logger.info(
          "sandboxes: settings of account #{account.id} changed (#{Enum.map_join(changeset.changes, ", ", fn {field, value} -> "#{field}: #{value}" end)}) by #{Sandboxes.guest_actor(actor, nil)}"
        )
      end

      {:ok, updated}
    end
  end

  @doc """
  Raises `account`'s macOS sandbox and simulator limits to at least
  `plan`'s defaults. Never
  lowers it, so a downgrade keeps what the account had, as runner limits do
  (`Tuist.Runners.Concurrency.raise_to_plan_defaults/2`).
  """
  def raise_to_plan_defaults(%Account{id: account_id}, plan) when plan in @paid_plans do
    Repo.update_all(
      from(a in Account, where: a.id == ^account_id and a.sandbox_macos_vcpus_limit < ^@paid_macos_vcpus),
      set: [sandbox_macos_vcpus_limit: @paid_macos_vcpus]
    )

    Repo.update_all(
      from(a in Account, where: a.id == ^account_id and a.simulator_concurrency_limit < ^@paid_simulators),
      set: [simulator_concurrency_limit: @paid_simulators]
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
        from s in running(account_id),
          where: s.platform == ^platform and not (s.platform == :darwin and s.simulator_host),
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
  def check(account_id, requested) do
    Account |> Repo.get!(account_id) |> check_limits(requested) |> recorded(account_id, requested)
  end

  @doc """
  Records `result` in `sandbox_limit_refusals` when it is a refusal at the
  account's limit, and returns it: the demand `Tuist.Sandboxes.ConcurrencySizing`
  grows limits for. One row per request (`request_key/1`), so a request
  retried while it waits counts once. Inside a transaction the refusal rolls
  it back, so callers of an admission inside one record it after.
  """
  def recorded({:error, reason} = result, account_id, requested) when reason in @limit_reasons do
    with false <- Repo.in_transaction?(),
         key when is_binary(key) <- request_key(requested) do
      now = DateTime.utc_now()
      platform = if Map.get(requested, :platform) == :darwin, do: :darwin, else: :linux

      {cpu_milli, memory_mb} =
        if platform == :darwin,
          do: {macos_vcpus(requested) * 1000, 0},
          else: {Sandbox.guaranteed_cpu_milli(requested), requested.memory_mb}

      Repo.insert_all(
        "sandbox_limit_refusals",
        [
          %{
            account_id: account_id,
            platform: Atom.to_string(platform),
            request_key: key,
            cpu_milli: cpu_milli,
            memory_mb: memory_mb,
            first_refused_at: now,
            refused_at: now
          }
        ],
        on_conflict: [inc: [refusals: 1], set: [refused_at: now, cpu_milli: cpu_milli, memory_mb: memory_mb]],
        conflict_target: [:account_id, :request_key]
      )
    end

    result
  end

  def recorded(result, _account_id, _requested), do: result

  # What identifies one request across its retries: an Amp Orb by its id
  # (each of Amp's retries creates a new sandbox row), a sandbox by its id
  # (`create_sandbox/3` sets it before admission), and an agent
  # environment's new sessions by the environment, which counts them as one.
  defp request_key(%{amp_orb_id: orb_id}) when is_binary(orb_id), do: "amp_orb:" <> orb_id
  defp request_key(%Sandbox{id: id}) when is_binary(id), do: id
  defp request_key(%AgentEnvironment{id: id}) when not is_nil(id), do: "agent_environment:#{id}"
  defp request_key(_requested), do: nil

  # An admitted request no longer waits: sizing stops counting it, unless
  # it is refused again later (`admitted_at` before `refused_at`).
  defp mark_admitted(account_id, requested) do
    environment_key =
      case Map.get(requested, :agent_environment_id) do
        nil -> nil
        id -> "agent_environment:#{id}"
      end

    keys = Enum.reject([request_key(requested), environment_key], &is_nil/1)

    if keys != [] do
      Repo.update_all(
        from(r in "sandbox_limit_refusals",
          where: r.account_id == ^account_id and r.request_key in type(^keys, {:array, :string}) and is_nil(r.admitted_at)
        ),
        set: [admitted_at: DateTime.utc_now()]
      )
    end
  end

  defp check_limits(account, requested) do
    with :ok <- check_account_limits(account, requested) do
      check_member_limits(account, requested, Map.get(requested, :created_by_user_id))
    end
  end

  defp check_account_limits(_account, %{platform: :darwin, simulator_host: true}), do: :ok

  defp check_account_limits(account, %{platform: :darwin} = requested) do
    if over_macos?(usage(account.id, :darwin), requested, account.sandbox_macos_vcpus_limit),
      do: {:error, :sandbox_macos_concurrency_limit},
      else: :ok
  end

  defp check_account_limits(account, requested) do
    if over_linux?(usage(account.id, :linux), requested, account.sandbox_vcpus_limit, account.sandbox_memory_gb_limit),
      do: {:error, :sandbox_concurrency_limit},
      else: :ok
  end

  # The sandbox being admitted is not running yet, so it is the one more.
  defp check_member_limits(
         %Account{sandbox_member_limit_enabled: true, sandbox_member_running_limit: limit} = account,
         _requested,
         user_id
       )
       when is_integer(limit) and not is_nil(user_id) do
    running = Repo.aggregate(from(s in running(account.id), where: s.created_by_user_id == ^user_id), :count)
    if running + 1 > limit, do: {:error, :sandbox_member_concurrency_limit}, else: :ok
  end

  # Amp names no creator at spawn, and an Orb proves its creator only about two
  # minutes after admission (`CaptureAmpCreatorWorker`). Until then, Orbs whose
  # creator is not known share one member's limit, so a thread that fans out
  # Orbs cannot start more than the limit at once (2026-12-11: 45 did, past the
  # cap, and filled the fleet). An Orb leaves the group once its creator is captured.
  defp check_member_limits(
         %Account{sandbox_member_limit_enabled: true, sandbox_member_running_limit: limit} = account,
         %{amp_orb_id: orb_id} = requested,
         nil
       )
       when is_integer(limit) and is_binary(orb_id) do
    if is_nil(Map.get(requested, :amp_creator_user_id)) do
      running =
        Repo.aggregate(
          from(s in running(account.id),
            where: not is_nil(s.amp_orb_id) and is_nil(s.amp_creator_user_id) and is_nil(s.created_by_user_id)
          ),
          :count
        )

      if running + 1 > limit, do: {:error, :sandbox_member_concurrency_limit}, else: :ok
    else
      :ok
    end
  end

  defp check_member_limits(_account, _requested, _user_id), do: :ok

  defp over_macos?(used, requested, limit), do: used.vcpus + macos_vcpus(requested) > limit

  defp over_linux?(used, %{memory_mb: memory_mb} = requested, vcpus_limit, memory_gb_limit) do
    used.vcpus * 1000 + Sandbox.guaranteed_cpu_milli(requested) > vcpus_limit * 1000 or
      used.memory_mb + memory_mb > memory_gb_limit * 1024
  end

  # The account's sandboxes holding its budget: agent sandboxes starting or
  # running, other than Tuist threads'.
  defp running(account_id) do
    from s in Sandbox,
      as: :sandbox,
      where: s.account_id == ^account_id and s.purpose == :agent and s.state in [:creating, :resuming, :running],
      where: ^Sandboxes.not_thread()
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
      fn -> admit_locked(account_id, requested, reserve) end |> retry_busy() |> recorded(account_id, requested)
    end
  end

  @doc """
  Runs `attempt` and, while it answers `:sandbox_account_busy`, runs it
  again for up to #{@busy_wait_ms} ms, for a caller that admits inside a
  transaction of its own, such as a resume under its node's lock: each
  attempt must be a whole transaction, so nothing is held while it waits.
  Inside a transaction it runs `attempt` once.
  """
  def retry_busy(attempt) do
    if Repo.in_transaction?(),
      do: attempt.(),
      else: retry_busy(attempt, System.monotonic_time(:millisecond) + busy_wait_ms())
  end

  defp retry_busy(attempt, deadline) do
    case attempt.() do
      {:error, :sandbox_account_busy} = busy ->
        if System.monotonic_time(:millisecond) + @busy_poll_ms < deadline do
          Process.sleep(@busy_poll_ms)
          retry_busy(attempt, deadline)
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
      {:error, reason} = refused when reason in @limit_reasons or reason == :sandbox_member_concurrency_limit ->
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
        {:ok, value} ->
          mark_admitted(account_id, requested)
          value

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end
end
