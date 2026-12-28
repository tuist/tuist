defmodule Tuist.RunnersTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import ExUnit.CaptureLog
  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.CacheGrant
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.CacheVolumes.Usage
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.PodDispatch
  alias Tuist.Runners.Profile
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.VolumeAffinities
  alias Tuist.Runners.VolumeHeads
  alias Tuist.Runners.VolumeMasterOrphans
  alias Tuist.Runners.Workers.AbortVolumeMasterUploadWorker
  alias Tuist.Runners.Workers.ConcurrencySizingWorker
  alias Tuist.Runners.Workers.PruneVolumeMasterOrphanWorker
  alias Tuist.Runners.Workers.PruneVolumeMasterWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.Runners.WorkflowRun
  alias Tuist.Sandboxes.SandboxEvent.Buffer
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  setup :verify_on_exit!

  setup do
    stub(FeatureFlags, :runner_payload_minimization_enabled?, fn -> true end)
    :ok
  end

  @volume "macos-" <> String.duplicate("a", 64)

  # The SA name and the Pod name are the same by construction (the
  # runners-controller's podtemplate stamps both with the same name),
  # so the test fixture just uses one string everywhere.
  defp sa_with_pool_label(pod_name, fleet_name) do
    %{
      "metadata" => %{
        "name" => pod_name,
        "namespace" => "tuist-runners",
        "labels" => %{"tuist.dev/runner-pool" => fleet_name}
      }
    }
  end

  defp pod_with_image(pod_name, image, opts \\ []) do
    labels = %{}

    labels =
      if Keyword.get(opts, :drain_eligible, false),
        do: Map.put(labels, "tuist.dev/drain-eligible", "true"),
        else: labels

    labels =
      if Keyword.get(opts, :operator_drain, false),
        do: Map.put(labels, "tuist.dev/runner-operator-drain", "true"),
        else: labels

    spec =
      then(%{"containers" => [%{"name" => "runner", "image" => image}]}, fn spec ->
        case Keyword.get(opts, :node_name) do
          node when is_binary(node) -> Map.put(spec, "nodeName", node)
          _ -> spec
        end
      end)

    %{
      "metadata" => %{"name" => pod_name, "namespace" => "tuist-runners", "labels" => labels},
      "spec" => spec
    }
  end

  defp pool_with_image(image) do
    %{
      "metadata" => %{"name" => "fleet-a"},
      "spec" => %{"image" => image, "dispatchLabel" => "tuist-macos"}
    }
  end

  describe "dispatch_for_sa/2 stale-image drain" do
    test "returns :drain for an operator-marked Pod before attempting a claim" do
      image = "ghcr.io/tuist/tuist-runner@sha256:current"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", image, operator_drain: true)}
      end)

      reject(&K8sClient.get_runner_pool/2)
      reject(&Claims.attempt/5)

      assert {:error, :drain} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # The controller reports a Pod stopped and then deletes it, while the
    # guest keeps polling until it halts. A job claimed in that window
    # waited out PodReconciliationWorker's 15 minutes on 2026-12-04.
    test "refuses a Pod the controller is deleting before attempting a claim" do
      pod =
        "pod-1"
        |> pod_with_image("ghcr.io/tuist/tuist-runner@sha256:current")
        |> put_in(["metadata", "deletionTimestamp"], "2026-12-04T21:55:31Z")

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod} end)
      reject(&Jobs.pick_queued_top_k/5)
      reject(&Claims.attempt/6)

      assert {:error, :pod_retiring} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "an image pool's Pod looks only for jobs of the image it runs, read from the Pod" do
      fleet = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb-images"
      image = "ghcr.io/acme/ci@sha256:#{String.duplicate("e5", 32)}"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", fleet)}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod_with_image("pod-1", image)} end)
      # Its Pods never run the pool's spec.image, so they are never stale.
      reject(&K8sClient.get_runner_pool/2)
      reject(&Jobs.pick_queued_top_k/5)
      expect(Jobs, :pick_queued_top_k, fn ^fleet, _, _, _, _, [runner_image: ^image] -> {:error, :empty} end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # Without the scope the retry would hand it any image's job, such as
    # another account's, to run inside this image.
    test "an image pool's Pod still looks only for its image's jobs after its first pick is refused" do
      account = account_fixture()
      fleet = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb-images"
      image = "ghcr.io/acme/ci@sha256:#{String.duplicate("e5", 32)}"

      candidate = %{
        workflow_job_id: 90_001,
        account_id: account.id,
        fleet_name: fleet,
        repository: "acme/cli",
        platform: "linux",
        vcpus: 4,
        memory_gb: 16,
        runner_image: image,
        enqueued_at: DateTime.utc_now()
      }

      stub(K8sClient, :get_service_account, fn _, _ -> {:ok, sa_with_pool_label("pod-1", fleet)} end)
      stub(K8sClient, :get_pod, fn _, _ -> {:ok, pod_with_image("pod-1", image)} end)
      stub(Claims, :attempt, fn _, _, _, _, _, _ -> {:error, :lost_race} end)
      reject(&Jobs.pick_queued_top_k/5)

      expect(Jobs, :pick_queued_top_k, 2, fn
        ^fleet, _, _, [], _, [runner_image: ^image] -> {:ok, [candidate]}
        ^fleet, _, _, [90_001], _, [runner_image: ^image] -> {:error, :empty}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "a warm Pod with the agent bundle also looks for its shape's account-image jobs" do
      image = "ghcr.io/tuist/tuist-linux-runner@sha256:current"

      pod =
        "pod-1"
        |> pod_with_image(image)
        |> put_in(["metadata", "annotations"], %{"tuist.dev/agent-image" => "ghcr.io/tuist/agent@sha256:a"})

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod} end)
      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:ok, pool_with_image(image)} end)
      reject(&Jobs.pick_queued_top_k/5)
      expect(Jobs, :pick_queued_top_k, fn "fleet-a", _, _, _, _, [image_switch: true] -> {:error, :empty} end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # It may have been switched to an account's image already.
    test "a Pod that cannot be read takes no job while warm runners switch image" do
      stub(Tuist.Environment, :runner_linux_image_switch?, fn -> true end)

      stub(Catalog, :shapes, fn
        :linux -> [%{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""}]
        :macos -> []
      end)

      fleet = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", fleet)}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:error, :timeout} end)
      reject(&Jobs.pick_queued_top_k/5)
      expect(Jobs, :pick_queued_top_k, fn ^fleet, _, _, _, _, [runner_image: nil] -> {:error, :empty} end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # Its dispatch failed after the switch, so it is idle on another
    # account's image and must not be handed the next job.
    test "drains a Pod that was switched to a job's image and polls again" do
      image = "ghcr.io/acme/ci@sha256:#{String.duplicate("e5", 32)}"

      pod =
        "pod-1"
        |> pod_with_image(image)
        |> put_in(["metadata", "annotations"], %{"tuist.dev/switched-image" => image})

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod} end)
      reject(&Jobs.pick_queued_top_k/5)
      reject(&Claims.attempt/6)

      assert {:error, :drain} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "refuses a Pod that is already gone before attempting a claim" do
      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:error, :not_found} end)
      reject(&Jobs.pick_queued_top_k/5)
      reject(&Claims.attempt/6)

      assert {:error, :pod_retiring} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "returns :drain when Pod is stale and the controller marked it drain-eligible" do
      old_image = "ghcr.io/tuist/tuist-runner@sha256:old"
      new_image = "ghcr.io/tuist/tuist-runner@sha256:new"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:ok, pool_with_image(new_image)}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", old_image, drain_eligible: true)}
      end)

      assert {:error, :drain} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # On 15 Dec six idle runners still ran a broken image three minutes after
    # the fix reached their pool, at the controller's 5% roll pace.
    test "drains a stale Pod at once when the post-promotion check withdrew its image" do
      old_image = "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("d", 64)
      new_image = "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("e", 64)

      {:ok, rollout} =
        Tuist.Runners.ImageRollouts.start_rollout("0.88.3", [
          %{
            line: "bundle-27.stacked",
            candidate_pool: "fleet-a-candidate",
            baseline_image: new_image,
            target_image: old_image
          }
        ])

      Tuist.Runners.ImageRolloutLine
      |> Ecto.Query.where([l], l.runner_image_rollout_id == ^rollout.id)
      |> Repo.update_all(set: [watch_status: :reverted])

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:ok, pool_with_image(new_image)} end)
      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod_with_image("pod-1", old_image)} end)

      assert {:error, :drain} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "defers drain when Pod is stale but not yet drain-eligible (controller paces the roll)" do
      # The controller marks only a capped number of stale Pods
      # drain-eligible at a time, so an unmarked stale Pod keeps polling
      # (no 410) until its turn — that's how a digest roll avoids the
      # whole fleet pulling the new image at once.
      old_image = "ghcr.io/tuist/tuist-runner@sha256:old"
      new_image = "ghcr.io/tuist/tuist-runner@sha256:new"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:ok, pool_with_image(new_image)}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", old_image)}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "does not drain when Pod image matches RunnerPool spec.image" do
      # No drain fires; the dispatch proceeds into the workflow_job
      # claim path. With no queued work, the claim path returns
      # `:no_work_yet` — which is the contract we want: image-match
      # falls through to the existing eligibility check.
      image = "ghcr.io/tuist/tuist-runner@sha256:current"

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:ok, pool_with_image(image)}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", image)}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "downgrades transient k8s Pod lookup failure to :ok and proceeds with dispatch" do
      # Refusing to dispatch on a transient k8s blip would stall the
      # whole pool. The Pod fetch (commitment + staleness) is opportunistic,
      # not a correctness gate; the reconciler's Pending-stale path catches
      # the unhappy long-tail. On a `get_pod` error we fall through to the
      # normal claim path.
      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:error, :not_in_cluster}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "downgrades missing RunnerPool to :ok and proceeds with dispatch" do
      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "reaps a committed-but-polling Pod (its dispatch response was lost)" do
      # The account label is stamped only after a dispatch commits. A committed
      # Pod polling again means it never received its JIT — it must be replaced,
      # not handed a second account on the cache materialized for the first.
      committed_pod = %{
        "metadata" => %{
          "name" => "pod-1",
          "namespace" => "tuist-runners",
          "labels" => %{"tuist.dev/runner-account" => "42"}
        },
        "spec" => %{"containers" => [%{"name" => "runner", "image" => "img"}]}
      }

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, committed_pod} end)

      # No claim is attempted; the Pod is refused so the guest halts (410).
      reject(&Claims.attempt/5)

      assert {:error, :pod_committed} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end
  end

  # Threat model: a tenant job runs inside the same Kata guest as the poller,
  # metrics and shell sidecars, and can reach guest root through the privileged
  # dind sidecar, so assume it reads the Pod's projected dispatch token. The
  # token is pool-scoped, so its one cross-tenant use is claiming another
  # account's queued job. These tests hand the attacker that token and replay
  # it after its own dispatch, with the Pod's labels kept in an Agent so the
  # replay sees exactly what the first dispatch wrote to the Pod.
  describe "dispatch_for_sa/2 replay of a leaked dispatch token" do
    setup do
      {:ok, pod_labels} = Agent.start_link(fn -> %{} end)
      attacker = account_fixture()
      victim = account_fixture()
      %{pod_labels: pod_labels, attacker: attacker, victim: victim}
    end

    test "refuses the replay through the account label the first dispatch wrote", %{
      pod_labels: pod_labels,
      attacker: attacker,
      victim: victim
    } do
      stub_dispatch_path(attacker, candidate_with_label(attacker, "tuist-default"), self())
      record_pod_label_patches(pod_labels)

      assert {:ok, %{account: %{id: attacker_id}}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert attacker_id == attacker.id
      assert Agent.get(pod_labels, & &1)["tuist.dev/runner-account"] == Integer.to_string(attacker.id)

      # The replay: the same SA token, now in the tenant's hands, while a
      # victim's job is queued on the pool. The Pod is read back with the
      # labels the first dispatch wrote.
      test_pid = self()
      victim_job = candidate_with_label(victim, "tuist-default", workflow_job_id: 90_002)

      stub(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      stub(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, put_in(pod_with_image("pod-1", "img"), ["metadata", "labels"], Agent.get(pod_labels, & &1))}
      end)

      stub(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)

      stub(Jobs, :pick_queued_top_k, fn "fleet-a", _, _, _, _ ->
        send(test_pid, :victim_job_offered)
        {:ok, [victim_job]}
      end)

      stub(Claims, :attempt, fn job_id, _account_id, _fleet, _pod, _resources, _site ->
        send(test_pid, {:claim_attempted, job_id})
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      assert {:error, :pod_committed} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      refute_received :victim_job_offered
      refute_received {:claim_attempted, _}
    end

    test "refuses the replay even when the commit label was never written and the claim is gone", %{
      attacker: attacker,
      victim: victim
    } do
      # The label is stamped best effort, so an apiserver failure during the
      # first dispatch leaves the Pod looking uncommitted. stub_dispatch_path/4
      # stubs Claims.attempt/6, so no claim row is left either: the state once
      # the attacker's job completed and Claims.complete/1 deleted the claim,
      # while the Pod's ServiceAccount, and so the token, still exists.
      stub_dispatch_path(attacker, candidate_with_label(attacker, "tuist-default"), self())
      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:error, :unavailable} end)

      assert {:ok, %{account: %{id: attacker_id}}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert attacker_id == attacker.id
      refute Repo.get(Claim, "pod-1")

      test_pid = self()
      victim_job = candidate_with_label(victim, "tuist-default", workflow_job_id: 90_002)

      stub(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      stub(K8sClient, :get_pod, fn "tuist-runners", "pod-1" -> {:ok, pod_with_image("pod-1", "img")} end)
      stub(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      stub(Jobs, :pick_queued_top_k, fn "fleet-a", _, _, _, _ -> {:ok, [victim_job]} end)

      # The replay reaches the real claim, which decides from Postgres alone.
      stub(Claims, :attempt, fn job_id, account_id, fleet, pod, resources, site ->
        Mimic.call_original(Claims, :attempt, [job_id, account_id, fleet, pod, resources, site])
      end)

      stub(Jobs, :record_claimed, fn candidate, _pod, _claimed_at ->
        send(test_pid, {:claimed, candidate.workflow_job_id})
        {:error, :completed}
      end)

      result = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      refute_received {:claimed, _}
      assert {:error, :pod_committed} = result
      refute Repo.get(Claim, "pod-1")
    end

    test "a dispatch that fails after the mint records nothing, so the Pod can poll again", %{attacker: account} do
      stub_dispatch_path(account, candidate_with_label(account, "tuist-default"), self(), record_running_raises: true)
      test_pid = self()

      stub(Claims, :release, fn workflow_job_id, _claimed_at, _reason ->
        send(test_pid, {:released, workflow_job_id})
        :ok
      end)

      assert {:error, :record_running_failed} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert_received {:released, 90_001}
      refute Repo.get(PodDispatch, "pod-1")
    end

    test "withholds the credential and releases the claim when the record cannot be written", %{attacker: account} do
      stub_dispatch_path(account, candidate_with_label(account, "tuist-default"), self())
      test_pid = self()

      stub(Claims, :record_dispatch, fn "pod-1", _account_id, 90_001 -> {:error, :pod_dispatch_not_recorded} end)

      stub(Claims, :release, fn workflow_job_id, _claimed_at, _reason ->
        send(test_pid, {:released, workflow_job_id})
        :ok
      end)

      assert {:error, :pod_dispatch_not_recorded} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert_received {:released, 90_001}
    end
  end

  defp record_pod_label_patches(pod_labels) do
    stub(K8sClient, :patch_pod, fn "tuist-runners", "pod-1", %{"metadata" => %{"labels" => labels}} ->
      Agent.update(pod_labels, &Map.merge(&1, labels))
      {:ok, %{}}
    end)
  end

  describe "dispatch_for_sa/2 dispatch-label carry-through" do
    # The candidate the claim path serves. `requested_dispatch_label`
    # is the only field these tests vary — everything else is just
    # enough to satisfy `serve_claim/5` + `RunnerSessions.open/1`.
    defp candidate_with_label(account, requested_dispatch_label, opts \\ []) do
      workflow_job_id = Keyword.get(opts, :workflow_job_id, 90_001)

      %{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "fleet-a",
        repository: Keyword.get(opts, :repository, "acme/cli"),
        workflow_run_id: workflow_job_id * 10,
        run_attempt: 1,
        workflow_name: "CI",
        job_name: "build",
        head_branch: "main",
        head_sha: "deadbeef",
        platform: Keyword.get(opts, :platform, "linux"),
        vcpus: Keyword.get(opts, :vcpus, 4),
        memory_gb: Keyword.get(opts, :memory_gb, 16),
        requested_dispatch_label: requested_dispatch_label,
        enqueued_at: DateTime.utc_now()
      }
    end

    # Stub every collaborator `dispatch_for_sa/2` touches except the
    # JIT mint, whose `labels` the caller asserts on. The PG-backed
    # `RunnerSessions.open/1` and `Accounts.get_account_by_id/1` run
    # for real against the sandboxed repo.
    defp stub_dispatch_path(account, candidate, test_pid, opts \\ []) do
      pod_name = Keyword.get(opts, :pod_name, "pod-1")
      workflow_job_id = candidate.workflow_job_id
      resources = Keyword.get(opts, :resources, %{platform: :linux, vcpus: 4, memory_gb: 16})
      runner_name_prefix = Keyword.get(opts, :runner_name_prefix, String.slice(pod_name, 0, 55))

      pool_summary =
        Keyword.get(opts, :pool_summary, %{
          dispatch_label: "shape-linux-4vcpu-16gb",
          runner_labels: ["self-hosted", "Linux", "X64"]
        })

      node_name = Keyword.get(opts, :node_name)
      site = Keyword.get(opts, :site)
      image = "ghcr.io/tuist/tuist-runner@sha256:current"

      # check_not_stale fetches the Pod first (to reject committed Pods), so the
      # Pod is always read. It carries no account label, so it is not committed.
      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, image, node_name: node_name)}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      if node_name do
        # Image-match path so the staleness check reads the Pod's spec.nodeName
        # and threads it into the affinity scoring.
        expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
          {:ok, pool_with_image(image)}
        end)
      else
        # Missing RunnerPool downgrades the stale-image check to the Pod's node
        # (nil here, since this Pod has no spec.nodeName) — no affinity.
        expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
          {:error, :not_found}
        end)
      end

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k ->
        {:ok, [candidate]}
      end)

      expect(Claims, :attempt, fn ^workflow_job_id, _account_id, "fleet-a", ^pod_name, claimed_resources, ^site ->
        assert claimed_resources == resources
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      expect(Jobs, :record_claimed, fn ^candidate, ^pod_name, _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" -> {:ok, pool_summary} end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      stub(VCS, :get_github_app_installation_for_account, fn account_id ->
        assert account_id == account.id
        {:ok, %{installation_id: 42, client_url: "https://github.com"}}
      end)

      # Trust check: default to a same-repo (trusted) run so the cache path runs.
      # Fork/fail-closed cases override this stub in their own tests.
      stub(GitHubClient, :get_workflow_run, fn %{repository_full_handle: repo} ->
        {:ok, %{"head_repository" => %{"full_name" => repo}, "repository" => %{"full_name" => repo}}}
      end)

      if Keyword.get(opts, :github_jit, true) do
        expect(GitHubClient, :generate_jit_config, fn _installation, login, %{labels: labels, name: runner_name} ->
          send(test_pid, {:jit_labels, labels})
          send(test_pid, {:jit_runner_name, runner_name})
          send(test_pid, {:jit_login, login})
          {:ok, %{encoded_jit_config: "jit-blob", runner_name: runner_name}}
        end)
      end

      expect(Claims, :mark_running, fn ^workflow_job_id, runner_name, _claimed_at ->
        assert String.starts_with?(runner_name, runner_name_prefix)
        assert byte_size(runner_name) <= 64
        :ok
      end)

      expect(Jobs, :record_running, fn ^workflow_job_id, runner_name ->
        assert String.starts_with?(runner_name, runner_name_prefix)
        assert byte_size(runner_name) <= 64
        if Keyword.get(opts, :record_running_raises, false), do: raise("ClickHouse unavailable")
        :ok
      end)
    end

    defp stub_mint_failure_then_success(
           failed_account,
           failed_candidate,
           eligible_account,
           eligible_candidate,
           mint_error,
           exclusion_scope
         ) do
      pod_name = "pod-1"
      first_claimed_at = DateTime.utc_now()
      second_claimed_at = DateTime.add(first_claimed_at, 1, :microsecond)

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [failed_candidate]} end)

      expect(Claims, :attempt, fn workflow_job_id, account_id, "fleet-a", ^pod_name, _resources, nil ->
        assert workflow_job_id == failed_candidate.workflow_job_id
        assert account_id == failed_account.id
        {:ok, %{claimed_at: first_claimed_at}}
      end)

      expect(Jobs, :record_claimed, fn candidate, ^pod_name, ^first_claimed_at ->
        assert candidate == failed_candidate
        :ok
      end)

      expect(Dispatch, :pool_summary_by_name, 2, fn "fleet-a" ->
        {:ok, %{dispatch_label: "shape-linux-4vcpu-16gb", runner_labels: ["self-hosted", "Linux", "X64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _namespace, _pod, _patch -> {:ok, %{}} end)

      stub(VCS, :get_github_app_installation_for_account, fn _account_id ->
        {:ok, %{installation_id: 42, client_url: "https://github.com"}}
      end)

      expect(GitHubClient, :generate_jit_config, fn _installation, _login, attrs ->
        assert attrs.repository_full_handle == failed_candidate.repository
        mint_error
      end)

      expect(Claims, :release, fn workflow_job_id, ^first_claimed_at, _reason ->
        assert workflow_job_id == failed_candidate.workflow_job_id
        :ok
      end)

      case exclusion_scope do
        :account ->
          expect(Jobs, :pick_queued_top_k, fn "fleet-a", excluded_account_ids, [], [], _k ->
            assert excluded_account_ids == [failed_account.id]
            {:ok, [eligible_candidate]}
          end)

        :repository ->
          expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], excluded_repositories, [], _k ->
            assert excluded_repositories == [failed_candidate.repository]
            {:ok, [eligible_candidate]}
          end)

        :workflow_job ->
          expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], excluded_workflow_job_ids, _k ->
            assert excluded_workflow_job_ids == [failed_candidate.workflow_job_id]
            {:ok, [eligible_candidate]}
          end)
      end

      expect(Claims, :attempt, fn workflow_job_id, account_id, "fleet-a", ^pod_name, _resources, nil ->
        assert workflow_job_id == eligible_candidate.workflow_job_id
        assert account_id == eligible_account.id
        {:ok, %{claimed_at: second_claimed_at}}
      end)

      expect(Jobs, :record_claimed, fn candidate, ^pod_name, ^second_claimed_at ->
        assert candidate == eligible_candidate
        :ok
      end)

      expect(GitHubClient, :generate_jit_config, fn _installation, _login, attrs ->
        assert attrs.repository_full_handle == eligible_candidate.repository
        {:ok, %{encoded_jit_config: "jit-blob", runner_name: attrs.name}}
      end)

      expect(Claims, :mark_running, fn workflow_job_id, _runner_name, _claimed_at ->
        assert workflow_job_id == eligible_candidate.workflow_job_id
        :ok
      end)

      expect(Jobs, :record_running, fn workflow_job_id, _runner_name ->
        assert workflow_job_id == eligible_candidate.workflow_job_id
        :ok
      end)

      stub(GitHubClient, :get_workflow_run, fn %{repository_full_handle: repository} ->
        {:ok, %{"head_repository" => %{"full_name" => repository}, "repository" => %{"full_name" => repository}}}
      end)
    end

    test "stamps the candidate's requested_dispatch_label on the minted JIT" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert String.starts_with?(runner_name, "pod-1-")
      assert byte_size(runner_name) <= 64

      assert_receive {:jit_labels, labels}
      # The customer's profile label wins; the pool's internal
      # dispatchLabel must NOT leak onto the runner or GitHub never
      # binds the job to `runs-on: tuist-default`.
      assert "tuist-default" in labels
      refute "shape-linux-4vcpu-16gb" in labels
    end

    test "switches a warm Pod to the job's account image before it gets the credential" do
      account = account_fixture()
      image = "ghcr.io/acme/ci@sha256:#{String.duplicate("e5", 32)}"
      candidate = account |> candidate_with_label("tuist-default") |> Map.put(:runner_image, image)
      test_pid = self()
      stub_dispatch_path(account, candidate, test_pid)

      stub(K8sClient, :patch_pod, fn "tuist-runners", "pod-1", patch ->
        if patch["spec"], do: send(test_pid, {:switched, patch})
        {:ok, %{}}
      end)

      assert {:ok, _result} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:switched,
                      %{
                        "metadata" => %{"annotations" => %{"tuist.dev/switched-image" => ^image}},
                        "spec" => %{"containers" => [%{"name" => "runner", "image" => ^image}]}
                      }}

      assert %{image: ^image} =
               Repo.get_by!(RunnerSession, workflow_job_id: candidate.workflow_job_id)
    end

    test "hands the job back when the Pod's image cannot be switched" do
      account = account_fixture()
      image = "ghcr.io/acme/ci@sha256:#{String.duplicate("e5", 32)}"
      candidate = account |> candidate_with_label("tuist-default") |> Map.put(:runner_image, image)
      workflow_job_id = candidate.workflow_job_id

      stub(K8sClient, :get_pod, fn _, _ -> {:ok, pod_with_image("pod-1", "ghcr.io/tuist/r@sha256:current")} end)
      stub(K8sClient, :get_service_account, fn _, _ -> {:ok, sa_with_pool_label("pod-1", "fleet-a")} end)
      stub(K8sClient, :get_runner_pool, fn _, _ -> {:error, :not_found} end)
      stub(Jobs, :pick_queued_top_k, fn _, _, _, _, _ -> {:ok, [candidate]} end)
      stub(Claims, :attempt, fn _, _, _, _, _, _ -> {:ok, %{claimed_at: DateTime.utc_now()}} end)
      stub(Jobs, :record_claimed, fn _, _, _ -> :ok end)

      stub(Dispatch, :pool_summary_by_name, fn _ ->
        {:ok, %{dispatch_label: "shape-linux-4vcpu-16gb", runner_labels: ["self-hosted"]}}
      end)

      stub(VCS, :get_github_app_installation_for_account, fn _ ->
        {:ok, %{installation_id: 42, client_url: "https://github.com"}}
      end)

      stub(GitHubClient, :generate_jit_config, fn _, _, %{name: name} ->
        {:ok, %{encoded_jit_config: "jit-blob", runner_name: name}}
      end)

      stub(K8sClient, :patch_pod, fn _, _, patch -> if patch["spec"], do: {:error, :timeout}, else: {:ok, %{}} end)
      reject(&Claims.mark_running/3)
      expect(Claims, :release, fn ^workflow_job_id, _claimed_at, "dispatch_failed" -> :ok end)

      assert {:error, :image_switch_failed} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "stamps only the account label on a macOS Pod once the dispatch commits" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      test_pid = self()
      stub_dispatch_path(account, candidate, test_pid)
      stub(Catalog, :fleet_platform, fn _ -> :macos end)
      stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant-token" end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, patch ->
        send(test_pid, {:patched, get_in(patch, ["metadata", "labels"])})
        {:ok, %{}}
      end)

      account_label = Integer.to_string(account.id)
      assert {:ok, result} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert result.cache_signing_grant == "signed-grant-token"
      refute Map.has_key?(result, :volume_head)
      assert_receive {:patched, %{"tuist.dev/runner-account" => ^account_label} = labels}
      assert labels == %{"tuist.dev/runner-account" => account_label}
    end

    test "includes the minted cache signing grant in the dispatch result" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      expect(CacheGrant, :mint, fn account_id, opts ->
        assert Keyword.has_key?(opts, :site)
        assert Keyword.has_key?(opts, :platform)
        assert account_id == account.id
        "signed-grant-token"
      end)

      assert {:ok, %{cache_signing_grant: "signed-grant-token"} = result} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1")

      refute Map.has_key?(result, :volume_head)
    end

    test "signs the storage site of the actual Linux node, ignoring guest claims" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "linux-storage-node")
      stub(Catalog, :fleet_platform, fn _ -> :linux end)

      expect(K8sClient, :get_node, fn "linux-storage-node", _ ->
        {:ok,
         %{
           "metadata" => %{
             "labels" => %{
               "node.cluster.x-k8s.io/shard-storage-site" => "gra",
               "tuist.dev/private-network" => "pn-2024093"
             }
           }
         }}
      end)

      expect(CacheGrant, :mint, fn id, opts ->
        assert id == account.id
        assert opts == [site: "gra", platform: :linux]
        "signed-grant"
      end)

      assert {:ok, %{cache_signing_grant: "signed-grant"}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1", %{site: "attacker"})
    end

    test "stages no grant for a Linux runner that asks for its executed job's grant" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())
      stub(Catalog, :fleet_platform, fn _ -> :linux end)
      stub(Tuist.Environment, :runner_cache_volumes_enabled?, fn :linux -> true end)
      reject(&CacheGrant.mint/2)

      # GitHub may run another job on this runner, so the claimed job's trust
      # says nothing about the job the grant would reach.
      assert {:ok, %{cache_signing_grant: nil}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1", %{execution_grant: true})
    end

    test "still stages the grant where no cache agent could hand one out" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())
      stub(Catalog, :fleet_platform, fn _ -> :linux end)
      stub(Tuist.Environment, :runner_cache_volumes_enabled?, fn :linux -> false end)
      stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant" end)

      assert {:ok, %{cache_signing_grant: "signed-grant"}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1", %{execution_grant: true})
    end

    test "withholds the cache signing grant from an untrusted fork job" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      test_pid = self()
      stub_dispatch_path(account, candidate, test_pid)

      # Fork: the run's head repository differs from the base repository.
      stub(GitHubClient, :get_workflow_run, fn %{repository_full_handle: repo} ->
        {:ok, %{"head_repository" => %{"full_name" => "attacker/#{repo}"}, "repository" => %{"full_name" => repo}}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, patch ->
        send(test_pid, {:patched, get_in(patch, ["metadata", "labels"])})
        {:ok, %{}}
      end)

      reject(&CacheGrant.mint/2)

      assert {:ok, result} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert result.cache_signing_grant == nil
      refute Map.has_key?(result, :volume_head)
      assert_receive {:patched, %{"tuist.dev/runner-account" => _} = labels}
      refute Map.has_key?(labels, "tuist.dev/runner-cache-untrusted")
    end

    # GitHub's API is stubbed to give the opposite answer where the stored run
    # should decide. The check rescues every error, so a call is reported by
    # message rather than rejected.
    for {name, stored, api_head, asks_github?, trusted?} <- [
          {"trusts a stored same-repository run without asking GitHub", %{}, "attacker/app", false, true},
          {"refuses a stored fork run without asking GitHub", %{"head_repository" => %{"id" => 999}}, "acme/app", false,
           false},
          {"asks GitHub when the stored run names no head repository", %{"head_repository" => %{"id" => nil}}, "acme/app",
           true, true},
          {"asks GitHub when the stored run is of another repository",
           %{"repository" => %{"id" => 123, "full_name" => "acme/other"}}, "attacker/app", true, false},
          {"asks GitHub when only another attempt of the run is stored", %{"run_attempt" => 1}, "attacker/app", true,
           false}
        ] do
      test name do
        account = account_fixture()
        test_pid = self()

        candidate =
          account
          |> candidate_with_label("tuist-default")
          |> Map.merge(%{repository: "acme/app", workflow_run_id: 7_001, run_attempt: 2})

        stub_dispatch_path(account, candidate, test_pid)

        run =
          Map.merge(
            %{
              "run_attempt" => 2,
              "head_repository" => %{"id" => 123},
              "repository" => %{"id" => 123, "full_name" => "acme/app"}
            },
            unquote(Macro.escape(stored))
          )

        Repo.insert!(%WorkflowRun{
          account_id: account.id,
          workflow_run_id: 7_001,
          run_attempt: run["run_attempt"],
          run: run
        })

        stub(GitHubClient, :get_workflow_run, fn %{run_id: 7_001} ->
          send(test_pid, :asked_github)

          {:ok, %{"head_repository" => %{"full_name" => unquote(api_head)}, "repository" => %{"full_name" => "acme/app"}}}
        end)

        stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant" end)

        assert {:ok, %{cache_signing_grant: grant}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
        assert grant == if(unquote(trusted?), do: "signed-grant")
        if unquote(asks_github?), do: assert_received(:asked_github), else: refute_received(:asked_github)
      end
    end

    # GitHub names the repository as a merge group's head even when the group
    # builds a fork's pull request; only the queued pull requests tell.
    for {name, stored?, head_repository, grant} <- [
          {"gives the repository's own merge queue the grant", true, 123, "signed-grant"},
          {"withholds the grant from a merge queue that holds a fork's pull request", true, 456, nil},
          {"withholds the grant from a fork's queued pull request when only GitHub's API has the run", false, 456, nil},
          {"withholds the grant from a merge queue it can't read", true, :unavailable, nil}
        ] do
      test name do
        account = account_fixture()
        parent = String.duplicate("b", 40)
        queue_ref = "gh-readonly-queue/main/pr-7-#{parent}"

        candidate =
          account
          |> candidate_with_label("tuist-default")
          |> Map.merge(%{
            provider: "github",
            repository: "acme/app",
            workflow_run_id: 7_001,
            run_attempt: 2,
            head_branch: queue_ref
          })

        stub_dispatch_path(account, candidate, self())
        repository = %{"id" => 123, "full_name" => "acme/app", "default_branch" => "main"}

        run = %{
          "id" => 7_001,
          "run_attempt" => 2,
          "event" => "merge_group",
          "head_branch" => queue_ref,
          "head_repository" => %{"id" => 123, "full_name" => "acme/app"},
          "repository" => repository
        }

        if unquote(stored?) do
          Repo.insert!(%WorkflowRun{account_id: account.id, workflow_run_id: 7_001, run_attempt: 2, run: run})
        end

        stub(GitHubClient, :get_workflow_run, fn %{run_id: 7_001} -> {:ok, run} end)
        stub(GitHubClient, :get_repository, fn _, "acme/app" -> {:ok, repository} end)
        stub(GitHubClient, :compare_commits, fn %{base: ^parent, head: "main"} -> {:ok, %{"status" => "ahead"}} end)

        stub(GitHubClient, :get_pull_request, fn %{pr_number: 7} ->
          case unquote(head_repository) do
            :unavailable -> {:error, :server_error}
            id -> {:ok, %{"head" => %{"repo" => %{"id" => id}}}}
          end
        end)

        stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant" end)

        log =
          capture_log(fn ->
            assert {:ok, %{cache_signing_grant: grant}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
            assert grant == unquote(grant)
          end)

        assert log =~ "refused for run 7001 of acme/app: merge_queue_" == (unquote(grant) == nil)
      end
    end

    test "gives a Bitrise build the cache signing grant" do
      account = account_fixture()
      candidate = account |> candidate_with_label("tuist-default") |> Map.put(:provider, "bitrise")
      stub_dispatch_path(account, candidate, self(), github_jit: false)

      stub(Tuist.Runners.Bitrise, :mint_acquisition, fn _account_id, _workflow_job_id ->
        {:ok, %{intro_secret: "intro", report_token: "report"}}
      end)

      expect(CacheGrant, :mint, fn account_id, _opts ->
        assert account_id == account.id
        "signed-grant-token"
      end)

      assert {:ok, %{cache_signing_grant: "signed-grant-token"}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "records the image the Pod ran on its billing session" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      assert {:ok, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert %RunnerSession{image: "ghcr.io/tuist/tuist-runner@sha256:current"} =
               Repo.get_by!(RunnerSession, pod_name: "pod-1")
    end

    test "treats a job as untrusted (cold) when the workflow-run lookup fails, fail-closed" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      stub(GitHubClient, :get_workflow_run, fn _ -> {:error, "boom"} end)
      reject(&CacheGrant.mint/2)

      assert {:ok, result} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert result.cache_signing_grant == nil
      refute Map.has_key?(result, :volume_head)
    end

    test "threads the polling node's identity into the residency lookup" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      test_pid = self()
      stub_dispatch_path(account, candidate, test_pid, node_name: "mac-07")

      # Residency scoring is macOS-only (only the Mac fleet holds cache
      # masters), so the fleet must resolve to :macos for it to run at all.
      stub(Catalog, :fleet_platform, fn _ -> :macos end)

      # The node name is what the residency lookup keys on: without it reaching
      # the policy, every host would be scored against the same (empty) answer.
      expect(VolumeAffinities, :select_candidate, fn [^candidate], "mac-07", opts ->
        send(test_pid, {:select_opts, opts})
        {candidate, :head_resident}
      end)

      assert {:ok, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:select_opts, opts}
      assert Keyword.fetch!(opts, :tolerance_seconds) > 0
    end

    test "serves the head unreordered when the host advertises no cache masters" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      test_pid = self()
      stub_dispatch_path(account, candidate, test_pid, node_name: "mac-07")

      stub(Catalog, :fleet_platform, fn _ -> :macos end)
      stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      # A macOS host with cache volumes off publishes no cache volume labels.
      # The platform gate alone cannot tell that apart from a host full of
      # masters, so residency has to:
      # nothing is resident, nothing is reordered, the head goes out.
      stub(K8sClient, :get_node, fn "mac-07" ->
        {:ok, %{"metadata" => %{"labels" => %{"tuist.dev/runtime" => "tart"}}}}
      end)

      assert {:ok, %{workflow_job_id: 90_001}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "dispatches without a preference when the Node read fails" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "mac-07")

      stub(Catalog, :fleet_platform, fn _ -> :macos end)
      stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      # Residency is an optimization input read before the claim, so a bad
      # apiserver must cost warmth, not dispatch: letting this escape would 500
      # every poll on the fleet for as long as the read keeps failing.
      stub(K8sClient, :get_node, fn _ -> raise "apiserver unreachable" end)

      assert {:ok, %{workflow_job_id: 90_001}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "emits the affinity outcome once, only after the dispatch commits" do
      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_affinity(),
          fn _name, measurements, metadata, _ -> send(test_pid, {:affinity, measurements, metadata}) end,
          nil
        )

      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "mac-07")

      stub(Catalog, :fleet_platform, fn _ -> :macos end)
      stub(VolumeAffinities, :select_candidate, fn [c], _node, _opts -> {c, :resident} end)

      assert {:ok, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:affinity, %{count: 1}, %{outcome: "resident", fleet: "fleet-a"}}, 500
      # One served job, one outcome. Scoring runs again on every claim retry
      # (lost race, account at its cap), so emitting per scoring pass would give
      # this metric a different denominator than the host's one-materialize-
      # per-job counter it is meant to be read against.
      refute_receive {:affinity, _, _}, 50
    end

    test "reports an untrusted job's placement by its residency" do
      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_affinity(),
          fn _name, _measurements, metadata, _ -> send(test_pid, {:affinity, metadata}) end,
          nil
        )

      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "mac-07")

      stub(Catalog, :fleet_platform, fn _ -> :macos end)
      stub(VolumeAffinities, :select_candidate, fn [c], _node, _opts -> {c, :resident} end)

      stub(GitHubClient, :get_workflow_run, fn %{repository_full_handle: repo} ->
        {:ok, %{"head_repository" => %{"full_name" => "attacker/#{repo}"}, "repository" => %{"full_name" => repo}}}
      end)

      assert {:ok, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:affinity, %{outcome: "resident"}}, 500
    end

    test "emits no affinity outcome for a volumeless fleet" do
      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_affinity(),
          fn _name, _measurements, metadata, _ -> send(test_pid, {:affinity, metadata}) end,
          nil
        )

      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "other-01")

      # A fleet of no runner platform holds no cache volume, so it is never
      # scored and never reads a Node; the plain oldest-queued head is dispatched.
      stub(Catalog, :fleet_platform, fn _ -> nil end)
      reject(&VolumeAffinities.select_candidate/3)
      reject(&K8sClient.get_node/1)

      assert {:ok, %{workflow_job_id: 90_001}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      refute_receive {:affinity, _}, 50
    end

    test "scores a Linux fleet for the custom volumes its hosts hold" do
      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_affinity(),
          fn _name, _measurements, metadata, _ -> send(test_pid, {:affinity, metadata}) end,
          nil
        )

      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self(), node_name: "linux-01")

      stub(Catalog, :fleet_platform, fn _ -> :linux end)
      stub(VolumeAffinities, :select_candidate, fn [c], "linux-01", _opts -> {c, :resident} end)

      assert {:ok, %{workflow_job_id: 90_001}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert_receive {:affinity, %{outcome: "resident"}}, 500
    end

    test "registers the runner under the repo's GitHub org login, not the Tuist account handle" do
      account = account_fixture()
      # The Tuist handle differs from the GitHub org that owns the repo.
      # The org-scoped JIT endpoint must be hit with the GitHub org login
      # (repo owner), or GitHub 404s and the job churns.
      candidate =
        account
        |> candidate_with_label("tuist-default")
        |> Map.put(:repository, "octo-github-org/mobile-app")

      stub_dispatch_path(account, candidate, self())

      assert {:ok, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:jit_login, "octo-github-org"}
      refute account.name == "octo-github-org"
    end

    test "keeps generated GitHub runner names within the API limit" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      pod_name = "tuist-tuist-runner-pool-linux-ubuntu-22-04-runner-01234567"
      stub_dispatch_path(account, candidate, self(), pod_name: pod_name)

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", pod_name)

      assert_receive {:jit_runner_name, ^runner_name}
      assert byte_size(runner_name) == 64
      assert runner_name =~ ~r/-[0-9a-f]{8}$/
      assert runner_name != pod_name
    end

    test "names a catalog macOS runner after the guest's macOS version, the pool's Xcode version and the shape, and hands the guest that Xcode" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", platform: "macos", vcpus: 6, memory_gb: 14)
      pod_name = "tuist-tuist-runner-pool-macos-ber1-27-0-runner-aea5f25e"

      stub_dispatch_path(account, candidate, self(),
        pod_name: pod_name,
        resources: %{platform: :macos, vcpus: 6, memory_gb: 14},
        runner_name_prefix: "tuist-macos-26.6-xcode-27.0-6vcpu-14gb-",
        pool_summary: %{
          dispatch_label: "shape-macos-ber1-27-0",
          runner_labels: ["self-hosted", "macOS", "ARM64"],
          xcode_version: "27.0"
        }
      )

      assert {:ok, %{runner_name: runner_name, xcode_version: "27.0"}} =
               Runners.dispatch_for_sa("tuist-runners", pod_name, %{os_version: "26.6"})

      assert_receive {:jit_runner_name, ^runner_name}
      assert runner_name =~ ~r/\Atuist-macos-26\.6-xcode-27\.0-6vcpu-14gb-[0-9a-f]{12}\z/
    end

    test "hands the guest the job's profile Xcode, not the pool's, so a pool serving several Xcodes runs each job on its own" do
      account = account_fixture()

      Repo.insert!(%Profile{
        account_id: account.id,
        name: "pinned-27-1",
        platform: :macos,
        xcode_version: "27.1",
        vcpus: 6,
        memory_gb: 14
      })

      candidate =
        candidate_with_label(account, Profile.prefix() <> "pinned-27-1", platform: "macos", vcpus: 6, memory_gb: 14)

      stub_dispatch_path(account, candidate, self(),
        resources: %{platform: :macos, vcpus: 6, memory_gb: 14},
        runner_name_prefix: "tuist-macos-xcode-27.2-6vcpu-14gb-",
        pool_summary: %{
          dispatch_label: "shape-macos-27-2",
          runner_labels: ["self-hosted", "macOS", "ARM64"],
          xcode_version: "27.2"
        }
      )

      assert {:ok, %{xcode_version: "27.1"}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "leaves the macOS version out of the name when the guest reports none" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", platform: "macos", vcpus: 12, memory_gb: 28)

      stub_dispatch_path(account, candidate, self(),
        resources: %{platform: :macos, vcpus: 12, memory_gb: 28},
        runner_name_prefix: "tuist-macos-xcode-27.2-beta-12vcpu-28gb-",
        pool_summary: %{
          dispatch_label: "shape-macos-27-2-beta-12vcpu-28gb",
          runner_labels: ["self-hosted", "macOS", "ARM64"],
          xcode_version: "27.2-beta"
        }
      )

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert runner_name =~ ~r/\Atuist-macos-xcode-27\.2-beta-12vcpu-28gb-[0-9a-f]{12}\z/
    end

    test "keeps the Pod name for a macOS pool that runs no catalog Xcode" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", platform: "macos", vcpus: 6, memory_gb: 14)

      stub_dispatch_path(account, candidate, self(),
        resources: %{platform: :macos, vcpus: 6, memory_gb: 14},
        pool_summary: %{
          dispatch_label: "tuist-ber1-smoke",
          runner_labels: ["self-hosted", "macOS", "ARM64"],
          xcode_version: nil
        }
      )

      assert {:ok, %{runner_name: runner_name, xcode_version: nil}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1", %{os_version: "26.6"})

      assert runner_name =~ ~r/\Apod-1-[0-9a-f]{8}\z/
    end

    test "a rack runner claims at its Node's site and hands out that site's runner cache" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", platform: "macos", vcpus: 6, memory_gb: 14)
      node_name = "larch-runner-#{System.unique_integer([:positive])}"
      stub(Tuist.Environment, :runners_site_pools, fn -> %{"fleet-a" => %{site: "ber1", platform: :macos}} end)

      expect(K8sClient, :get_node, fn ^node_name, _opts ->
        {:ok, %{"metadata" => %{"labels" => %{"node.cluster.x-k8s.io/rack-site" => "larch"}}}}
      end)

      stub_dispatch_path(account, candidate, self(),
        node_name: node_name,
        site: "larch",
        resources: %{platform: :macos, vcpus: 6, memory_gb: 14}
      )

      assert {:ok, %{fleet_site: "larch"}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "a rack runner on a Node without a site label claims at its pool's site" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", platform: "macos", vcpus: 6, memory_gb: 14)
      node_name = "ber1-runner-#{System.unique_integer([:positive])}"
      stub(Tuist.Environment, :runners_site_pools, fn -> %{"fleet-a" => %{site: "ber1", platform: :macos}} end)
      expect(K8sClient, :get_node, fn ^node_name, _opts -> {:ok, %{"metadata" => %{"labels" => %{}}}} end)

      stub_dispatch_path(account, candidate, self(),
        node_name: node_name,
        site: "ber1",
        resources: %{platform: :macos, vcpus: 6, memory_gb: 14}
      )

      assert {:ok, %{fleet_site: "ber1"}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "falls back to the pool dispatchLabel when the candidate has no requested label (legacy row)" do
      account = account_fixture()
      candidate = candidate_with_label(account, "")
      stub_dispatch_path(account, candidate, self())

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert String.starts_with?(runner_name, "pod-1-")

      assert_receive {:jit_labels, labels}
      assert "shape-linux-4vcpu-16gb" in labels
      assert "tuist-env-test" in labels
    end

    test "tries the next queued job after losing a claim race" do
      account = account_fixture()
      stale_candidate = candidate_with_label(account, "tuist-default", workflow_job_id: 90_001)
      candidate = candidate_with_label(account, "tuist-default", workflow_job_id: 90_002)
      pod_name = "pod-1"
      test_pid = self()

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      # check_not_stale fetches the (uncommitted) Pod first, then the pool.
      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, "img")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [stale_candidate]} end)

      expect(Claims, :attempt, fn 90_001, _account_id, "fleet-a", ^pod_name, _resources, nil ->
        {:error, :lost_race}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [90_001], _k -> {:ok, [candidate]} end)

      expect(Claims, :attempt, fn 90_002, _account_id, "fleet-a", ^pod_name, _resources, nil ->
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      expect(Jobs, :record_claimed, fn ^candidate, ^pod_name, _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "shape-linux-4vcpu-16gb", runner_labels: ["self-hosted", "Linux", "X64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      stub(VCS, :get_github_app_installation_for_account, fn account_id ->
        assert account_id == account.id
        {:ok, %{installation_id: 42, client_url: "https://github.com"}}
      end)

      expect(GitHubClient, :generate_jit_config, fn _installation, _login, %{labels: labels, name: runner_name} ->
        send(test_pid, {:jit_labels, labels})
        {:ok, %{encoded_jit_config: "jit-blob", runner_name: runner_name}}
      end)

      expect(Claims, :mark_running, fn 90_002, runner_name, _claimed_at ->
        assert String.starts_with?(runner_name, pod_name)
        :ok
      end)

      expect(Jobs, :record_running, fn 90_002, runner_name ->
        assert String.starts_with?(runner_name, pod_name)
        :ok
      end)

      assert {:ok, %{workflow_job_id: 90_002}} = Runners.dispatch_for_sa("tuist-runners", pod_name)
      assert_receive {:jit_labels, labels}
      assert "tuist-default" in labels
    end

    test "skips an account whose GitHub App permission prevents minting and dispatches other work" do
      failed_account = account_fixture()
      eligible_account = account_fixture()
      failed_candidate = candidate_with_label(failed_account, "tuist-default", workflow_job_id: 90_101)
      eligible_candidate = candidate_with_label(eligible_account, "tuist-default", workflow_job_id: 90_102)

      stub_mint_failure_then_success(
        failed_account,
        failed_candidate,
        eligible_account,
        eligible_candidate,
        {:error, {:repository_administration_permission_required, 403, %{"message" => "Forbidden"}}},
        :account
      )

      assert {:ok, %{workflow_job_id: 90_102}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      # The failed mint released its claim and the same poll carried on, so the
      # Pod is recorded for the job whose credential it received, not before.
      assert %PodDispatch{workflow_job_id: 90_102, account_id: account_id} = Repo.get(PodDispatch, "pod-1")
      assert account_id == eligible_account.id
    end

    test "holds an account whose GitHub App permission prevents minting instead of re-claiming it on the next poll" do
      failed_account = account_fixture()
      eligible_account = account_fixture()
      failed_candidate = candidate_with_label(failed_account, "tuist-default", workflow_job_id: 90_111)
      eligible_candidate = candidate_with_label(eligible_account, "tuist-default", workflow_job_id: 90_112)

      stub_mint_failure_then_success(
        failed_account,
        failed_candidate,
        eligible_account,
        eligible_candidate,
        {:error, {:repository_administration_permission_required, 403, %{"message" => "Forbidden"}}},
        :account
      )

      assert {:ok, %{workflow_job_id: 90_112}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      # Another idle runner polls while the failed job is still the queue head.
      # It must skip the held account before claiming: no claim, no mint, no
      # re-queue.
      stub(K8sClient, :get_pod, fn "tuist-runners", "pod-2" ->
        {:ok, pod_with_image("pod-2", "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      stub(K8sClient, :get_service_account, fn "tuist-runners", "pod-2" ->
        {:ok, sa_with_pool_label("pod-2", "fleet-a")}
      end)

      stub(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [failed_candidate]} end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", excluded_account_ids, [], [], _k ->
        assert excluded_account_ids == [failed_account.id]
        {:error, :empty}
      end)

      reject(&Claims.attempt/6)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-2")
    end

    # On 26 Nov a job whose runner could not be minted kept the macOS 26.5 pool
    # without a ready runner for most of a day: every failed mint left its Pod
    # stamped busy, the orphaned-stamp sweep deleted it, and the still-queued
    # job kept the pool scaled to replace it.
    test "parks a job whose account's GitHub App is not installed, counts it as refused and leaves the Pod idle" do
      failed_account = account_fixture()
      eligible_account = account_fixture()
      failed_candidate = candidate_with_label(failed_account, "tuist-default", workflow_job_id: 90_131)
      eligible_candidate = candidate_with_label(eligible_account, "tuist-default", workflow_job_id: 90_132)
      :ok = WorkflowJobs.upsert_queued(failed_candidate)

      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_refused(),
          fn _name, measurements, metadata, _ -> send(test_pid, {:refused, measurements, metadata}) end,
          nil
        )

      stub_mint_failure_then_success(
        failed_account,
        failed_candidate,
        eligible_account,
        eligible_candidate,
        {:error, :not_installed},
        :account
      )

      stub(K8sClient, :patch_pod, fn "tuist-runners", "pod-1", %{"metadata" => %{"labels" => labels}} ->
        if Map.has_key?(labels, "tuist.dev/runner-pool-owner"),
          do: send(test_pid, {:owner_label, labels["tuist.dev/runner-pool-owner"]})

        {:ok, %{}}
      end)

      assert {:ok, %{workflow_job_id: 90_132}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      # Stamped for the failed claim, cleared when it was released, stamped
      # again for the job the Pod actually received.
      assert_receive {:owner_label, failed_name}
      assert failed_name == failed_account.name
      assert_receive {:owner_label, nil}
      assert_receive {:owner_label, eligible_name}
      assert eligible_name == eligible_account.name

      assert_receive {:refused, %{count: 1}, %{provider: "github", reason: "account_mint_failed"}}

      held_until = Repo.get!(WorkflowJob, 90_131).dispatch_held_until
      assert DateTime.diff(held_until, DateTime.utc_now(), :minute) >= 29
      assert Jobs.queued_count_by_fleet("fleet-a") == 0
    end

    # A repository a personal GitHub account owns can never get a runner: the
    # App lacks `administration: write`. Parked, the job was retried every 30
    # minutes until GitHub cancelled it a day later.
    test "finishes a job whose repository is not owned by a GitHub organization as refused instead of parking it" do
      failed_account = account_fixture()
      eligible_account = account_fixture()
      failed_candidate = candidate_with_label(failed_account, "tuist-default", workflow_job_id: 90_141)
      eligible_candidate = candidate_with_label(eligible_account, "tuist-default", workflow_job_id: 90_142)
      :ok = WorkflowJobs.upsert_queued(failed_candidate)

      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_refused(),
          fn _name, measurements, metadata, _ -> send(test_pid, {:refused, measurements, metadata}) end,
          nil
        )

      stub_mint_failure_then_success(
        failed_account,
        failed_candidate,
        eligible_account,
        eligible_candidate,
        {:error, {:repository_administration_permission_required, 403, %{"message" => "Forbidden"}}},
        :account
      )

      assert {:ok, %{workflow_job_id: 90_142}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:refused, %{count: 1}, %{provider: "github", reason: "repository_not_org_owned"}}
      refute_received {:refused, _, %{reason: "account_mint_failed"}}

      assert %WorkflowJob{status: "completed", conclusion: "refused", dispatch_held_until: nil} =
               Repo.get!(WorkflowJob, 90_141)
    end

    test "does not claim a job for an account whose free allowance ran out after it was queued" do
      # The allowance is also checked when a job is queued, but a free account
      # can queue far more than it may run while its minutes are unspent.
      exhausted_account = account_fixture()
      candidate = candidate_with_label(exhausted_account, "tuist-default", workflow_job_id: 90_121)
      exhausted_account_id = exhausted_account.id

      stub(Allowance, :exhausted?, fn %{id: id} -> id == exhausted_account_id end)

      stub(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      stub(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      stub(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)

      stub(Jobs, :pick_queued_top_k, fn
        "fleet-a", [], [], [], _k -> {:ok, [candidate]}
        "fleet-a", [^exhausted_account_id], [], [], _k -> {:error, :empty}
      end)

      reject(&Claims.attempt/6)

      handler_id = make_ref()
      on_exit(fn -> :telemetry.detach(handler_id) end)
      test_pid = self()

      :ok =
        :telemetry.attach(
          handler_id,
          Telemetry.event_name_dispatch_refused(),
          fn _name, measurements, metadata, _ -> send(test_pid, {:refused, measurements, metadata}) end,
          nil
        )

      # Every idle runner polls the same queued job; it is one refused job.
      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_receive {:refused, %{count: 1}, %{provider: "github", reason: "allowance_exhausted"}}
      refute_received {:refused, _, _}
    end

    test "leaves a queued job for the next poll when its allowance cannot be checked" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default", workflow_job_id: 90_122)

      stub(Tuist.Accounts, :get_account_by_id, fn _id ->
        raise DBConnection.ConnectionError, message: "connection not available", reason: :queue_timeout
      end)

      stub(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      stub(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      stub(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [candidate]} end)
      reject(&Claims.attempt/6)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "skips only the repository whose runner endpoint returns not found" do
      account = account_fixture()

      failed_candidate =
        candidate_with_label(account, "tuist-default",
          workflow_job_id: 90_151,
          repository: "acme/unavailable"
        )

      eligible_candidate =
        candidate_with_label(account, "tuist-default",
          workflow_job_id: 90_152,
          repository: "acme/available"
        )

      stub_mint_failure_then_success(
        account,
        failed_candidate,
        account,
        eligible_candidate,
        {:error, {:repository_jit_config_not_found, 404, %{"message" => "Not Found"}}},
        :repository
      )

      assert {:ok, %{workflow_job_id: 90_152}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "skips only the failed workflow job after a transient mint failure" do
      account = account_fixture()
      failed_candidate = candidate_with_label(account, "tuist-default", workflow_job_id: 90_201)
      eligible_candidate = candidate_with_label(account, "tuist-default", workflow_job_id: 90_202)

      stub_mint_failure_then_success(
        account,
        failed_candidate,
        account,
        eligible_candidate,
        {:error, {:transport, :timeout}},
        :workflow_job
      )

      assert {:ok, %{workflow_job_id: 90_202}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "skips all queued work for an account that reached its platform limit" do
      capped_account = account_fixture()
      other_account = account_fixture()
      capped_candidate = candidate_with_label(capped_account, "tuist-default", workflow_job_id: 91_001)
      other_candidate = candidate_with_label(other_account, "tuist-default", workflow_job_id: 91_002)
      pod_name = "pod-1"

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [capped_candidate]} end)

      expect(Claims, :attempt, fn 91_001, account_id, "fleet-a", ^pod_name, resources, nil ->
        assert account_id == capped_account.id

        {:error,
         {:concurrency_limit_reached,
          %{
            platform: :linux,
            requested: resources,
            used: %{vcpus: 32, memory_gb: 64},
            limit: %{vcpus: 32, memory_gb: 64}
          }}}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", excluded_account_ids, [], [], _k ->
        assert excluded_account_ids == [capped_account.id]
        assert other_candidate.account_id == other_account.id
        {:error, :empty}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", pod_name)

      assert_enqueued(
        worker: ConcurrencySizingWorker,
        args: %{"account_id" => capped_account.id, "platform" => "linux"}
      )
    end

    test "skips a busy account without consuming the lost-race retry budget" do
      busy_account = account_fixture()
      busy_candidate = candidate_with_label(busy_account, "tuist-default", workflow_job_id: 91_010)
      pod_name = "pod-1"

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [busy_candidate]} end)

      expect(Claims, :attempt, fn 91_010, account_id, "fleet-a", ^pod_name, _resources, nil ->
        assert account_id == busy_account.id
        {:error, :account_busy}
      end)

      expect(Jobs, :pick_queued_top_k, fn "fleet-a", excluded_account_ids, [], [], _k ->
        assert excluded_account_ids == [busy_account.id]
        {:error, :empty}
      end)

      assert {:error, :no_work_yet} = Runners.dispatch_for_sa("tuist-runners", pod_name)
    end

    test "capped accounts do not exhaust the retry budget before eligible work" do
      capped_candidates =
        Enum.map(1..16, fn index ->
          account = account_fixture()
          candidate_with_label(account, "tuist-default", workflow_job_id: 92_000 + index)
        end)

      eligible_account = account_fixture()
      eligible_candidate = candidate_with_label(eligible_account, "tuist-default", workflow_job_id: 92_017)
      candidates = capped_candidates ++ [eligible_candidate]
      capped_account_ids = MapSet.new(capped_candidates, & &1.account_id)
      pod_name = "pod-1"

      expect(K8sClient, :get_service_account, fn "tuist-runners", ^pod_name ->
        {:ok, sa_with_pool_label(pod_name, "fleet-a")}
      end)

      expect(K8sClient, :get_pod, fn "tuist-runners", ^pod_name ->
        {:ok, pod_with_image(pod_name, "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" ->
        {:error, :not_found}
      end)

      expect(Jobs, :pick_queued_top_k, 17, fn "fleet-a", excluded_account_ids, [], [], _k ->
        candidate = Enum.find(candidates, &(&1.account_id not in excluded_account_ids))
        {:ok, [candidate]}
      end)

      expect(Claims, :attempt, 17, fn workflow_job_id, account_id, "fleet-a", ^pod_name, resources, nil ->
        if MapSet.member?(capped_account_ids, account_id) do
          {:error,
           {:concurrency_limit_reached,
            %{
              platform: :linux,
              requested: resources,
              used: %{vcpus: 32, memory_gb: 64},
              limit: %{vcpus: 32, memory_gb: 64}
            }}}
        else
          assert account_id == eligible_account.id
          assert workflow_job_id == eligible_candidate.workflow_job_id
          {:ok, %{claimed_at: DateTime.utc_now()}}
        end
      end)

      expect(Jobs, :record_claimed, fn ^eligible_candidate, ^pod_name, _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "shape-linux-4vcpu-16gb", runner_labels: ["self-hosted", "Linux", "X64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      stub(VCS, :get_github_app_installation_for_account, fn account_id ->
        assert account_id == eligible_account.id
        {:ok, %{installation_id: 42, client_url: "https://github.com"}}
      end)

      expect(GitHubClient, :generate_jit_config, fn _installation, "acme", %{name: runner_name} ->
        {:ok, %{encoded_jit_config: "jit-blob", runner_name: runner_name}}
      end)

      expect(Claims, :mark_running, fn 92_017, _runner_name, _claimed_at -> :ok end)
      expect(Jobs, :record_running, fn 92_017, _runner_name -> :ok end)

      assert {:ok, %{workflow_job_id: 92_017}} =
               Runners.dispatch_for_sa("tuist-runners", pod_name)
    end

    test "retries the owner-label stamp on a transient patch failure and still dispatches" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      # Two transient failures then success. The owner label gates the
      # dispatch-egress NetworkPolicy, so a flaky patch must not leave
      # the Pod unstamped. Sequential expects are consumed in order,
      # ahead of the stub stub_dispatch_path installed.
      expect(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:error, :timeout} end)
      expect(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:error, :timeout} end)
      expect(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert String.starts_with?(runner_name, "pod-1-")
      assert_receive {:jit_labels, _labels}
    end

    test "gives up after the stamp retry budget but still dispatches (non-fatal)" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      # Every attempt fails. Dispatch must still succeed (the claim is
      # already won) and the stamp must be bounded at @owner_label_stamp_attempts,
      # not retried forever — verify_on_exit! asserts exactly 3 calls.
      expect(K8sClient, :patch_pod, 3, fn _ns, _pod, _patch -> {:error, :timeout} end)

      assert {:ok, %{runner_name: runner_name}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
      assert String.starts_with?(runner_name, "pod-1-")
    end

    test "withholds the credential when the owner-label stamp failed and the Pod turns out to be terminating" do
      account = account_fixture()
      candidate = candidate_with_label(account, "tuist-default")
      stub_dispatch_path(account, candidate, self())

      stub(K8sClient, :patch_pod, fn _ns, _pod, %{"metadata" => %{"labels" => labels}} ->
        if Map.has_key?(labels, "tuist.dev/runner-account"),
          do: {:ok, %{"metadata" => %{"deletionTimestamp" => "2026-12-24T16:04:15Z"}}},
          else: {:error, :timeout}
      end)

      expect(Claims, :release, fn 90_001, _claimed_at, "dispatch_failed" -> :ok end)
      reject(&RunnerSessions.open/1)

      assert {:error, :pod_retiring} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    # A Linux Pod dropped at once is gone; one deleted gracefully still takes the
    # patch and answers with its deletion time.
    for {state, response} <- [
          {"gone", {:error, :not_found}},
          {"terminating", {:ok, %{"metadata" => %{"deletionTimestamp" => "2026-12-24T16:04:15Z"}}}}
        ] do
      @response response
      test "returns the job to the queue when the Pod is #{state} by the owner-label stamp" do
        account = account_fixture()
        candidate = candidate_with_label(account, "tuist-default")
        claimed_at = DateTime.utc_now()
        test_pid = self()

        expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
          {:ok, pod_with_image("pod-1", "ghcr.io/tuist/tuist-runner@sha256:current")}
        end)

        expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
          {:ok, sa_with_pool_label("pod-1", "fleet-a")}
        end)

        expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
        expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [candidate]} end)

        expect(Claims, :attempt, fn 90_001, _account_id, "fleet-a", "pod-1", _resources, nil ->
          {:ok, %{claimed_at: claimed_at}}
        end)

        expect(Jobs, :record_claimed, fn ^candidate, "pod-1", ^claimed_at -> :ok end)

        expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
          {:ok, %{dispatch_label: "shape-linux-4vcpu-16gb", runner_labels: ["self-hosted", "Linux", "X64"]}}
        end)

        stub(K8sClient, :patch_pod, fn "tuist-runners", "pod-1", _patch -> @response end)
        reject(&GitHubClient.generate_jit_config/3)

        expect(Claims, :release, fn 90_001, ^claimed_at, _reason ->
          send(test_pid, :released)
          :ok
        end)

        assert {:error, :pod_retiring} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
        assert_received :released
        refute Repo.get(PodDispatch, "pod-1")
      end
    end
  end

  describe "report_volume_head/6" do
    test "fast-forwards the HEAD for a valid hex digest built on the current base" do
      account = account_fixture()
      digest = String.duplicate("a", 40)

      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", digest, 0)
      assert %{generation: 1, tree_digest: ^digest} = VolumeHeads.get_head(account.id, @volume)
    end

    test "stores the reported content digest on the HEAD and clears it when the next promote reports none" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      content_digest = String.duplicate("d", 64)

      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", digest, 0, content_digest)
      assert %{generation: 1, content_digest: ^content_digest} = VolumeHeads.get_head(account.id, @volume)

      # A promote from a runner image that predates the content hash publishes a
      # NEW object with no digest: the previous digest describes the old object
      # and must not survive onto the new HEAD, where hosts would verify the new
      # download against it and decline every convergence.
      assert {:ok, 2} = Runners.report_volume_head(account.id, @volume, "node-2", String.duplicate("b", 40), 1)
      assert %{generation: 2, content_digest: nil} = VolumeHeads.get_head(account.id, @volume)
    end

    test "reads a malformed content digest as unreported rather than rejecting the promote" do
      account = account_fixture()
      digest = String.duplicate("a", 40)

      bad_digests = ["", "not-hex", String.duplicate("d", 63), String.upcase(String.duplicate("d", 64)), 42]

      for {bad, base_generation} <- Enum.with_index(bad_digests) do
        assert {:ok, _generation} =
                 Runners.report_volume_head(account.id, @volume, "node-1", digest, base_generation, bad)

        assert %{content_digest: nil} = VolumeHeads.get_head(account.id, @volume)
      end
    end

    test "rejects a digest with path characters (or non-hex) without bumping the HEAD" do
      account = account_fixture()

      for bad <- ["../../etc/passwd", "x/../y", "a/b", "", nil, String.duplicate("A", 40)] do
        assert :error = Runners.report_volume_head(account.id, @volume, "node-1", bad, 0)
      end

      assert VolumeHeads.get_head(account.id, @volume) == nil
    end

    test "rejects a promote built on a stale base and leaves the HEAD untouched" do
      account = account_fixture()
      first = String.duplicate("a", 40)
      Runners.report_volume_head(account.id, @volume, "node-1", first, 0)

      # A job that built on generation 1 promotes after the HEAD already moved to 2.
      second = String.duplicate("b", 40)
      Runners.report_volume_head(account.id, @volume, "node-2", second, 1)
      stale = String.duplicate("c", 40)

      assert :conflict = Runners.report_volume_head(account.id, @volume, "node-3", stale, 1)
      assert %{generation: 2, tree_digest: ^second} = VolumeHeads.get_head(account.id, @volume)
    end

    test "schedules a delayed prune of the superseded master only once a digest changes" do
      account = account_fixture()
      old = String.duplicate("a", 40)
      new = String.duplicate("b", 40)

      # First promote: nothing is superseded, so nothing to prune.
      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", old, 0)
      refute_enqueued(worker: PruneVolumeMasterWorker)

      # A new digest supersedes the old object → schedule its delayed deletion.
      assert {:ok, 2} = Runners.report_volume_head(account.id, @volume, "node-1", new, 1)

      assert_enqueued(
        worker: PruneVolumeMasterWorker,
        args: %{account_id: account.id, master_id: old}
      )
    end

    test "records a rejected promote's upload as an orphan and schedules its reclaim" do
      account = account_fixture()
      Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("a", 40), 0)

      # The guest uploaded its object before the compare-and-swap, so a rejected
      # promote leaves an orphan with no HEAD pointing at it. Record it and
      # schedule a delayed reclaim so it does not accumulate indefinitely — but do
      # NOT touch the superseded-master worker (this digest never superseded one).
      rejected = String.duplicate("c", 40)
      assert :conflict = Runners.report_volume_head(account.id, @volume, "node-2", rejected, 0)

      assert VolumeMasterOrphans.exists?(account.id, rejected, @volume)

      assert_enqueued(
        worker: PruneVolumeMasterOrphanWorker,
        args: %{account_id: account.id, master_id: rejected}
      )

      refute_enqueued(worker: PruneVolumeMasterWorker, args: %{master_id: rejected})
    end

    test "forgets an orphan once the same digest is later accepted as HEAD" do
      account = account_fixture()
      Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("a", 40), 0)

      # A digest is rejected (recorded as orphan)…
      digest = String.duplicate("c", 40)
      assert :conflict = Runners.report_volume_head(account.id, @volume, "node-2", digest, 0)
      assert VolumeMasterOrphans.exists?(account.id, digest, @volume)

      # …then a later job builds on the current base and commits that same
      # inventory. It is now the live HEAD, so it is no longer an orphan and the
      # scheduled reclaim must skip it.
      assert {:ok, 2} = Runners.report_volume_head(account.id, @volume, "node-3", digest, 1)
      refute VolumeMasterOrphans.exists?(account.id, digest, @volume)
    end

    # Two jobs can end with the same entry names and sizes in images whose bytes
    # differ. Keyed by inventory alone, the losing promote's upload would overwrite
    # the object the winning HEAD's content digest describes, and every host would
    # then reject it. Each image gets its own object, so the rejected one is
    # reclaimed without touching the live master.
    test "keys each image by its content digest so a rejected same-inventory promote reclaims only its own object" do
      account = account_fixture()
      tree = String.duplicate("a", 40)
      live_content = String.duplicate("1", 64)
      rejected_content = String.duplicate("2", 64)
      rejected = "#{tree}-#{rejected_content}"

      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", tree, 0, live_content)
      assert :conflict = Runners.report_volume_head(account.id, @volume, "node-2", tree, 0, rejected_content)

      assert VolumeMasterOrphans.exists?(account.id, rejected, @volume)
      refute VolumeMasterOrphans.exists?(account.id, "#{tree}-#{live_content}", @volume)
      assert_enqueued(worker: PruneVolumeMasterOrphanWorker, args: %{account_id: account.id, master_id: rejected})

      rejected_key = "runner-volume-masters/#{account.id}/#{@volume}/#{rejected}.image"
      expect(Tuist.Storage, :delete_object, fn ^rejected_key, _actor -> :ok end)

      assert :ok = Runners.prune_orphan_volume_master(account.id, @volume, rejected)
    end

    test "prunes the previous image when a same-inventory image with different bytes supersedes it" do
      account = account_fixture()
      tree = String.duplicate("a", 40)
      old_content = String.duplicate("1", 64)

      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", tree, 0, old_content)
      refute_enqueued(worker: PruneVolumeMasterWorker)

      assert {:ok, 2} =
               Runners.report_volume_head(account.id, @volume, "node-2", tree, 1, String.duplicate("2", 64))

      assert_enqueued(
        worker: PruneVolumeMasterWorker,
        args: %{account_id: account.id, master_id: "#{tree}-#{old_content}"}
      )
    end
  end

  describe "per-volume HEADs" do
    @volume_a "macos-" <> String.duplicate("b", 64)
    @volume_b "linux-" <> String.duplicate("c", 64)

    test "keeps an independent HEAD lineage per volume" do
      account = account_fixture()
      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("a", 40), 0)
      assert {:ok, 2} = Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("b", 40), 1)

      assert Runners.fast_forward_viable?(account.id, @volume_a, 0)
      assert {:ok, 1} = Runners.report_volume_head(account.id, @volume_a, "node-2", String.duplicate("c", 40), 0)
      refute Runners.fast_forward_viable?(account.id, @volume_a, 0)

      assert %{generation: 2} = VolumeHeads.get_head(account.id, @volume)
      assert %{generation: 1} = VolumeHeads.get_head(account.id, @volume_a)
    end

    test "schedules the superseded prune and the orphan reclaim in the promote's volume" do
      account = account_fixture()
      old = String.duplicate("a", 40)
      Runners.report_volume_head(account.id, @volume_a, "node-1", old, 0)
      Runners.report_volume_head(account.id, @volume_a, "node-1", String.duplicate("b", 40), 1)

      assert_enqueued(
        worker: PruneVolumeMasterWorker,
        args: %{account_id: account.id, volume_name: @volume_a, master_id: old}
      )

      rejected = String.duplicate("c", 40)
      assert :conflict = Runners.report_volume_head(account.id, @volume_a, "node-2", rejected, 0)
      assert VolumeMasterOrphans.exists?(account.id, rejected, @volume_a)
      refute VolumeMasterOrphans.exists?(account.id, rejected, @volume)

      assert_enqueued(
        worker: PruneVolumeMasterOrphanWorker,
        args: %{account_id: account.id, volume_name: @volume_a, master_id: rejected}
      )
    end

    test "mints the upload URL under the volume's own prefix" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      expected_key = "runner-volume-masters/#{account.id}/#{@volume_a}/#{digest}.image"

      expect(Tuist.Storage, :generate_upload_url, fn ^expected_key, _actor, _opts ->
        "https://bucket.fly.storage.tigris.dev/#{expected_key}?X-Amz-Signature=abc"
      end)

      assert {:ok, _url, nil} = Runners.volume_master_upload_url(account.id, @volume_a, digest)
    end

    test "rejects a volume that is not a volume name before any storage call" do
      reject(&Tuist.Storage.generate_upload_url/3)

      for bad <- [
            "../x",
            "tuist-cache",
            "repo-eae044a4c27633ea",
            "macos-",
            "macos-" <> String.duplicate("A", 64),
            "",
            nil
          ] do
        assert :error = Runners.volume_master_upload_url(1, bad, String.duplicate("a", 40))
      end
    end

    test "prunes only the superseded volume's object when another volume's HEAD is the same image" do
      account = account_fixture()
      shared = String.duplicate("a", 40)
      Runners.report_volume_head(account.id, @volume_a, "node-1", shared, 0)
      Runners.report_volume_head(account.id, @volume_b, "node-1", shared, 0)
      Runners.report_volume_head(account.id, @volume_a, "node-1", String.duplicate("b", 40), 1)

      key_a = "runner-volume-masters/#{account.id}/#{@volume_a}/#{shared}.image"
      expect(Tuist.Storage, :delete_object, fn ^key_a, _actor -> :ok end)

      assert :ok = Runners.prune_superseded_volume_master(account.id, @volume_a, shared)
      assert :ok = Runners.prune_superseded_volume_master(account.id, @volume_b, shared)
    end

    test "reclaims a rejected upload from the volume it was uploaded to" do
      account = account_fixture()
      Runners.report_volume_head(account.id, @volume_a, "node-1", String.duplicate("a", 40), 0)
      rejected = String.duplicate("c", 40)
      Runners.report_volume_head(account.id, @volume_a, "node-2", rejected, 0)
      key = "runner-volume-masters/#{account.id}/#{@volume_a}/#{rejected}.image"

      expect(Tuist.Storage, :delete_object, fn ^key, _actor -> :ok end)

      assert :ok = Runners.prune_orphan_volume_master(account.id, @volume_a, rejected)
      refute VolumeMasterOrphans.exists?(account.id, rejected, @volume_a)
    end
  end

  describe "prune_orphan_volume_master/3" do
    test "deletes the orphaned object and forgets the row" do
      account = account_fixture()
      # HEAD sits elsewhere; `digest` was rejected and recorded as an orphan.
      Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("a", 40), 0)
      digest = String.duplicate("c", 40)
      Runners.report_volume_head(account.id, @volume, "node-2", digest, 0)
      key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}.image"

      expect(Tuist.Storage, :delete_object, fn ^key, actor ->
        assert actor.id == account.id
        :ok
      end)

      assert :ok = Runners.prune_orphan_volume_master(account.id, @volume, digest)
      refute VolumeMasterOrphans.exists?(account.id, digest, @volume)
    end

    test "skips deletion when the digest was accepted as HEAD (no longer an orphan)" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      Runners.report_volume_head(account.id, @volume, "node-1", digest, 0)

      # It is the live HEAD and was never recorded as an orphan, so the reclaim is
      # a no-op that must never delete the object.
      reject(&Tuist.Storage.delete_object/2)

      assert :ok = Runners.prune_orphan_volume_master(account.id, @volume, digest)
    end

    test "keeps the orphan row when the storage delete fails so a retry can reclaim it" do
      account = account_fixture()
      Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("a", 40), 0)
      digest = String.duplicate("c", 40)
      Runners.report_volume_head(account.id, @volume, "node-2", digest, 0)

      expect(Tuist.Storage, :delete_object, fn _key, _actor -> {:error, :timeout} end)

      assert {:error, :timeout} = Runners.prune_orphan_volume_master(account.id, @volume, digest)
      assert VolumeMasterOrphans.exists?(account.id, digest, @volume)
    end
  end

  describe "prune_superseded_volume_master/3" do
    test "deletes the superseded master object" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      # HEAD sits at a different digest, so `digest` is genuinely superseded.
      Runners.report_volume_head(account.id, @volume, "node-1", String.duplicate("b", 40), 0)
      key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}.image"

      expect(Tuist.Storage, :delete_object, fn ^key, actor ->
        assert actor.id == account.id
        :ok
      end)

      assert :ok = Runners.prune_superseded_volume_master(account.id, @volume, digest)
    end

    test "skips deletion when the digest is (again) the current HEAD (re-promoted)" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      Runners.report_volume_head(account.id, @volume, "node-1", digest, 0)

      reject(&Tuist.Storage.delete_object/2)

      assert :ok = Runners.prune_superseded_volume_master(account.id, @volume, digest)
    end

    test "skips deletion of the live master when it is keyed by its content digest" do
      account = account_fixture()
      tree = String.duplicate("a", 40)
      content = String.duplicate("1", 64)
      Runners.report_volume_head(account.id, @volume, "node-1", tree, 0, content)

      reject(&Tuist.Storage.delete_object/2)

      assert :ok = Runners.prune_superseded_volume_master(account.id, @volume, "#{tree}-#{content}")
    end
  end

  describe "volume_master_upload_url/4" do
    test "mints a content-addressed presigned PUT URL keyed by the inventory digest" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      expected_key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}.image"

      expect(Tuist.Storage, :generate_upload_url, fn ^expected_key, actor, opts ->
        assert actor.id == account.id
        assert Keyword.has_key?(opts, :expires_in)
        # No content digest reported, so nothing may be signed into the URL.
        refute Keyword.has_key?(opts, :signed_headers)
        "https://bucket.fly.storage.tigris.dev/#{expected_key}?X-Amz-Signature=abc"
      end)

      assert {:ok, url, nil} = Runners.volume_master_upload_url(account.id, @volume, digest)
      assert url =~ expected_key
    end

    test "signs the reported content digest into the URL as an x-amz-checksum-sha256 header" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      content_digest = String.duplicate("ab", 32)
      expected_checksum = content_digest |> Base.decode16!(case: :lower) |> Base.encode64()

      stub(Tuist.Storage, :supports_signed_upload_headers?, fn actor ->
        assert actor.id == account.id
        true
      end)

      expect(Tuist.Storage, :generate_upload_url, fn _key, _actor, opts ->
        assert opts[:signed_headers] == [{"x-amz-checksum-sha256", expected_checksum}]
        "https://bucket.fly.storage.tigris.dev/put?X-Amz-Signature=abc"
      end)

      assert {:ok, _url, ^expected_checksum} =
               Runners.volume_master_upload_url(account.id, @volume, digest, content_digest)
    end

    test "keys the object by the content digest as well when one is reported" do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      content_digest = String.duplicate("ab", 32)
      content_key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}-#{content_digest}.image"
      inventory_key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}.image"

      stub(Tuist.Storage, :generate_upload_url, fn key, _actor, _opts ->
        send(self(), {:upload_key, key})
        "https://bucket.fly.storage.tigris.dev/put?X-Amz-Signature=abc"
      end)

      assert {:ok, _url, _checksum} = Runners.volume_master_upload_url(account.id, @volume, digest, content_digest)
      assert_received {:upload_key, ^content_key}

      # A malformed digest reads as unreported, so the object keeps the
      # inventory-only key its HEAD row, carrying no content digest, points at.
      assert {:ok, _url, nil} = Runners.volume_master_upload_url(account.id, @volume, digest, "not-hex")
      assert_received {:upload_key, ^inventory_key}
    end

    test "signs nothing for a malformed content digest or a provider without signed upload headers" do
      account = account_fixture()
      digest = String.duplicate("a", 40)

      stub(Tuist.Storage, :generate_upload_url, fn _key, _actor, opts ->
        refute Keyword.has_key?(opts, :signed_headers)
        "https://bucket.fly.storage.tigris.dev/put?X-Amz-Signature=abc"
      end)

      # Malformed digests read as unreported — the PUT goes out bare, the
      # status quo — rather than failing the mint or signing garbage.
      for bad <- ["", "not-hex", String.duplicate("a", 63), String.upcase(String.duplicate("a", 64))] do
        assert {:ok, _url, nil} = Runners.volume_master_upload_url(account.id, @volume, digest, bad)
      end

      # A well-formed digest against a provider whose presigned URLs cannot
      # carry signed headers: the guest must NOT be told to send the header.
      stub(Tuist.Storage, :supports_signed_upload_headers?, fn _actor -> false end)

      assert {:ok, _url, nil} =
               Runners.volume_master_upload_url(account.id, @volume, digest, String.duplicate("c", 64))
    end

    test "rejects a non-hex digest before any storage call (no traversal, no clobber)" do
      reject(&Tuist.Storage.generate_upload_url/3)

      assert :error = Runners.volume_master_upload_url(1, @volume, "../../etc/passwd")
      assert :error = Runners.volume_master_upload_url(1, @volume, "")
      assert :error = Runners.volume_master_upload_url(1, @volume, String.duplicate("a", 39))
      assert :error = Runners.volume_master_upload_url(1, @volume, String.upcase(String.duplicate("a", 40)))
    end

    test "rejects a presigned URL that targets a non-public host (SSRF guard)" do
      account = account_fixture()
      digest = String.duplicate("b", 40)

      stub(Tuist.Storage, :generate_upload_url, fn _key, _actor, _opts ->
        "http://169.254.169.254/runner-volume-masters/put"
      end)

      assert :error = Runners.volume_master_upload_url(account.id, @volume, digest)
    end

    test "errors when the account does not exist" do
      digest = String.duplicate("c", 40)
      assert :error = Runners.volume_master_upload_url(-1, @volume, digest)
    end
  end

  describe "volume master multipart uploads" do
    setup do
      account = account_fixture()
      digest = String.duplicate("a", 40)
      content = String.duplicate("b", 64)
      key = "runner-volume-masters/#{account.id}/#{@volume}/#{digest}-#{content}.image"
      stub(Tuist.Storage, :supports_signed_upload_headers?, fn _actor -> true end)
      %{account: account, digest: digest, content: content, key: key}
    end

    test "starts an upload of the content-addressed object, tracks it and schedules its abort", %{
      account: account,
      digest: digest,
      content: content,
      key: key
    } do
      expect(Tuist.Storage, :multipart_start, fn ^key, actor ->
        assert actor.id == account.id
        {:ok, "upload-1"}
      end)

      assert {:ok, "upload-1"} = Runners.start_volume_master_upload(account.id, @volume, digest, content)
      assert VolumeMasterOrphans.exists?(account.id, "#{digest}-#{content}", @volume)

      assert_enqueued(
        worker: AbortVolumeMasterUploadWorker,
        args: %{account_id: account.id, object_key: key, upload_id: "upload-1"}
      )
    end

    test "leaves storage without part ETags to single uploads", %{account: account, digest: digest, content: content} do
      stub(Tuist.Storage, :supports_signed_upload_headers?, fn _actor -> false end)
      reject(&Tuist.Storage.multipart_start/2)

      assert :unsupported = Runners.start_volume_master_upload(account.id, @volume, digest, content)
    end

    test "signs a public link per part, bound to the part's MD5", %{
      account: account,
      digest: digest,
      content: content,
      key: key
    } do
      md5 = Base.encode64(:crypto.hash(:md5, "part"))

      stub(Tuist.Storage, :multipart_generate_url, fn ^key, "upload-1", part, _actor, opts ->
        assert opts[:expires_in] == 3600
        assert opts[:signed_headers] == [{"content-md5", md5}]
        "https://bucket.fly.storage.tigris.dev/part-#{part}?X-Amz-Signature=abc"
      end)

      assert {:ok, [%{part_number: 2, url: "https://bucket.fly.storage.tigris.dev/part-2" <> _}, %{part_number: 3}]} =
               Runners.volume_master_part_urls(account.id, @volume, digest, content, "upload-1", [{2, md5}, {3, md5}])

      stub(Tuist.Storage, :multipart_generate_url, fn _, _, _, _, _ -> "http://169.254.169.254/part" end)
      assert :error = Runners.volume_master_part_urls(account.id, @volume, digest, content, "upload-1", [{1, md5}])
      assert :error = Runners.volume_master_part_urls(account.id, @volume, "../etc", content, "upload-1", [{1, md5}])
    end

    test "a completion succeeds once the object is readable, also when its answer was lost", %{
      account: account,
      digest: digest,
      content: content,
      key: key
    } do
      parts = [{1, ~s("etag-1")}]
      expect(Tuist.Storage, :multipart_complete_upload, fn ^key, "upload-1", ^parts, _actor -> :ok end)
      # Storage answers before the object is readable.
      expect(Tuist.Storage, :object_exists?, 2, fn ^key, _actor -> false end)
      expect(Tuist.Storage, :object_exists?, fn ^key, _actor -> true end)

      assert :ok = Runners.complete_volume_master_upload(account.id, @volume, digest, content, "upload-1", parts)

      expect(Tuist.Storage, :multipart_complete_upload, fn _, _, _, _ -> :ok end)
      expect(Tuist.Storage, :object_exists?, 20, fn ^key, _actor -> false end)
      assert :error = Runners.complete_volume_master_upload(account.id, @volume, digest, content, "upload-1", parts)

      stub(Tuist.Storage, :multipart_complete_upload, fn _, _, _, _ -> {:error, :multipart_upload_not_found} end)
      expect(Tuist.Storage, :object_exists?, fn ^key, _actor -> true end)
      assert :ok = Runners.complete_volume_master_upload(account.id, @volume, digest, content, "upload-1", parts)

      stub(Tuist.Storage, :multipart_complete_upload, fn _, _, _, _ -> {:error, :timeout} end)
      assert :error = Runners.complete_volume_master_upload(account.id, @volume, digest, content, "upload-1", parts)
    end

    test "aborts the upload", %{account: account, digest: digest, content: content, key: key} do
      expect(Tuist.Storage, :multipart_abort, fn ^key, "upload-1", _actor -> :ok end)
      assert :ok = Runners.abort_volume_master_upload(account.id, @volume, digest, content, "upload-1")
      assert :error = Runners.abort_volume_master_upload(account.id, @volume, digest, content, "")
    end
  end

  describe "scaling_signals_for_fleet/1" do
    defp queue_job(account, workflow_job_id, fleet_name, resources, label \\ "") do
      :ok =
        Jobs.enqueue(%{
          workflow_job_id: workflow_job_id,
          account_id: account.id,
          fleet_name: fleet_name,
          platform: Atom.to_string(resources.platform),
          vcpus: resources.vcpus,
          memory_gb: resources.memory_gb,
          repository: "acme/cli",
          workflow_run_id: workflow_job_id * 10,
          run_attempt: 1,
          workflow_name: "CI",
          job_name: "build",
          head_branch: "main",
          head_sha: "deadbeef",
          requested_dispatch_label: label
        })
    end

    test "a Linux line pool counts the jobs routed to its candidate, which asks only for its probe" do
      account = account_fixture()
      line = "tuist-runner-pool-linux-4vcpu-16gb"
      candidate = line <> "-candidate"
      resources = %{platform: :linux, vcpus: 4, memory_gb: 16}

      stub(Catalog, :candidate_pool_name, fn
        ^line -> candidate
        _pool -> nil
      end)

      # A customer job routed to the candidate through its profile is the
      # line's demand, since the line's runners take it.
      queue_job(account, 92_001, candidate, resources, Profile.prefix() <> "linux")
      assert %{queued: 1} = Runners.scaling_signals_for_fleet(line)

      assert %{queued: 0, withheld: 0, p95_concurrent_last_hour: 0, learned_warm_floor: 0} =
               Runners.scaling_signals_for_fleet(candidate)

      # The line probe names the candidate's own label, so only the candidate
      # runs it, and the line does not count it. A waiting customer job keeps
      # the seat for itself (the peak guard).
      queue_job(account, 92_002, candidate, resources, "shape-linux-4vcpu-16gb-candidate")
      assert %{queued: 1} = Runners.scaling_signals_for_fleet(line)
      assert %{queued: 0} = Runners.scaling_signals_for_fleet(candidate)

      # Once no customer job waits, the candidate asks for the probe.
      assert {:ok, _} = Jobs.complete(92_001, "success")
      assert %{queued: 0} = Runners.scaling_signals_for_fleet(line)
      assert %{queued: 1} = Runners.scaling_signals_for_fleet(candidate)

      # A customer job queued on the line itself holds the probe too.
      queue_job(account, 92_003, line, resources, Profile.prefix() <> "linux")
      assert %{queued: 1} = Runners.scaling_signals_for_fleet(line)
      assert %{queued: 0} = Runners.scaling_signals_for_fleet(candidate)
    end

    # 2026-12-16: the `tuist` account's own CI held its Linux headroom, the
    # candidate reported nothing, and preemption retired the probe's runner.
    test "a Linux candidate reports a probe its account has no headroom for as withheld" do
      account = account_fixture()
      candidate = "tuist-runner-pool-linux-4vcpu-16gb-candidate"
      resources = %{platform: :linux, vcpus: 4, memory_gb: 16}
      headroom = Concurrency.headroom_jobs(account.id, resources)

      for i <- 0..headroom do
        queue_job(account, 93_000 + i, candidate, resources, "shape-linux-4vcpu-16gb-candidate")
      end

      assert %{queued: ^headroom, withheld: 1} = Runners.scaling_signals_for_fleet(candidate)

      # A customer job waiting on the line still holds every probe back.
      queue_job(account, 93_900, "tuist-runner-pool-linux-4vcpu-16gb", resources, Profile.prefix() <> "linux")
      assert %{queued: 0, withheld: 0} = Runners.scaling_signals_for_fleet(candidate)
    end

    test "reports full queue depth while the account has headroom" do
      account = account_fixture()
      fleet = "macos-signal-headroom"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      queue_job(account, 91_001, fleet, resources)

      assert %{queued: 1} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "keeps post-job session occupancy in real load after the claim is gone" do
      account = account_fixture()
      fleet = "macos-signal-session-tail"

      assert {:ok, _session} =
               RunnerSessions.open(%{
                 workflow_job_id: 91_050,
                 account_id: account.id,
                 fleet_name: fleet,
                 platform: :macos,
                 vcpus: 6,
                 memory_gb: 14,
                 pod_name: "pod-session-tail",
                 started_at: DateTime.utc_now()
               })

      assert %{claimed: 0, occupied: 1} = Runners.scaling_signals_for_fleet(fleet)
    end

    # The regression this exists for. An account that queues past its
    # concurrency limit used to inflate the signal with jobs dispatch
    # will refuse, so the autoscaler provisioned Pods that could never
    # serve them and that then idled on hosts other pools needed.
    test "caps the queue depth at what the account can actually claim" do
      account = account_fixture()
      fleet = "macos-signal-capped"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      headroom = Concurrency.headroom_jobs(account.id, resources)
      queued = headroom + 5

      for i <- 1..queued do
        queue_job(account, 91_100 + i, fleet, resources)
      end

      assert Jobs.queued_count_by_fleet(fleet) == queued
      assert %{queued: ^headroom, withheld: 5} = Runners.scaling_signals_for_fleet(fleet)
    end

    # The capped depth alone can't distinguish "nothing queued" from
    # "queued but unservable". Without `withheld` the controller reads
    # the second as idle and, on a saturated fleet, never grants the
    # pool the Pod it needs to claim once headroom frees.
    test "reports work withheld by the cap so a blocked pool is not read as idle" do
      account = account_fixture()
      fleet = "macos-signal-blocked"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      headroom = Concurrency.headroom_jobs(account.id, resources)

      for i <- 1..(headroom + 2) do
        queue_job(account, 91_500 + i, fleet, resources)
      end

      assert %{queued: ^headroom, withheld: 2} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "reports an image pool's queued jobs per image, oldest image first" do
      account = account_fixture()
      stub(Tuist.Environment, :runner_linux_image_pools?, fn -> true end)

      stub(Catalog, :shapes, fn
        :linux -> [%{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""}]
        :macos -> []
      end)

      fleet = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb-images"
      assert Catalog.image_pool?(fleet)
      start = DateTime.add(DateTime.utc_now(), -600, :second)

      for {image, i} <- Enum.with_index(["img-b", "img-a", "img-b"]) do
        :ok =
          Jobs.enqueue(%{
            workflow_job_id: 93_000 + i,
            account_id: account.id,
            fleet_name: fleet,
            platform: "linux",
            vcpus: 4,
            memory_gb: 16,
            repository: "acme/cli",
            workflow_run_id: 930_000 + i,
            run_attempt: 1,
            workflow_name: "CI",
            job_name: "build",
            head_branch: "main",
            head_sha: "deadbeef",
            requested_dispatch_label: "",
            runner_image: image,
            enqueued_at: DateTime.add(start, i, :second)
          })
      end

      assert %{queued: 3, images: [%{image: "img-b", queued: 2}, %{image: "img-a", queued: 1}]} =
               Runners.scaling_signals_for_fleet(fleet)
    end

    test "counts account-image jobs for the shape pool, and none for the image pool, while warm runners switch" do
      account = account_fixture()
      stub(Tuist.Environment, :runner_linux_image_pools?, fn -> true end)
      stub(Tuist.Environment, :runner_linux_image_switch?, fn -> true end)

      stub(Catalog, :shapes, fn
        :linux -> [%{vcpus: 4, memory_gb: 16, key: "4vcpu-16gb", default?: true, pool_dispatch_label: ""}]
        :macos -> []
      end)

      shape_pool = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb"
      image_pool = shape_pool <> "-images"
      resources = %{platform: :linux, vcpus: 4, memory_gb: 16}
      queue_job(account, 94_001, image_pool, resources, "tuist-custom")
      queue_job(account, 94_002, shape_pool, resources, "tuist-default")

      assert %{queued: 2} = Runners.scaling_signals_for_fleet(shape_pool)
      assert %{queued: 0, withheld: 0, images: []} = Runners.scaling_signals_for_fleet(image_pool)

      # A Pod without the agent bundle has no runner to start in the job's image.
      assert {:ok, [%{workflow_job_id: 94_002}]} = Jobs.pick_queued_top_k(shape_pool, [], [], [], 20)

      assert {:ok, [%{workflow_job_id: 94_001}, %{workflow_job_id: 94_002}]} =
               Jobs.pick_queued_top_k(shape_pool, [], [], [], 20, image_switch: true)

      # Another Ubuntu release's pool is not the image jobs' shape pool.
      assert {:error, :empty} =
               Jobs.pick_queued_top_k(shape_pool <> "-ubuntu-22-04", [], [], [], 20, image_switch: true)
    end

    # Warm runners past what the pool's accounts can claim hold seats that
    # other pools' bursts need: on 2026-11-18 internal-only pools at their
    # account's limit outranked 27.1 and its customer fan-outs booted cold.
    test "caps the learned warm floor at what the pool's accounts can still claim" do
      account = account_fixture()
      fleet = "macos-signal-learned-capped"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)
      headroom = Concurrency.headroom_jobs(account.id, resources)
      start = DateTime.add(DateTime.utc_now(), -600, :second)

      rows =
        for i <- 0..(headroom + 2) do
          enqueued_at = DateTime.add(start, i, :second)

          %{
            workflow_job_id: 92_000 + i,
            account_id: account.id,
            fleet_name: fleet,
            repository: "acme/app",
            status: "completed",
            conclusion: "success",
            enqueued_at: enqueued_at,
            updated_at: enqueued_at
          }
        end

      Tuist.IngestRepo.insert_all(Tuist.Runners.Job, rows)

      assert Tuist.Runners.LearnedWarmFloors.for_fleet(fleet) == headroom + 3
      assert %{learned_warm_floor: ^headroom} = Runners.scaling_signals_for_fleet(fleet)
    end

    # A burst of Air sign-ups past the Air fleet share must not size pools
    # for jobs admission will refuse, which would preempt paid warm capacity.
    test "withholds Air accounts' jobs past the Air fleet share" do
      fleet = "macos-signal-air-share"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)
      stub(Tuist.Runners.AirShare, :remaining_jobs, fn ^resources -> 1 end)

      for {account, id} <- [{account_fixture(), 91_701}, {account_fixture(), 91_702}] do
        queue_job(account, id, fleet, resources)
      end

      paid = account_fixture()
      TuistTestSupport.Fixtures.BillingFixtures.subscription_fixture(account_id: paid.id, plan: :pro)
      Concurrency.raise_to_plan_defaults(paid, :pro)
      queue_job(paid, 91_703, fleet, resources)

      assert %{queued: 2, withheld: 1} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "reports nothing withheld when every queued job is dispatchable" do
      account = account_fixture()
      fleet = "macos-signal-unblocked"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      queue_job(account, 91_601, fleet, resources)

      assert %{queued: 1, withheld: 0} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "counts each account's headroom independently" do
      account_a = account_fixture()
      account_b = account_fixture()
      fleet = "macos-signal-multi"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      headroom = Concurrency.headroom_jobs(account_a.id, resources)

      # A is parked over its cap; B queues a single claimable job. B's
      # job must still register, or one capped customer would zero out
      # the whole fleet's demand signal.
      for i <- 1..(headroom + 3) do
        queue_job(account_a, 91_200 + i, fleet, resources)
      end

      queue_job(account_b, 91_300, fleet, resources)

      assert %{queued: signal} = Runners.scaling_signals_for_fleet(fleet)
      assert signal == headroom + 1
    end

    # An unrecognised fleet has no shape to price headroom against.
    # Reporting 0 there would scale the pool to nothing; fall back to
    # the raw depth instead.
    test "falls back to raw queue depth for a fleet with no known shape" do
      account = account_fixture()
      fleet = "not-a-known-prefix"

      queue_job(account, 91_401, fleet, %{platform: :linux, vcpus: 4, memory_gb: 16})

      assert {:error, _} = Catalog.resources_for_fleet(fleet)
      assert %{queued: 1, withheld: 0} = Runners.scaling_signals_for_fleet(fleet)
    end

    # A warm sandbox pool runs no job, so its use is the template boots of its
    # image and shape, which `sandbox_events` keeps after the sandbox is
    # deleted. Each test shape is unique: the events table is shared.
    test "learns a warm macOS sandbox pool's floor from the boots of its image and shape" do
      gb = 1_000 + System.unique_integer([:positive])
      bundle = "bundle-t#{System.unique_integer([:positive])}"
      pool = "tuist-tuist-runner-pool-macos-sandbox-warm-#{gb}gb"
      bundle_pool = "tuist-tuist-runner-pool-macos-sandbox-warm-#{bundle}-#{gb}gb"
      now = DateTime.utc_now()
      burst_ago = 5_400 + now.minute * 60 + now.second

      stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

      stub(Tuist.Environment, :macos_sandbox_bundles, fn ->
        [
          %{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.6"], flagged: false},
          %{name: bundle, os_version: "macos-27", xcode_versions: ["27.2"], flagged: false}
        ]
      end)

      started = fn template, boot_source, gb, seconds_ago ->
        %{
          id: UUIDv7.generate(),
          account_id: 1,
          sandbox_id: Ecto.UUID.generate(),
          event: "started",
          source: "api",
          vcpus: 8,
          memory_mb: gb * 1024,
          workspace_gb: 30,
          boot_source: boot_source,
          duration_ms: 0,
          wait_ms: 0,
          guaranteed_cpu_milli: 0,
          error_message: "",
          node_name: "",
          template: template,
          platform: "darwin",
          repository: "",
          inserted_at: now |> DateTime.add(-seconds_ago, :second) |> DateTime.to_naive()
        }
      end

      Buffer.insert_all([
        # The default image: a burst of three about 2 h ago, 50 s apart
        # (`macos`, the default Xcode's bundle, and an event from before
        # templates were recorded), ending half past an hour so it stays in
        # one, then a warm claim 10 minutes ago.
        started.("macos", "template", gb, burst_ago + 100),
        started.("macos-bundle-26-xcode-26-6", "template", gb, burst_ago + 50),
        started.("", "template", gb, burst_ago),
        started.("macos", "warm", gb, 600),
        # Another image's boot counts only toward its own pool.
        started.("macos-#{bundle}-xcode-27-2", "template", gb, 3 * 3_600),
        # Snapshot boots never claim a warm VM, and Linux is not a Mac.
        started.("macos", "disk_snapshot", gb, 300),
        %{started.("macos", "template", gb, 300) | platform: "linux"},
        # The last boot of this shape is older than a day.
        started.("macos", "template", gb + 1, 2 * 86_400)
      ])

      # Bursts of 1, 2, 3 and 1: the 90th percentile is 3.
      assert %{learned_warm_floor: 3, hours_with_jobs: 2, cold_jobs: 4, p95_concurrent_last_hour: 1, queued: 0} =
               Runners.scaling_signals_for_fleet(pool)

      assert %{learned_warm_floor: 1, hours_with_jobs: 1, cold_jobs: 1, p95_concurrent_last_hour: 0} =
               Runners.scaling_signals_for_fleet(bundle_pool)

      assert %{learned_warm_floor: 0, hours_with_jobs: 0, cold_jobs: 0, p95_concurrent_last_hour: 0} =
               Runners.scaling_signals_for_fleet("tuist-tuist-runner-pool-macos-sandbox-warm-#{gb + 1}gb")
    end

    # A repository's Macs boot its disk snapshot, so its warm VMs must too:
    # the server keeps a pool per repository in use, on its newest snapshot
    # of the template its Macs ask for.
    test "keeps a warm pool on the snapshot of each repository in use and learns its floor" do
      gb = 2_000 + System.unique_integer([:positive])
      account = account_fixture()
      repository = "acme/app-#{System.unique_integer([:positive])}"
      image = "ghcr.io/tuist/tuist-runner@sha256:#{gb}"
      now = DateTime.utc_now()

      snapshot =
        SandboxesFixtures.disk_snapshot_fixture(
          account: account,
          repository: repository,
          platform: :darwin,
          template: "macos-xcode-27.2",
          template_tag: image
        )

      # A newer snapshot of another template, which no Mac of the repository asked for.
      newer =
        SandboxesFixtures.disk_snapshot_fixture(
          account: account,
          repository: repository,
          platform: :darwin,
          template: "macos",
          template_tag: image
        )

      Repo.update_all(from(s in Tuist.Sandboxes.DiskSnapshot, where: s.id == ^newer.id),
        set: [inserted_at: DateTime.add(now, 3600, :second)]
      )

      started = fn repository, boot_source, gb, seconds_ago ->
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          sandbox_id: Ecto.UUID.generate(),
          event: "started",
          source: "api",
          vcpus: 8,
          memory_mb: gb * 1024,
          workspace_gb: 60,
          boot_source: boot_source,
          duration_ms: 0,
          wait_ms: 0,
          guaranteed_cpu_milli: 0,
          error_message: "",
          node_name: "",
          template: if(repository == "", do: "macos", else: "macos-xcode-27.2"),
          platform: "darwin",
          repository: repository,
          inserted_at: now |> DateTime.add(-seconds_ago, :second) |> DateTime.to_naive()
        }
      end

      Buffer.insert_all([
        # Two Macs of the repository within 30 s, from its snapshot.
        started.(repository, "disk_snapshot", gb, 310),
        started.(repository, "warm", gb, 300),
        # A plain Mac of the same shape counts only toward the template pools.
        started.("", "template", gb, 300),
        # No chart pool runs this shape, so it gets no pool.
        started.(repository, "disk_snapshot", gb + 1, 300)
      ])

      helm_labels = %{
        "tuist.dev/macos-sandbox-warm" => "true",
        "tuist.dev/managed-by" => "helm",
        "tuist.dev/xcode-bundle" => "bundle-27"
      }

      template_pool = %{
        "metadata" => %{"name" => "tuist-tuist-runner-pool-macos-sandbox-warm-bundle-27-#{gb}gb", "labels" => helm_labels},
        "spec" => %{
          "image" => image,
          "podMemoryMB" => gb * 1024,
          "replicas" => 2,
          "dispatchLabel" => "warm",
          "autoscaling" => %{"maxReplicas" => 2}
        }
      }

      stale = "macos-warm-#{Ecto.UUID.generate()}"

      stale_pool = %{
        "metadata" => %{"name" => stale, "labels" => %{"tuist.dev/macos-sandbox-repository-pool" => "true"}},
        "spec" => %{}
      }

      stub(K8sClient, :list_runner_pools, fn _namespace -> {:ok, [template_pool, stale_pool]} end)
      test_pid = self()

      stub(K8sClient, :apply, fn manifest ->
        send(test_pid, {:applied, manifest})
        {:ok, manifest}
      end)

      stub(K8sClient, :delete, fn path ->
        send(test_pid, {:deleted, path})
        :ok
      end)

      assert :ok = Tuist.Runners.MacosSandboxWarmPools.sync()

      name = "macos-warm-#{snapshot.id}-#{gb}gb"

      assert_received {:applied,
                       %{
                         "metadata" => %{"name" => ^name, "labels" => labels, "annotations" => annotations},
                         "spec" => spec
                       }}

      refute_received {:applied, _another}
      assert annotations == %{"tuist.dev/macos-sandbox-snapshot" => snapshot.id}
      assert labels["tuist.dev/macos-sandbox-warm"] == "true"
      # An image rollout moves pools by these labels; this one stays on its snapshot's image.
      refute Map.has_key?(labels, "tuist.dev/xcode-bundle")
      assert %{"image" => ^image, "dispatchLabel" => ^name, "autoscaling" => %{"maxReplicas" => 2}} = spec
      refute Map.has_key?(spec, "replicas")
      assert_received {:deleted, path}
      assert String.ends_with?(path, "/runnerpools/#{stale}")

      assert %{learned_warm_floor: 2, cold_jobs: 2, p95_concurrent_last_hour: 1} =
               Runners.scaling_signals_for_fleet(name)

      assert %{learned_warm_floor: 1, cold_jobs: 1} =
               Runners.scaling_signals_for_fleet("tuist-tuist-runner-pool-macos-sandbox-warm-#{gb}gb")
    end

    # A custom volume an earlier `CI / build` job of acme/cli attached.
    defp used_volume(account, opts \\ []) do
      stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      volume =
        Repo.insert!(%Volume{
          account_id: account.id,
          repository: "acme/cli",
          scope_id: "123",
          key: "lfs-objects",
          platform: "macos",
          architecture: "arm64",
          uid: 501
        })

      workflow_job_id = System.unique_integer([:positive])

      Repo.insert!(%WorkflowJob{
        workflow_job_id: workflow_job_id,
        workflow_run_id: 1,
        account_id: account.id,
        fleet_name: Keyword.get(opts, :fleet, "test"),
        status: "completed",
        repository: "acme/cli",
        workflow_name: "CI",
        job_name: "build",
        enqueued_at: DateTime.utc_now()
      })

      Repo.insert!(%Usage{
        volume_id: volume.id,
        generation: 1,
        workflow_job_id: workflow_job_id,
        workflow_run_id: 1,
        pod_name: "pod",
        pod_uid: "pod-#{workflow_job_id}",
        node_name: Keyword.get(opts, :node, "mac-01"),
        can_publish: true,
        inserted_at: DateTime.utc_now(:second)
      })

      volume
    end

    test "prefers a Node holding the volumes a queued macOS job is predicted to attach" do
      account = account_fixture()
      volume = used_volume(account)
      fleet = "macos-signal-volumes"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)
      label = "tuist.dev/cache-volume-" <> String.slice(CacheVolumes.scope(volume), 0, 48)

      stub(K8sClient, :get_runner_pool, fn _namespace, ^fleet -> {:ok, %{"spec" => %{"fleetSelector" => "rack"}}} end)

      stub(K8sClient, :list_nodes, fn "tuist.dev/fleet=rack" ->
        {:ok,
         %{
           "items" => [
             %{"metadata" => %{"name" => "mac-01", "labels" => %{label => "true"}}},
             %{"metadata" => %{"name" => "mac-02", "labels" => %{}}}
           ]
         }}
      end)

      queue_job(account, 91_701, fleet, resources)

      assert %{preferred_nodes: ["mac-01"]} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "places warm spares from recent served demand, but never alongside queued preferences" do
      fleet = "macos-signal-recent-volumes"
      account = account_fixture()
      recent = used_volume(account, fleet: fleet)
      queued_account = account_fixture()
      queued_volume = used_volume(queued_account, node: "mac-02")
      label = fn volume -> "tuist.dev/cache-volume-" <> String.slice(CacheVolumes.scope(volume), 0, 48) end

      stub(K8sClient, :get_runner_pool, fn _namespace, ^fleet -> {:ok, %{"spec" => %{"fleetSelector" => "rack"}}} end)

      stub(K8sClient, :list_nodes, fn "tuist.dev/fleet=rack" ->
        {:ok,
         %{
           "items" => [
             %{"metadata" => %{"name" => "mac-01", "labels" => %{label.(recent) => "true"}}},
             %{"metadata" => %{"name" => "mac-02", "labels" => %{label.(queued_volume) => "true"}}}
           ]
         }}
      end)

      assert %{queued: 0, preferred_nodes: [], recent_preferred_nodes: ["mac-01"]} =
               Runners.scaling_signals_for_fleet(fleet)

      {:ok, resources} = Catalog.resources_for_fleet(fleet)
      queue_job(queued_account, 91_703, fleet, resources)

      assert %{preferred_nodes: ["mac-02"], recent_preferred_nodes: []} = Runners.scaling_signals_for_fleet(fleet)
    end

    test "prefers no Node for a Linux fleet, whose Pods are placed ahead of demand" do
      account = account_fixture()
      used_volume(account)
      fleet = "linux-signal-volumes"
      {:ok, resources} = Catalog.resources_for_fleet(fleet)

      queue_job(account, 91_702, fleet, resources)

      assert %{preferred_nodes: []} = Runners.scaling_signals_for_fleet(fleet)
    end
  end

  describe "dispatch_for_sa/2 provider selection" do
    # The seam between the two lanes: the candidate's `provider` is what
    # decides which credential a Pod is handed, and everything after the
    # mint is shared. A regression here would hand a Buildkite job a
    # GitHub JIT config, which the VM cannot use for anything.
    defp buildkite_candidate(account) do
      %{
        workflow_job_id: 1_000_000_000_000_777,
        provider: "buildkite",
        account_id: account.id,
        fleet_name: "fleet-a",
        repository: "ios",
        workflow_run_id: 42,
        run_attempt: 1,
        workflow_name: "ios",
        job_name: "test",
        head_branch: "main",
        head_sha: "",
        platform: "macos",
        vcpus: 4,
        memory_gb: 16,
        requested_dispatch_label: "tuist-macos",
        enqueued_at: DateTime.utc_now()
      }
    end

    test "mints a Buildkite acquisition token for a Buildkite candidate" do
      %{account: account} = organization_fixture(preload: [:account])
      candidate = buildkite_candidate(account)
      image = "ghcr.io/tuist/tuist-runner@sha256:current"

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", image)}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [candidate]} end)

      expect(Claims, :attempt, fn _job_id, _account_id, "fleet-a", "pod-1", resources, nil ->
        assert resources == %{platform: :macos, vcpus: 4, memory_gb: 16}
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      expect(Jobs, :record_claimed, fn ^candidate, "pod-1", _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "tuist-macos", runner_labels: ["self-hosted", "macOS", "ARM64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      # GitHub is never consulted for a Buildkite job, in either the mint
      # or the fork check.
      reject(&GitHubClient.generate_jit_config/3)
      reject(&GitHubClient.get_workflow_run/1)

      expect(Buildkite, :mint_acquisition, fn account_id, job_id ->
        assert account_id == account.id
        assert job_id == candidate.workflow_job_id

        {:ok,
         %{
           token: "bkjat_opaque",
           job_uuid: "job-uuid",
           organization_slug: "acme",
           report_token: "report-token"
         }}
      end)

      stub(Buildkite, :job_trusted?, fn _account_id, _job_id -> true end)
      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> :ok end)
      stub(Claims, :record_execution, fn _runner_name, _job_id, _account_id -> :matched end)

      assert {:ok, %{credential: credential}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert credential.kind == :buildkite
      assert credential.token == "bkjat_opaque"
      assert credential.job_uuid == "job-uuid"
      # The job needs this to report its own log and outcome; without it
      # the Linux fleet would have no way to report at all.
      assert credential.report_token == "report-token"
    end

    defp stub_api_dispatch(account, candidate) do
      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", "ghcr.io/tuist/tuist-runner@sha256:current")}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      stub(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], _excluded, _k -> {:ok, [candidate]} end)

      stub(Claims, :attempt, fn _job_id, _account_id, "fleet-a", "pod-1", _resources, nil ->
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      stub(Jobs, :record_claimed, fn ^candidate, "pod-1", _claimed_at -> :ok end)

      stub(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "tuist-linux", runner_labels: ["self-hosted", "Linux", "X64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      expect(APIJobs, :mint_acquisition, fn account_id, job_id ->
        assert account_id == account.id
        assert job_id == candidate.workflow_job_id
        {:ok, %{"script" => "make test", "secrets" => %{"TOKEN" => "secret"}}}
      end)

      stub(APIJobs, :dispatch_started, fn _job_id -> :ok end)
      stub(Claims, :record_execution, fn _runner_name, _job_id, _account_id -> :matched end)
    end

    test "clears an API job's payload once its dispatch commits" do
      %{account: account} = organization_fixture(preload: [:account])
      candidate = %{buildkite_candidate(account) | provider: "api", platform: "linux"}
      stub_api_dispatch(account, candidate)
      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> :ok end)

      expect(APIJobs, :purge_payload, fn job_id ->
        assert job_id == candidate.workflow_job_id
        :ok
      end)

      assert {:ok, %{credential: %{kind: :api}}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "does not discard dispatched secrets before the rollout gate is enabled" do
      stub(FeatureFlags, :runner_payload_minimization_enabled?, fn -> false end)
      %{account: account} = organization_fixture(preload: [:account])
      candidate = %{buildkite_candidate(account) | provider: "api", platform: "linux"}
      stub_api_dispatch(account, candidate)
      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> :ok end)
      reject(&APIJobs.purge_payload/1)
      reject(&GitLab.strip_dispatched_payload/1)

      assert {:ok, %{credential: %{kind: :api}}} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "keeps an API job's payload when its dispatch fails before committing, so the retry can mint it" do
      %{account: account} = organization_fixture(preload: [:account])
      candidate = %{buildkite_candidate(account) | provider: "api", platform: "linux"}
      stub_api_dispatch(account, candidate)
      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> raise "ClickHouse unavailable" end)
      stub(Claims, :release, fn _job_id, _claimed_at, _reason -> :ok end)
      reject(&APIJobs.purge_payload/1)

      assert {:error, _} = Runners.dispatch_for_sa("tuist-runners", "pod-1")
    end

    test "dispatches the exact GitLab assignment with an execution binding and no cache grant" do
      %{account: account} = organization_fixture(preload: [:account])
      candidate = %{buildkite_candidate(account) | provider: "gitlab"}
      image = "ghcr.io/tuist/tuist-runner@sha256:current"

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", image)}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [candidate]} end)

      expect(Claims, :attempt, fn _job_id, _account_id, "fleet-a", "pod-1", resources, nil ->
        assert resources == %{platform: :macos, vcpus: 4, memory_gb: 16}
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      expect(Jobs, :record_claimed, fn ^candidate, "pod-1", _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "tuist-macos", runner_labels: ["self-hosted", "macOS", "ARM64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      # GitHub is never consulted for a GitLab job, in either the mint
      # or the fork check.
      reject(&GitHubClient.generate_jit_config/3)
      reject(&GitHubClient.get_workflow_run/1)

      expect(GitLab, :mint_acquisition, fn account_id, job_id ->
        assert account_id == account.id
        assert job_id == candidate.workflow_job_id

        {:ok,
         %{
           url: "https://gitlab.com",
           payload: %{"id" => 42, "token" => "job-token"},
           report_token: "report-token"
         }}
      end)

      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> :ok end)

      expect(Claims, :record_execution, fn _runner_name, job_id, account_id ->
        assert job_id == candidate.workflow_job_id
        assert account_id == account.id
        :matched
      end)

      # Only once the dispatch committed: an earlier failure requeues the job,
      # and the next dispatch mints from the full payload.
      expect(GitLab, :strip_dispatched_payload, fn job_id ->
        assert job_id == candidate.workflow_job_id
        :ok
      end)

      assert {:ok, %{credential: credential, cache_signing_grant: nil}} =
               Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert credential.kind == :gitlab
      assert credential.payload == %{"id" => 42, "token" => "job-token"}
      # The job needs this to report its own log and outcome; without it
      # the Linux fleet would have no way to report at all.
      assert credential.report_token == "report-token"
    end

    test "records the runner-to-job binding at dispatch rather than waiting on a webhook" do
      %{account: account} = organization_fixture(preload: [:account])
      candidate = buildkite_candidate(account)
      image = "ghcr.io/tuist/tuist-runner@sha256:current"
      test_pid = self()

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-1" ->
        {:ok, pod_with_image("pod-1", image)}
      end)

      expect(K8sClient, :get_service_account, fn "tuist-runners", "pod-1" ->
        {:ok, sa_with_pool_label("pod-1", "fleet-a")}
      end)

      expect(K8sClient, :get_runner_pool, fn "tuist-runners", "fleet-a" -> {:error, :not_found} end)
      expect(Jobs, :pick_queued_top_k, fn "fleet-a", [], [], [], _k -> {:ok, [candidate]} end)

      expect(Claims, :attempt, fn _job_id, _account_id, _fleet, _pod, _resources, nil ->
        {:ok, %{claimed_at: DateTime.utc_now()}}
      end)

      expect(Jobs, :record_claimed, fn ^candidate, "pod-1", _claimed_at -> :ok end)

      expect(Dispatch, :pool_summary_by_name, fn "fleet-a" ->
        {:ok, %{dispatch_label: "tuist-macos", runner_labels: ["self-hosted", "macOS", "ARM64"]}}
      end)

      stub(K8sClient, :patch_pod, fn _ns, _pod, _patch -> {:ok, %{}} end)

      stub(Buildkite, :mint_acquisition, fn _account_id, _job_id ->
        {:ok,
         %{
           token: "bkjat_opaque",
           job_uuid: "job-uuid",
           organization_slug: "acme",
           report_token: "report-token"
         }}
      end)

      stub(Buildkite, :job_trusted?, fn _account_id, _job_id -> true end)
      stub(Claims, :mark_running, fn _job_id, _runner_name, _claimed_at -> :ok end)
      stub(Jobs, :record_running, fn _job_id, _runner_name -> :ok end)

      expect(Claims, :record_execution, fn _runner_name, job_id, account_id ->
        send(test_pid, {:execution_recorded, job_id, account_id})
        :matched
      end)

      assert {:ok, _dispatched} = Runners.dispatch_for_sa("tuist-runners", "pod-1")

      assert_received {:execution_recorded, job_id, account_id}
      assert job_id == candidate.workflow_job_id
      assert account_id == account.id
    end
  end
end
