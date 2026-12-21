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
    nodes = ["mac-01", "mac-02", "mac-03"]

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

    assert QuietHosts.shadow_outcome(fleet, "mac-01", [job], job, :no_residency) == :would_defer
  end

  test "an idle runner on a Mac with a running job is not a quiet runner", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    running_job(account, "mac-02")
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)

    assert QuietHosts.shadow_outcome(fleet, "mac-01", [job], job, :no_residency) == :no_quiet_runner
  end

  test "leaves only as many young jobs as there are quiet runners", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    [first, second] = candidates = [queued(4), queued(2)]

    assert QuietHosts.shadow_outcome(fleet, "mac-01", candidates, first, :no_residency) == :would_defer
    assert QuietHosts.shadow_outcome(fleet, "mac-01", candidates, second, :no_residency) == :beyond_quiet

    VolumeAffinities.note_idle(fleet, "mac-03")
    assert QuietHosts.shadow_outcome(fleet, "mac-01", candidates, second, :no_residency) == :would_defer
  end

  test "an overdue job ahead does not use up a quiet runner", %{fleet: fleet, account: account} do
    running_job(account, "mac-01")
    VolumeAffinities.note_idle(fleet, "mac-02")
    [_overdue, young] = candidates = [queued(60), queued(2)]

    assert QuietHosts.shadow_outcome(fleet, "mac-01", candidates, young, :no_residency) == :would_defer
  end

  test "keeps the job on a Mac with no running job, past the tolerance, or holding its volumes", %{
    fleet: fleet,
    account: account
  } do
    VolumeAffinities.note_idle(fleet, "mac-02")
    job = queued(2)
    assert QuietHosts.shadow_outcome(fleet, "mac-01", [job], job, :no_residency) == :not_busy

    running_job(account, "mac-01")
    old = queued(60)
    assert QuietHosts.shadow_outcome(fleet, "mac-01", [old], old, :no_residency) == :overdue
    assert QuietHosts.shadow_outcome(fleet, "mac-01", [job], job, :resident) == :resident_kept
  end

  test "reports an error instead of failing dispatch", %{fleet: fleet} do
    stub(K8sClient, :list_nodes, fn _selector -> raise "apiserver down" end)
    job = queued(2)

    assert QuietHosts.shadow_outcome(fleet, "mac-01", [job], job, :no_residency) == :error
  end
end
