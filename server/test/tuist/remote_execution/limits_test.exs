defmodule Tuist.RemoteExecution.LimitsTest do
  # Growth shares a transaction-level advisory lock and an hourly budget
  # across all accounts.
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.BillingFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.Account
  alias Tuist.RemoteExecution
  alias Tuist.RemoteExecution.Limits
  alias Tuist.Repo

  setup do
    stub(Tuist.FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    :ok
  end

  describe "effective/1" do
    test "caps an Air account at 8 vCPUs and 16 GB, and leaves a smaller limit alone" do
      assert Limits.effective(account(:air, 16, 32)) == %{vcpus: 8, memory_gb: 16}
      assert Limits.effective(account(:air, 4, 32)) == %{vcpus: 4, memory_gb: 16}
    end

    test "a runner trial and a paid plan execute with the account's limits" do
      trial = account(:air, 16, 32)

      trial =
        trial
        |> Ecto.Changeset.change(runner_trial_started_at: DateTime.truncate(DateTime.utc_now(), :second))
        |> Repo.update!()

      assert Limits.effective(trial) == %{vcpus: 16, memory_gb: 32}
      assert Limits.effective(account(:pro, 128, 256)) == %{vcpus: 128, memory_gb: 256}
    end

    test "available settings use it" do
      account = account(:air, 16, 32)
      stub(Tuist.Sandboxes.Capacity, :execution_image_tag, fn -> "sha-" <> String.duplicate("a", 40) end)
      stub(Tuist.Kura, :runner_cache_endpoint_url, fn _account, :linux -> "https://cache.example" end)

      assert {:ok, %{vcpus: 8, memory_gb: 16, max_concurrency: 4}} = RemoteExecution.available_settings(account.id)
    end
  end

  describe "grow/3" do
    test "grows a Pro account to what its VMs charge plus what waits, in whole steps" do
      account = account(:pro, 16, 32)
      # 8 vCPUs and 16 GB charged now; 20 vCPUs and 40 GB waiting: 28/56,
      # rounded up to steps of 8 vCPUs and 16 GB.
      for _ <- 1..4, do: vm(account)

      assert {:ok, %{vcpus: 32, memory_gb: 64}} = Limits.grow(account.id, %{vcpus: 20, memory_gb: 40})

      assert %{remote_execution_vcpus_limit: 32, remote_execution_memory_gb_limit: 64} = Repo.reload!(account)
      assert [%{source: "automatic", reason: "queue: 16 vCPU/32 GB -> 32 vCPU/64 GB"}] = history(account)
    end

    test "stops at the ceiling and never lowers a larger grant" do
      account = account(:pro, 32, 64)
      assert {:ok, %{vcpus: 64, memory_gb: 128}} = Limits.grow(account.id, %{vcpus: 200, memory_gb: 400})

      above = account(:enterprise, 128, 256)
      assert {:ok, :unchanged} = Limits.grow(above.id, %{vcpus: 200, memory_gb: 400})
      assert %{remote_execution_vcpus_limit: 128} = Repo.reload!(above)
    end

    test "waits an hour after its own growth and a day after an operator's edit" do
      account = account(:pro, 16, 32)
      now = DateTime.utc_now()

      assert {:ok, %{vcpus: 24}} = Limits.grow(account.id, %{vcpus: 24, memory_gb: 32}, now)
      assert {:ok, :unchanged} = Limits.grow(account.id, %{vcpus: 40, memory_gb: 64}, now)
      assert {:ok, %{vcpus: 40}} = Limits.grow(account.id, %{vcpus: 40, memory_gb: 64}, DateTime.add(now, 2, :hour))

      edited = account(:pro, 16, 32)
      {:ok, _} = RemoteExecution.update_limits(Repo.reload!(edited), %{remote_execution_vcpus_limit: 8})
      assert {:ok, :unchanged} = Limits.grow(edited.id, %{vcpus: 40, memory_gb: 64}, DateTime.add(now, 23, :hour))
      assert {:ok, %{vcpus: 40}} = Limits.grow(edited.id, %{vcpus: 40, memory_gb: 64}, DateTime.add(now, 25, :hour))
    end

    test "never grows an Air account or one without remote execution" do
      air = account(:air, 16, 32)
      assert {:ok, :unchanged} = Limits.grow(air.id, %{vcpus: 40, memory_gb: 64})

      pro = account(:pro, 16, 32)
      stub(Tuist.FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> false end)
      assert {:ok, :unchanged} = Limits.grow(pro.id, %{vcpus: 40, memory_gb: 64})
    end
  end

  defp account(plan, vcpus, memory_gb) do
    account = account_fixture()
    if plan != :air, do: subscription_fixture(account_id: account.id, plan: plan)

    {:ok, _account} =
      RemoteExecution.update_limits(account, %{
        remote_execution_vcpus_limit: vcpus,
        remote_execution_memory_gb_limit: memory_gb
      })

    # Setting the starting limits is an edit, which would hold growth.
    Repo.delete_all(from(h in "remote_execution_limit_history", where: h.account_id == ^account.id))
    Repo.get!(Account, account.id)
  end

  defp vm(account),
    do: sandbox_fixture(account: account, purpose: :remote_execution, template: "bazel", vcpus: 2, memory_mb: 4096)

  defp history(account) do
    Repo.all(
      from(h in "remote_execution_limit_history",
        where: h.account_id == ^account.id,
        order_by: h.id,
        select: %{vcpus: h.vcpus, memory_gb: h.memory_gb, source: h.source, reason: h.reason}
      )
    )
  end
end
