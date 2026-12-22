defmodule Tuist.Sandboxes.ConcurrencySizingTest do
  # Sizing shares a transaction-level advisory lock and an hourly budget
  # across all accounts.
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.BillingFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.ConcurrencySizing
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator

  setup do
    stub(Tuist.FeatureFlags, :sandbox_concurrency_growth_enabled?, fn _ -> true end)
    account = paid_account(%{sandbox_vcpus_limit: 64, sandbox_memory_gb_limit: 128, sandbox_macos_vcpus_limit: 48})
    %{account: account}
  end

  test "grows the macOS limit to make room for every refused Mac, counting each request once", %{account: account} do
    for _ <- 1..6, do: sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192)
    # Linux is idle: a Mac refusal grows only the macOS limit.
    ids = for _ <- 1..3, do: refuse(account, %{platform: :darwin, vcpus: 8, memory_mb: 8192})
    # A request retried while it waits is still one request.
    refuse(account, %{platform: :darwin, vcpus: 8, memory_mb: 8192, id: hd(ids)})

    assert :ok = ConcurrencySizing.sweep(:refused)

    account = Repo.reload!(account)

    assert {account.sandbox_macos_vcpus_limit, account.sandbox_vcpus_limit, account.sandbox_memory_gb_limit} ==
             {72, 64, 128}

    assert [%{platform: "darwin", vcpus: 72, memory_gb: nil, source: "automatic", reason: "refused: 48 vCPU -> 72 vCPU"}] =
             history(account)

    assert %{refusals: 2, admitted_at: nil} = refusal(account, hd(ids))

    # Once admitted, a refused Mac is no longer demand.
    assert {:ok, :reserved} = Concurrency.admit(account.id, mac(hd(ids)), fn -> {:ok, :reserved} end)
    assert %{admitted_at: %DateTime{}} = refusal(account, hd(ids))
    assert %{admitted_at: nil} = refusal(account, List.last(ids))
  end

  test "grows only the Linux resource that refused", %{account: account} do
    # 128 GiB of memory in use, but only 32 of 64 guaranteed vCPUs.
    for _ <- 1..16, do: sandbox_fixture(account: account, vcpus: 2, memory_mb: 8192)
    refuse(account, %{platform: :linux, vcpus: 2, memory_mb: 8192})

    assert {:ok, %{vcpus: 64, memory_gb: 136}} = ConcurrencySizing.grow(account, :linux, :refused)
    assert Repo.reload!(account).sandbox_macos_vcpus_limit == 48
  end

  test "grows the simulator limit by at most one Mac for refused creates, however often they retried", %{account: account} do
    # The paid default, all running.
    for _ <- 1..8,
        do:
          Repo.insert!(%Simulator{
            account_id: account.id,
            platform: :ios,
            device_type: "iPhone 18 Pro",
            state: :ready,
            last_active_at: DateTime.utc_now(:second)
          })

    for _ <- 1..6, do: refuse_simulator(account)

    assert {:ok, %{simulators: 12}} = ConcurrencySizing.grow(account, :simulators, :refused)
    assert Repo.reload!(account).simulator_concurrency_limit == 12

    assert [%{platform: "simulators", simulators: 12, vcpus: nil, reason: "refused: 8 simulators -> 12 simulators"}] =
             history(account)

    # The other platforms saw no demand.
    assert Repo.reload!(account).sandbox_macos_vcpus_limit == 48
  end

  test "past the fast-growth threshold grows by at most half and stops at the ceiling" do
    account = paid_account(%{sandbox_macos_vcpus_limit: 80})
    for _ <- 1..10, do: sandbox_fixture(account: account, platform: :darwin, vcpus: 8, memory_mb: 8192)
    for _ <- 1..5, do: refuse(account, %{platform: :darwin, vcpus: 8, memory_mb: 8192})

    # Wanted 120: capped at the 96 ceiling.
    assert {:ok, %{vcpus: 96}} = ConcurrencySizing.grow(account, :darwin, :refused)

    # A limit already above the ceiling is kept, never lowered.
    above = paid_account(%{sandbox_macos_vcpus_limit: 128})
    for _ <- 1..16, do: sandbox_fixture(account: above, platform: :darwin, vcpus: 8, memory_mb: 8192)
    refuse(above, %{platform: :darwin, vcpus: 8, memory_mb: 8192})
    assert {:ok, :unchanged} = ConcurrencySizing.grow(above, :darwin, :refused)
    assert Repo.reload!(above).sandbox_macos_vcpus_limit == 128
  end

  test "the daily mode sizes from the second-highest of fourteen days' peaks", %{account: account} do
    # One unusual day (200) is ignored; the second-highest, 40, plus 25% or
    # one Mac of headroom, whichever is more, is 50, rounded up to 56.
    stub(Analytics, :daily_peaks, fn account_id, from, to ->
      assert account_id == account.id
      assert Date.diff(to, from) == 13
      assert Date.diff(Date.utc_today(), to) == 1
      days = List.duplicate(0, 14)

      %{
        vcpus: days,
        memory_gb: days,
        macos_vcpus: [200, 40, 16] ++ List.duplicate(0, 11),
        simulators: [9, 30, 2] ++ List.duplicate(0, 11)
      }
    end)

    assert {:ok, %{vcpus: 56}} = ConcurrencySizing.grow(account, :darwin, :daily)
    # Nine simulators plus a Mac of headroom is 13, a whole Mac 16, which
    # is also the ceiling.
    assert {:ok, %{simulators: 16}} = ConcurrencySizing.grow(account, :simulators, :daily)
    # Without Linux sandboxes there is no Linux demand.
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :linux, :daily)
  end

  test "holds Air accounts, accounts without the flag, operator edits and the hourly budget", %{account: account} do
    air = account_fixture()

    for subject <- [account, air] do
      for _ <- 1..6, do: sandbox_fixture(account: subject, platform: :darwin, vcpus: 8, memory_mb: 8192)
      refuse(subject, %{platform: :darwin, vcpus: 8, memory_mb: 8192})
    end

    assert {:ok, :unchanged} = ConcurrencySizing.grow(air, :darwin, :refused)

    stub(Tuist.FeatureFlags, :sandbox_concurrency_growth_enabled?, fn _ -> false end)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :darwin, :refused)
    stub(Tuist.FeatureFlags, :sandbox_concurrency_growth_enabled?, fn _ -> true end)

    # An operator's edit, even one that changed nothing for this platform's
    # pressure, holds growth for a day.
    {:ok, _} = Concurrency.update_limits(Repo.reload!(account), %{sandbox_macos_vcpus_limit: 40})
    assert [%{source: "manual", vcpus: 40}] = history(account)
    assert {:ok, :unchanged} = ConcurrencySizing.grow(account, :darwin, :refused)

    Repo.update_all(from(h in "sandbox_concurrency_history", where: h.account_id == ^account.id),
      set: [recorded_at: DateTime.add(DateTime.utc_now(), -25, :hour)]
    )

    assert {:ok, %{vcpus: 56}} = ConcurrencySizing.grow(account, :darwin, :refused)

    # Five automatic changes in the last hour, any account's, spend the budget.
    other = paid_account(%{sandbox_macos_vcpus_limit: 48})
    for _ <- 1..6, do: sandbox_fixture(account: other, platform: :darwin, vcpus: 8, memory_mb: 8192)
    refuse(other, %{platform: :darwin, vcpus: 8, memory_mb: 8192})

    Repo.insert_all(
      "sandbox_concurrency_history",
      for(_ <- 1..4, do: %{account_id: air.id, platform: "linux", vcpus: 1, memory_gb: 1, source: "automatic"})
    )

    assert {:ok, :unchanged} = ConcurrencySizing.grow(other, :darwin, :refused)
  end

  defp paid_account(limits) do
    account = account_fixture()
    subscription_fixture(account_id: account.id, plan: :pro)
    {:ok, account} = Concurrency.update_limits(account, limits)
    # Setting the starting limits is an edit, which would hold growth.
    Repo.delete_all(from(h in "sandbox_concurrency_history", where: h.account_id == ^account.id))
    Repo.get!(Account, account.id)
  end

  defp mac(id), do: %Sandbox{id: id, platform: :darwin, vcpus: 8, memory_mb: 8192}

  defp refuse(account, attrs) do
    id = Map.get(attrs, :id, Ecto.UUID.generate())
    requested = struct(Sandbox, Map.put(attrs, :id, id))
    assert {:error, _limit} = Concurrency.admit(account.id, requested, fn -> flunk("admitted") end)
    id
  end

  defp refuse_simulator(account) do
    Repo.insert_all("sandbox_limit_refusals", [
      %{
        account_id: account.id,
        platform: "simulators",
        request_key: "simulator:" <> Ecto.UUID.generate(),
        cpu_milli: 0,
        memory_mb: 0,
        first_refused_at: DateTime.utc_now(),
        refused_at: DateTime.utc_now()
      }
    ])
  end

  defp refusal(account, key) do
    Repo.one!(
      from(r in "sandbox_limit_refusals",
        where: r.account_id == ^account.id and r.request_key == ^key,
        select: %{refusals: r.refusals, admitted_at: r.admitted_at}
      )
    )
  end

  defp history(account) do
    Repo.all(
      from(h in "sandbox_concurrency_history",
        where: h.account_id == ^account.id,
        order_by: h.id,
        select: %{
          platform: h.platform,
          vcpus: h.vcpus,
          memory_gb: h.memory_gb,
          simulators: h.simulators,
          source: h.source,
          reason: h.reason
        }
      )
    )
  end
end
