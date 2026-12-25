defmodule Tuist.Runners.QuietHostsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Runners.QuietHosts
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.VolumeAffinities
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :verify_on_exit!

  setup do
    stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

    fleet = "macos-#{System.unique_integer([:positive])}"
    # The spares stay empty, the Macs the rule keeps for whole-host guests.
    nodes = ["mac-01", "mac-02", "mac-03", "spare-1", "spare-2", "spare-3"]

    stub(K8sClient, :get_runner_pool, fn _namespace, ^fleet -> {:ok, %{"spec" => %{"fleetSelector" => fleet}}} end)

    stub(K8sClient, :list_nodes, fn _selector ->
      {:ok, %{"items" => for(name <- nodes, do: %{"metadata" => %{"name" => name, "labels" => %{}}})}}
    end)

    %{fleet: fleet, account: AccountsFixtures.account_fixture()}
  end

  defp running_job(account, node_name) do
    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: System.unique_integer([:positive]),
      fleet_name: "macos-other",
      pod_name: "pod-#{System.unique_integer([:positive])}",
      node_name: node_name,
      runner_name: "",
      platform: :macos,
      vcpus: 9,
      memory_gb: 24,
      billing_multiplier: 10_000,
      repository: "tuist/app",
      workflow_name: "CI",
      started_at: DateTime.utc_now()
    })
  end

  defp queued(age_seconds) do
    %{workflow_job_id: System.unique_integer([:positive]), enqueued_at: DateTime.add(DateTime.utc_now(), -age_seconds)}
  end

  test "defers a young job from a busy Mac while a quiet Mac has an idle runner", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)

    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == {:ok, job, :would_defer}
  end

  test "an idle runner on a Mac with a running job is not a quiet runner", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    running_job(account, "mac-02")
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)

    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == {:ok, job, :no_quiet_runner}
  end

  test "leaves only as many young jobs as there are quiet runners", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    [first, second] = candidates = [queued(4), queued(2)]

    assert QuietHosts.decide(fleet, "mac-01", candidates, first, :no_residency) == {:ok, first, :would_defer}
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :no_residency) == {:ok, second, :beyond_quiet}

    VolumeAffinities.note_idle(fleet, "mac-03")
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :no_residency) == {:ok, second, :would_defer}
  end

  test "an overdue job ahead does not use up a quiet runner", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    [_overdue, young] = candidates = [queued(60), queued(2)]

    assert QuietHosts.decide(fleet, "mac-01", candidates, young, :no_residency) == {:ok, young, :would_defer}
  end

  test "keeps the job on a Mac with no running job, past the tolerance, or holding its volumes", %{
    fleet: fleet,
    account: account
  } do
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)
    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == {:ok, job, :not_busy}

    running_job(account, "mac-01")
    old = queued(60)
    assert QuietHosts.decide(fleet, "mac-01", [old], old, :no_residency) == {:ok, old, :overdue}
    stub(VolumeAffinities, :costly_to_miss?, fn _job -> true end)
    assert QuietHosts.decide(fleet, "mac-01", [job], job, :resident) == {:ok, job, :resident_kept}
  end

  test "leaves a job whose volumes this Mac holds only to a quiet Mac that holds them too", %{
    fleet: fleet,
    account: account
  } do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    VolumeAffinities.note_idle(fleet, "mac-03")
    stub(VolumeAffinities, :costly_to_miss?, fn _job -> true end)
    stub(VolumeAffinities, :holds_candidate?, fn ^fleet, node, _job -> node == "mac-03" end)
    [first, second, third] = candidates = [queued(4), queued(3), queued(2)]

    assert QuietHosts.decide(fleet, "mac-01", candidates, first, :head_resident) == {:ok, first, :would_defer}
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :resident) == {:ok, second, :beyond_quiet}

    stub(VolumeAffinities, :holds_candidate?, fn _fleet, _node, _job -> false end)
    assert QuietHosts.decide(fleet, "mac-01", candidates, third, :resident) == {:ok, third, :resident_kept}

    # 23 December 2026: the runnersbench job's only volume is a cached checkout,
    # which a quiet Mac without it replaces with a clone.
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :resident) == {:ok, second, :resident_kept}
    stub(VolumeAffinities, :costly_to_miss?, fn _job -> false end)
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :resident) == {:ok, second, :would_defer}
  end

  test "a Mac whose other runner was just handed a job is busy, and is no quiet Mac", %{fleet: fleet, account: account} do
    # The dispatched mark is shared by every pool of a Mac, so these Macs are this test's own.
    [mac_a, mac_b, mac_c] = macs = for i <- 1..3, do: "mac-#{System.unique_integer([:positive])}-#{i}"
    spares = ["spare-1", "spare-2", "spare-3"]

    stub(K8sClient, :list_nodes, fn _selector ->
      {:ok, %{"items" => for(name <- macs ++ spares, do: %{"metadata" => %{"name" => name, "labels" => %{}}})}}
    end)

    VolumeAffinities.note_idle(fleet, mac_b)
    job = queued(2)

    QuietHosts.note_dispatched(mac_a)
    assert QuietHosts.decide(fleet, mac_a, [job], job, :no_residency) == {:ok, job, :would_defer}

    running_job(account, mac_c)
    QuietHosts.note_dispatched(mac_b)
    assert QuietHosts.decide(fleet, mac_c, [job], job, :no_residency) == {:ok, job, :no_quiet_runner}
  end

  test "never fills the last three empty Macs, which whole-host guests reserve at once", %{
    fleet: fleet,
    account: account
  } do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    VolumeAffinities.note_idle(fleet, "mac-03")
    [first, second] = candidates = [queued(4), queued(2)]

    running_job(account, "spare-1")
    assert QuietHosts.decide(fleet, "mac-01", candidates, first, :no_residency) == {:ok, first, :would_defer}
    assert QuietHosts.decide(fleet, "mac-01", candidates, second, :no_residency) == {:ok, second, :whole_hosts_kept}

    running_job(account, "spare-2")
    assert QuietHosts.decide(fleet, "mac-01", candidates, first, :no_residency) == {:ok, first, :whole_hosts_kept}
  end

  test "an enforced pool hands the busy Mac the first job past the quiet runners, or nothing", %{account: account} do
    fleet = "macos-#{System.unique_integer([:positive])}-b27-macos-27"
    stub(K8sClient, :get_runner_pool, fn _namespace, ^fleet -> {:ok, %{"spec" => %{"fleetSelector" => fleet}}} end)
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    [first, second] = candidates = [queued(4), queued(2)]

    assert QuietHosts.decide(fleet, "mac-01", candidates, first, :no_residency) == {:ok, second, :beyond_quiet}
    assert QuietHosts.decide(fleet, "mac-01", [first], first, :no_residency) == :defer

    old = queued(60)
    assert QuietHosts.decide(fleet, "mac-01", [old], old, :no_residency) == {:ok, old, :overdue}
  end

  test "an enforced pool falls back to normal dispatch when few Macs are quiet or the quiet runner never takes the job",
       %{account: account} do
    fleet = "macos-#{System.unique_integer([:positive])}-b27-macos-27"
    stub(K8sClient, :get_runner_pool, fn _namespace, ^fleet -> {:ok, %{"spec" => %{"fleetSelector" => fleet}}} end)
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)

    # The quiet runner on mac-02 never polls the job away: once it is past the
    # tolerance, the busy Mac takes it.
    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == :defer
    later = %{job | enqueued_at: DateTime.add(DateTime.utc_now(), -11)}
    assert QuietHosts.decide(fleet, "mac-01", [later], later, :no_residency) == {:ok, later, :overdue}

    # Only three Macs left empty (the whole-host reserve): no deferral at all.
    for spare <- ["mac-03", "spare-1"], do: running_job(account, spare)
    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == {:ok, job, :whole_hosts_kept}
  end

  test "reports an error instead of failing dispatch", %{fleet: fleet} do
    stub(K8sClient, :list_nodes, fn _selector -> raise "apiserver down" end)
    job = queued(2)

    assert QuietHosts.decide(fleet, "mac-01", [job], job, :no_residency) == {:ok, job, :error}
  end
end
