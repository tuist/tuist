defmodule Tuist.Runners.CacheVolumesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Mimic

  alias Tuist.Environment
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners
  alias Tuist.Runners.APIJobs.Job, as: APIJob
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.CacheGrant
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.CacheVolumes.Measurement
  alias Tuist.Runners.CacheVolumes.Query
  alias Tuist.Runners.CacheVolumes.SavedSize
  alias Tuist.Runners.CacheVolumes.Usage
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.JobCompletion
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Sites
  alias Tuist.Runners.VolumeHeads
  alias Tuist.Runners.VolumePlacement
  alias Tuist.Runners.Workers.ExecutionLookupWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(Environment, :runner_cache_volumes_enabled?, fn _ -> true end)
    account = AccountsFixtures.account_fixture()

    %{
      account: account,
      job: %{
        account_id: account.id,
        workflow_job_id: System.unique_integer([:positive]),
        workflow_run_id: 321,
        run_attempt: 1,
        repository: "org/repo"
      }
    }
  end

  describe "saved cache size history" do
    test "records only the saved head, deduplicates retries and records clearing", %{job: job, account: account} do
      now = ~U[2026-10-27 10:00:00.000000Z]
      stub(DateTime, :utc_now, fn -> now end)
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
      complete(job)
      publish_report("node", first.id, %{"size_bytes" => 1024})
      publish_report("node", first.id, %{"size_bytes" => 1024})
      id = volume(account).id

      sizes = fn ->
        Repo.all(from(s in SavedSize, where: s.volume_id == ^id, order_by: s.id, select: s.size_bytes))
      end

      assert sizes.() == [0, nil, 1024]

      {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs("clone"))
      CacheVolumes.report("node", clone.id, Map.put(report(), "size_bytes", 8192))
      assert sizes.() == [0, nil, 1024]
      assert [%{used_bytes: 1024}] = CacheVolumes.saved_size_history(account.id, id, {now, now})

      later = DateTime.add(now, 3600)
      stub(DateTime, :utc_now, fn -> later end)
      assert {:ok, _} = CacheVolumes.delete(account.id, id)
      assert {:ok, _} = CacheVolumes.delete(account.id, id)
      CacheVolumes.report("node", first.id, %{"state" => "deleted"})
      assert sizes.() == [0, nil, 1024, 0]
      assert Enum.map(CacheVolumes.saved_size_history(account.id, id, {now, later}), & &1.used_bytes) == [1024, 0]
      assert [] == CacheVolumes.saved_size_history(AccountsFixtures.account_fixture().id, id, {now, later})
    end

    test "replacement changes the saved size while deleting the old copy does not", %{job: job, account: account} do
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
      complete(job)
      publish_report("node", first.id)
      {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
      CacheVolumes.report("node", next.id, Map.put(report(), "size_bytes", 8192))
      publish_report("node", next.id, %{"size_bytes" => 8192})
      CacheVolumes.report("node", first.id, %{"state" => "deleted"})
      now = DateTime.utc_now()
      assert [%{used_bytes: 8192}] = CacheVolumes.saved_size_history(account.id, volume(account).id, {now, now})
    end

    test "rolled-back allocation cannot leave saved-size observations", %{job: job, account: account} do
      assert {:error, :cancelled} =
               Repo.transaction(fn ->
                 {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), attrs())
                 Repo.rollback(:cancelled)
               end)

      refute Repo.exists?(
               from(s in SavedSize, join: v in Volume, on: s.volume_id == v.id, where: v.account_id == ^account.id)
             )
    end

    test "a stale publication cannot change saved-size history", %{job: job, account: account} do
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
      {:ok, stale} = CacheVolumes.allocate_for_job(job, identity(), attrs("stale"))
      complete(job)
      publish_report("node", first.id)
      id = volume(account).id
      before = Repo.all(from(s in SavedSize, where: s.volume_id == ^id))
      CacheVolumes.report("node", stale.id, Map.put(report(), "size_bytes", 8192))
      publish_report("node", stale.id, %{"size_bytes" => 8192})
      assert Repo.all(from(s in SavedSize, where: s.volume_id == ^id)) == before
    end

    test "expiry and saved-head deletion record zero", %{job: job, account: account} do
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
      complete(job)
      publish_report("node", first.id)
      saved = volume(account)
      later = DateTime.add(DateTime.utc_now(), 8 * 86_400)
      assert {:ok, 1} = CacheVolumes.expire_inactive(later)
      assert [%{used_bytes: 0}] = CacheVolumes.saved_size_history(account.id, saved.id, {later, later})

      {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("next"), :key, "second"))
      publish_report("node", next.id)
      CacheVolumes.report("node", next.id, %{"state" => "deleted"})
      now = DateTime.utc_now()
      id = Repo.get!(Usage, next.id).volume_id
      assert [%{used_bytes: 0}] = CacheVolumes.saved_size_history(account.id, id, {now, now})
    end

    test "carries a baseline forward, preserves unknowns, and excludes future data", %{job: job, account: account} do
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
      id = Repo.get!(Usage, first.id).volume_id
      Repo.delete_all(from(s in SavedSize, where: s.volume_id == ^id))
      start = ~U[2026-10-20 00:00:00.000000Z]

      for {offset, size} <- [{-3600, 100}, {1800, nil}, {7200, 0}, {10_800, 200}] do
        Repo.insert!(%SavedSize{volume_id: id, size_bytes: size, observed_at: DateTime.add(start, offset)})
      end

      finish = DateTime.add(start, 9000)
      points = CacheVolumes.saved_size_history(account.id, id, {start, finish})
      assert Enum.map(points, & &1.used_bytes) == [100, nil, 0, 0]
      assert List.first(points).at == start
      assert List.last(points).at == finish

      assert CacheVolumes.saved_size_history(account.id, id, {DateTime.add(start, -7200), DateTime.add(start, -3601)}) ==
               []
    end

    test "retention preserves the last old observation as the next range baseline", %{job: job, account: account} do
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
      id = Repo.get!(Usage, first.id).volume_id
      Repo.delete_all(from(s in SavedSize, where: s.volume_id == ^id))
      now = DateTime.utc_now()

      for {days, size} <- [{100, 100}, {95, 200}, {80, 300}] do
        Repo.insert!(%SavedSize{volume_id: id, size_bytes: size, observed_at: DateTime.add(now, -days * 86_400)})
      end

      CacheVolumes.prune_history()

      assert Repo.all(from(s in SavedSize, where: s.volume_id == ^id, order_by: s.observed_at, select: s.size_bytes)) == [
               200,
               300
             ]

      start = DateTime.add(now, -90 * 86_400)
      assert [%{used_bytes: 200}] = CacheVolumes.saved_size_history(account.id, id, {start, start})
    end
  end

  defp building_image(account) do
    Repo.insert!(%Tuist.Images.Image{
      account_id: account.id,
      name: "built-#{System.unique_integer([:positive])}",
      dockerfile: "FROM docker.io/library/ubuntu:24.04\n",
      state: "building",
      build_id: Ecto.UUID.generate()
    })
  end

  defp build_params(image, suffix \\ "abcde") do
    %{
      "pod_name" => "source-#{image.build_id}-#{suffix}",
      "pod_uid" => "uid-#{image.build_id}-#{suffix}",
      "node_name" => "node",
      "architecture" => "amd64",
      "uid" => 0
    }
  end

  defp identity, do: %{repository_id: 123, trusted: true, same_repository: true}

  defp attrs(pod \\ "pod", node \\ "node"),
    do: %{pod_name: pod, pod_uid: pod, node_name: node, key: "gradle/caches", architecture: "amd64", uid: 1001}

  defp report(state \\ "active", gone \\ true),
    do: %{
      "state" => state,
      "gone" => gone,
      "warm" => false,
      "size_bytes" => 1024,
      "capacity_bytes" => 2048,
      "attach_ms" => 10
    }

  defp publish_report(node, id, sizes \\ %{}) do
    usage = Repo.get!(Usage, id)
    digest = :sha |> :crypto.hash(id) |> Base.encode16(case: :lower)
    content = :sha256 |> :crypto.hash(id) |> Base.encode16(case: :lower)

    if usage.status != "published" do
      CacheVolumes.image(node, id, %{"operation" => "publish", "image_digest" => digest, "content_digest" => content})
    end

    CacheVolumes.report(node, id, Map.merge(report("sealed"), sizes))
  end

  defp complete(job, conclusion \\ "success") do
    Repo.insert!(%JobCompletion{
      workflow_job_id: job.workflow_job_id,
      account_id: job.account_id,
      conclusion: conclusion,
      completed_at: DateTime.truncate(DateTime.utc_now(), :second)
    })
  end

  defp volume(account), do: Repo.one!(from(v in Volume, where: v.account_id == ^account.id))

  defp main_identity, do: Map.merge(identity(), %{default_branch: "main", writer_branch: "main"})

  defp branch_identity(branch), do: Map.merge(main_identity(), %{trusted: false, writer_branch: branch})

  defp set_policy(profile, attrs) do
    {:ok, profile} = Profiles.update(Repo.get!(Profile, profile.id), attrs)
    profile
  end

  defp published_mac_volumes(job, keys) do
    uses =
      for key <- keys do
        {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), Map.merge(attrs(key), %{key: key, platform: "macos"}))
        use
      end

    complete(job)

    for use <- uses do
      assert {:ok, %{action: "keep"}} = publish_report("node", use.id)
      Repo.get!(Usage, use.id).volume_id
    end
  end

  # Moves the volume's publishing use to the earliest of `hours` and adds a use by
  # a job of another workflow run at each of the others.
  defp used_hours_ago(volume_id, now, hours) do
    [first | rest] =
      hours |> Enum.sort(:desc) |> Enum.map(&(now |> DateTime.add(-&1 * 60 * 60, :second) |> DateTime.truncate(:second)))

    Repo.update_all(from(u in Usage, where: u.volume_id == ^volume_id), set: [inserted_at: first])
    Enum.each(rest, &insert_use(volume_id, &1))
  end

  defp insert_use(volume_id, at, workflow_run_id \\ System.unique_integer([:positive])) do
    pod = "pod-#{System.unique_integer([:positive])}"

    Repo.insert!(%Usage{
      volume_id: volume_id,
      generation: Repo.get!(Volume, volume_id).generation,
      workflow_job_id: System.unique_integer([:positive]),
      workflow_run_id: workflow_run_id,
      pod_name: pod,
      pod_uid: pod,
      node_name: "node",
      can_publish: false,
      inserted_at: at,
      updated_at: at
    })
  end

  defp listed_volumes(node_names, now) do
    for head <- CacheVolumes.prefetch_heads("macos", node_names, now),
        do: {Repo.get!(Usage, head.id).volume_id, head.reason}
  end

  test "allocations carry the size the host creates the volume at", %{job: job} do
    assert {:ok, %{volume_bytes: 20_000_000_000}} = CacheVolumes.allocate_for_job(job, identity(), attrs("custom"))

    assert {:ok, %{volume_bytes: 30_000_000_000}} =
             CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("xcode"), :key, "tuist-xcode"))

    assert {:ok, %{volume_bytes: 30_000_000_000}} =
             CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("rider"), :key, "tuist-xcode-rider"))
  end

  test "Linux allocation remains idempotent with the format conflict target", %{job: job} do
    {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    volume = Repo.get!(Volume, Repo.get!(Usage, use.id).volume_id)
    fields = [:account_id, :provider, :provider_instance, :scope_id, :key, :platform, :format, :architecture, :uid]

    row =
      volume
      |> Map.take(fields ++ [:repository_id, :repository, :inserted_at, :updated_at])
      |> Map.put(:id, Ecto.UUID.generate())

    assert {0, _} = Repo.insert_all(Volume, [row], on_conflict: :nothing, conflict_target: fields)
    assert Repo.get!(Volume, volume.id).platform == "linux"
  end

  test "macOS identities are separate while existing Linux UUIDs and other volumes' heads survive", %{
    job: job,
    account: account
  } do
    {:ok, linux} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    linux_name = CacheVolumes.storage_name(Repo.get!(Volume, Repo.get!(Usage, linux.id).volume_id))
    assert {:ok, _} = VolumeHeads.bump_head(account.id, "node", String.duplicate("a", 40), 0, linux_name)
    {:ok, mac} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs(), :platform, "macos"))
    refute mac.scope == linux.scope
    assert length(CacheVolumes.list(account.id).volumes) == 2
    mac_volume = Repo.get!(Volume, Repo.get!(Usage, mac.id).volume_id)
    assert mac_volume.platform == "macos"
    assert String.starts_with?(CacheVolumes.storage_name(mac_volume), "macos-")
    assert VolumeHeads.valid_storage_volume_name?(CacheVolumes.storage_name(mac_volume))
    {:ok, again} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert again.id == linux.id
    assert {:ok, _} = CacheVolumes.report("node", mac.id, report())
    complete(job)
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", mac.id, report())
    CacheVolumes.delete(account.id, mac_volume.id)

    assert {:error, :conflict} =
             CacheVolumes.image("node", mac.id, %{
               "operation" => "publish",
               "image_digest" => String.duplicate("b", 40),
               "content_digest" => String.duplicate("c", 64)
             })

    assert VolumeHeads.get_head(account.id, linux_name).generation == 1
  end

  test "allocation derives macOS from the executed session, ignoring guest platform", %{account: account, job: job} do
    Repo.insert!(%Buildkite.Installation{
      account_id: account.id,
      organization_slug: "org",
      stack_key: "mac-#{account.id}",
      agent_token: "test"
    })

    Repo.insert!(%Buildkite.Job{
      account_id: account.id,
      job_uuid: Ecto.UUID.generate(),
      workflow_job_id: job.workflow_job_id,
      build_uuid: Ecto.UUID.generate(),
      build_number: 42,
      organization_slug: "org",
      pipeline_slug: "pipeline",
      queue_key: "queue",
      cache_volume_identity: %{
        "provider" => "buildkite",
        "provider_instance" => "org-id",
        "scope_id" => "pipeline-id",
        "trusted" => true
      }
    })

    Repo.insert!(
      struct(
        WorkflowJob,
        Map.merge(job, %{provider: "buildkite", status: "running", fleet_name: "macos", enqueued_at: DateTime.utc_now()})
      )
    )

    session =
      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: job.workflow_job_id,
        executed_workflow_job_id: job.workflow_job_id,
        fleet_name: "macos",
        pod_name: "mac-pod",
        node_name: "mac-node",
        platform: :macos,
        vcpus: 2,
        memory_gb: 8,
        billing_multiplier: 10_000,
        started_at: DateTime.utc_now()
      })

    params = %{
      "pod_name" => "mac-pod",
      "pod_uid" => "mac-uid",
      "node_name" => "mac-node",
      "key" => "gradle",
      "architecture" => "arm64",
      "uid" => 501,
      "platform" => "linux"
    }

    expect(Environment, :runner_cache_volumes_enabled?, fn :macos -> false end)
    assert {:error, :unavailable} = CacheVolumes.allocate(params)
    expect(Environment, :runner_cache_volumes_enabled?, fn :macos -> true end)
    assert {:ok, use} = CacheVolumes.allocate(params)
    assert Repo.get!(Volume, Repo.get!(Usage, use.id).volume_id).platform == "macos"
    assert use.format == nil

    # A macOS 27 guest's volume is an ASIF disk: its own lineage, never the
    # share image's HEAD.
    expect(Environment, :runner_cache_volumes_enabled?, 2, fn :macos -> true end)
    assert {:ok, disk} = CacheVolumes.allocate(Map.put(params, "format", "asif"))
    assert disk.format == "asif"
    refute disk.scope == use.scope
    assert Repo.get!(Volume, Repo.get!(Usage, disk.id).volume_id).format == "asif"
    assert {:error, :unavailable} = CacheVolumes.allocate(Map.put(params, "format", "qcow2"))

    Repo.update!(Ecto.Changeset.change(session, ended_at: DateTime.utc_now()))
    assert {:error, :unavailable} = CacheVolumes.allocate(params)
  end

  test "a Linux volume the host mounts never shares a lineage with one a guest wrote", %{account: account, job: job} do
    Repo.insert!(%Buildkite.Installation{
      account_id: account.id,
      organization_slug: "org",
      stack_key: "linux-#{account.id}",
      agent_token: "test"
    })

    Repo.insert!(%Buildkite.Job{
      account_id: account.id,
      job_uuid: Ecto.UUID.generate(),
      workflow_job_id: job.workflow_job_id,
      build_uuid: Ecto.UUID.generate(),
      build_number: 42,
      organization_slug: "org",
      pipeline_slug: "pipeline",
      queue_key: "queue",
      cache_volume_identity: %{
        "provider" => "buildkite",
        "provider_instance" => "org-id",
        "scope_id" => "pipeline-id",
        "trusted" => true
      }
    })

    Repo.insert!(
      struct(
        WorkflowJob,
        Map.merge(job, %{provider: "buildkite", status: "running", fleet_name: "linux", enqueued_at: DateTime.utc_now()})
      )
    )

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: job.workflow_job_id,
      executed_workflow_job_id: job.workflow_job_id,
      fleet_name: "linux",
      pod_name: "linux-pod",
      node_name: "node",
      platform: :linux,
      vcpus: 2,
      memory_gb: 8,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now()
    })

    params = %{
      "pod_name" => "linux-pod",
      "pod_uid" => "linux-uid",
      "node_name" => "node",
      "key" => "gradle",
      "architecture" => "amd64",
      "uid" => 1001
    }

    # Existing rows (`sparse`) are the lineage guest-mounted uses publish into.
    assert {:ok, guest} = CacheVolumes.allocate(params)
    assert Repo.get!(Volume, Repo.get!(Usage, guest.id).volume_id).format == "sparse"

    assert {:ok, host} = CacheVolumes.allocate(Map.put(params, "mount", "host"))
    refute host.scope == guest.scope
    assert Repo.get!(Volume, Repo.get!(Usage, host.id).volume_id).format == "host"
    assert host.format == nil

    # Only the agent names the mode; a guest cannot pick the host lineage by format.
    assert {:error, :unavailable} = CacheVolumes.allocate(Map.put(params, "format", "host"))
  end

  test "the executed binding admits a job whose own row has not reached running yet", %{account: account, job: job} do
    Repo.insert!(%Buildkite.Installation{
      account_id: account.id,
      organization_slug: "org",
      stack_key: "linux-#{account.id}",
      agent_token: "test"
    })

    Repo.insert!(%Buildkite.Job{
      account_id: account.id,
      job_uuid: Ecto.UUID.generate(),
      workflow_job_id: job.workflow_job_id,
      build_uuid: Ecto.UUID.generate(),
      build_number: 42,
      organization_slug: "org",
      pipeline_slug: "pipeline",
      queue_key: "queue",
      cache_volume_identity: %{
        "provider" => "buildkite",
        "provider_instance" => "org-id",
        "scope_id" => "pipeline-id",
        "trusted" => true
      }
    })

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: System.unique_integer([:positive]),
      executed_workflow_job_id: job.workflow_job_id,
      fleet_name: "linux",
      pod_name: "displaced-pod",
      node_name: "node",
      platform: :linux,
      vcpus: 2,
      memory_gb: 8,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now()
    })

    params = %{
      "pod_name" => "displaced-pod",
      "pod_uid" => "displaced-uid",
      "node_name" => "node",
      "key" => "gradle",
      "architecture" => "amd64",
      "uid" => 1001
    }

    assert {:error, :pending} = CacheVolumes.allocate(params)
    refute_enqueued(worker: ExecutionLookupWorker)

    row =
      Repo.insert!(
        struct(
          WorkflowJob,
          Map.merge(job, %{
            provider: "buildkite",
            status: "claimed",
            pod_name: "other-pod",
            fleet_name: "linux",
            enqueued_at: DateTime.utc_now()
          })
        )
      )

    assert {:ok, _} = CacheVolumes.allocate(params)

    row = Repo.update!(Ecto.Changeset.change(row, status: "queued", pod_name: nil))
    assert {:ok, _} = CacheVolumes.allocate(params)

    Repo.update!(Ecto.Changeset.change(row, status: "completed"))
    assert {:error, :unavailable} = CacheVolumes.allocate(params)
  end

  for platform <- [:linux, :macos] do
    @session_platform platform
    test "only an open #{@session_platform} session waiting for execution attribution is retryable", %{
      account: account,
      job: job
    } do
      session =
        Repo.insert!(%RunnerSession{
          account_id: account.id,
          workflow_job_id: job.workflow_job_id,
          fleet_name: "linux",
          pod_name: "pending-pod",
          node_name: "node",
          platform: @session_platform,
          vcpus: 2,
          memory_gb: 8,
          billing_multiplier: 10_000,
          started_at: DateTime.utc_now()
        })

      params = %{
        "pod_name" => "pending-pod",
        "pod_uid" => "uid",
        "node_name" => "node",
        "key" => "gradle",
        "architecture" => "amd64",
        "uid" => 1001
      }

      expect(Environment, :runner_cache_volumes_enabled?, fn platform ->
        assert platform == @session_platform
        false
      end)

      assert {:error, :unavailable} = CacheVolumes.allocate(params)
      assert {:error, :pending} = CacheVolumes.allocate(params)
      assert_enqueued(worker: ExecutionLookupWorker, args: %{session_id: session.id})
      assert {:error, :unavailable} = CacheVolumes.allocate(%{params | "node_name" => "other"})
      assert {:error, :unavailable} = CacheVolumes.allocate(%{params | "pod_name" => "unknown"})
      assert CacheVolumes.list(account.id).volumes == []

      Repo.update!(Ecto.Changeset.change(session, ended_at: DateTime.utc_now()))
      assert {:error, :unavailable} = CacheVolumes.allocate(params)
    end
  end

  test "only one concurrent base can publish through the shared macOS HEAD", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    {:ok, stale} = CacheVolumes.allocate_for_job(job, identity(), attrs("stale"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    assert {:ok, %{action: "delete"}} = publish_report("node", stale.id)
    assert volume(account).head_id == first.id
    name = CacheVolumes.storage_name(volume(account))
    assert %{generation: 1} = VolumeHeads.get_head(account.id, name)
    {:ok, warm} = CacheVolumes.allocate_for_job(job, identity(), attrs("warm"))
    assert warm.base_generation == 1
    assert warm.content_digest == Repo.get!(Usage, first.id).content_digest
  end

  test "sealed reports alone cannot publish and cleared images cannot be retried", %{job: job, account: account} do
    {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", use.id, report("sealed"))
    assert is_nil(volume(account).head_id)
    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
    assert {:ok, %{action: "keep"}} = publish_report("node", next.id)
    saved = Repo.get!(Usage, next.id)
    params = %{"operation" => "publish", "image_digest" => saved.image_digest, "content_digest" => saved.content_digest}
    assert {:ok, %{generation: 1}} = CacheVolumes.image("node", next.id, params)
    assert {:error, :not_found} = CacheVolumes.image("other-node", next.id, params)
    old_name = CacheVolumes.storage_name(volume(account))
    CacheVolumes.delete(account.id, volume(account).id)
    assert {:error, :conflict} = CacheVolumes.image("node", next.id, params)
    assert is_nil(VolumeHeads.get_head(account.id, old_name))
    {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), attrs("cold"))
    assert cold.base_generation == 0
    assert is_nil(cold.content_digest)
  end

  test "local replicas validate against the current head after private branches are reclaimed, from any host", %{
    job: job,
    account: account
  } do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    assert {:ok, %{generation: 1}} = CacheVolumes.image("node", first.id, %{"operation" => "retain"})
    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
    assert {:ok, %{action: "keep"}} = publish_report("node", next.id)
    assert {:ok, _} = CacheVolumes.report("node", first.id, %{"state" => "deleted"})
    assert {:ok, %{generation: 2}} = CacheVolumes.image("node", first.id, %{"operation" => "retain"})
    assert {:ok, %{generation: 2}} = CacheVolumes.image("other-node", next.id, %{"operation" => "retain"})
    CacheVolumes.delete(account.id, volume(account).id)
    assert {:error, :conflict} = CacheVolumes.image("node", next.id, %{"operation" => "retain"})
  end

  test "a host refreshes a stale local master to the current head", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    assert {:ok, _} = CacheVolumes.report("node", first.id, %{"state" => "deleted"})
    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next", "other-node"))
    assert {:ok, %{action: "keep"}} = publish_report("other-node", next.id)
    head = Repo.get!(Usage, next.id)
    name = CacheVolumes.storage_name(volume(account))

    expect(Runners, :volume_master_download_url, 2, fn account_id, ^name, digest, content ->
      assert {account_id, digest, content} == {account.id, head.image_digest, head.content_digest}
      {:ok, "https://1.1.1.1/image"}
    end)

    assert {:ok, %{generation: 2, image_digest: image_digest, content_digest: content_digest}} =
             CacheVolumes.image("node", first.id, %{"operation" => "retain"})

    assert image_digest == head.image_digest
    assert content_digest == head.content_digest

    assert {:ok, %{generation: 2, content_digest: ^content_digest, download_url: "https://1.1.1.1/image"}} =
             CacheVolumes.image("node", first.id, %{"operation" => "download", "generation" => 2})

    assert {:error, :conflict} = CacheVolumes.image("node", first.id, %{"operation" => "download", "generation" => 3})
    assert {:error, :conflict} = CacheVolumes.image("node", first.id, %{"operation" => "download", "generation" => 1})

    assert {:ok, %{generation: 2, download_url: "https://1.1.1.1/image"}} =
             CacheVolumes.image("third-node", first.id, %{"operation" => "download", "generation" => 2})

    assert {:error, :not_found} =
             CacheVolumes.image("third-node", first.id, %{
               "operation" => "upload",
               "image_digest" => String.duplicate("b", 40),
               "content_digest" => String.duplicate("c", 64)
             })

    CacheVolumes.delete(account.id, volume(account).id)
    assert {:error, :conflict} = CacheVolumes.image("node", first.id, %{"operation" => "download", "generation" => 2})
  end

  test "lists the saved heads of the platform's custom volumes used on the given hosts in the last day", %{
    job: job,
    account: account
  } do
    {:ok, linux} = CacheVolumes.allocate_for_job(job, identity(), attrs("linux"))
    {:ok, mac} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("mac"), :platform, "macos"))

    {:ok, unsaved} =
      CacheVolumes.allocate_for_job(job, identity(), Map.put(%{attrs("unsaved") | key: "other"}, :platform, "macos"))

    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", linux.id)
    assert {:ok, %{action: "keep"}} = publish_report("node", mac.id)
    now = DateTime.utc_now()
    published = Repo.get!(Usage, mac.id)
    mac_volume = Repo.get!(Volume, published.volume_id)
    scope = CacheVolumes.scope(mac_volume)
    account_id = account.id

    assert [
             %{
               kind: "custom",
               id: id,
               account_id: ^account_id,
               scope: ^scope,
               generation: 1,
               image_digest: image_digest,
               content_digest: content_digest,
               volume_bytes: 20_000_000_000,
               head_size_bytes: 1024,
               reason: "recent"
             }
           ] = CacheVolumes.prefetch_heads("macos", ["other-node", "node"], now)

    assert {id, image_digest, content_digest} == {mac.id, published.image_digest, published.content_digest}
    linux_id = linux.id
    assert [%{id: ^linux_id, reason: "recent"}] = CacheVolumes.prefetch_heads("linux", ["node"], now)
    refute Repo.get!(Usage, unsaved.id).status == "published"
    assert [] = CacheVolumes.prefetch_heads("macos", ["other-node"], now)
    assert [] = CacheVolumes.prefetch_heads("macos", ["node"], DateTime.add(now, 25 * 60 * 60, :second))

    CacheVolumes.delete(account.id, mac_volume.id)
    assert [] = CacheVolumes.prefetch_heads("macos", ["node"], now)
  end

  test "lists volumes two workflow runs used in the last week and idle for four hours to prewarm first", %{job: job} do
    now = DateTime.utc_now()

    [daily, once, one_run, busy, yesterday, last_week] =
      published_mac_volumes(job, ~w(daily once one-run busy yesterday last-week))

    used_hours_ago(daily, now, [5, 29])
    used_hours_ago(once, now, [5])
    used_hours_ago(one_run, now, [29])
    insert_use(one_run, now |> DateTime.add(-6 * 60 * 60, :second) |> DateTime.truncate(:second), job.workflow_run_id)
    used_hours_ago(busy, now, [1, 49])
    used_hours_ago(yesterday, now, [30, 54])
    used_hours_ago(last_week, now, [100, 150, 180])

    assert listed_volumes(["node"], now) == [
             {daily, "prewarm"},
             {yesterday, "prewarm"},
             {last_week, "prewarm"},
             {busy, "recent"},
             {once, "recent"},
             {one_run, "recent"}
           ]

    assert listed_volumes(["node"], DateTime.add(now, 2 * 24 * 60 * 60, :second)) == [
             {busy, "prewarm"},
             {daily, "prewarm"},
             {yesterday, "prewarm"}
           ]
  end

  test "takes the accounts' volumes in turn, the most recently active account first", %{job: job} do
    other = AccountsFixtures.account_fixture()
    now = DateTime.utc_now()
    [first, second, third] = published_mac_volumes(job, ~w(first second third))

    [other_volume] =
      published_mac_volumes(%{job | account_id: other.id, workflow_job_id: job.workflow_job_id + 1}, ~w(other))

    used_hours_ago(first, now, [1])
    used_hours_ago(second, now, [2])
    used_hours_ago(third, now, [3])
    used_hours_ago(other_volume, now, [4])

    assert listed_volumes(["node"], now) == [
             {first, "recent"},
             {other_volume, "recent"},
             {second, "recent"},
             {third, "recent"}
           ]
  end

  test "lists every volume a repository used in the last day, however many it attaches", %{job: job} do
    now = DateTime.utc_now()
    keys = for index <- 1..14, do: "volume-#{index}"
    volumes = published_mac_volumes(job, keys)
    volumes |> Enum.with_index(1) |> Enum.each(fn {volume, index} -> used_hours_ago(volume, now, [index]) end)

    assert listed_volumes(["node"], now) == Enum.map(volumes, &{&1, "recent"})
  end

  @peers ~w(node mac-02 mac-03 mac-04 mac-05 mac-06)

  defp placed_volumes(node, now, weights \\ Map.new(@peers, &{&1, 1})) do
    for head <- CacheVolumes.prefetch_heads("macos", @peers, now, node: node, weights: weights),
        into: MapSet.new(),
        do: Repo.get!(Usage, head.id).volume_id
  end

  test "lists a Node only the repositories placed on it, with every volume of one together", %{job: job} do
    app = published_mac_volumes(job, ~w(xcode module))
    other_job = %{job | repository: "org/other", workflow_job_id: job.workflow_job_id + 1}
    other = published_mac_volumes(other_job, ~w(other-xcode))
    now = DateTime.utc_now()
    weights = Map.new(@peers, &{&1, 1})
    app_holders = VolumePlacement.holders("#{job.account_id}/#{job.repository}", weights, 2)
    other_holders = VolumePlacement.holders("#{job.account_id}/org/other", weights, 2)

    for node <- @peers do
      expected =
        MapSet.union(
          if(node in app_holders, do: MapSet.new(app), else: MapSet.new()),
          if(node in other_holders, do: MapSet.new(other), else: MapSet.new())
        )

      assert placed_volumes(node, now) == expected
    end
  end

  test "places a repository whose jobs ran concurrently on half again as many Nodes as they ran on", %{job: job} do
    now = DateTime.utc_now()
    [volume_id] = published_mac_volumes(job, ~w(xcode))
    concurrent_uses(volume_id, DateTime.add(now, -3 * 60 * 60, :second))

    assert Enum.count(@peers, &MapSet.member?(placed_volumes(&1, now), volume_id)) == 5
  end

  test "counts a job whose use ended at once as running until the job completed", %{job: job} do
    now = DateTime.utc_now()
    [volume_id] = published_mac_volumes(job, ~w(xcode))
    concurrent_uses(volume_id, DateTime.add(now, -3 * 60 * 60, :second), ended_at_once: true)

    assert Enum.count(@peers, &MapSet.member?(placed_volumes(&1, now), volume_id)) == 5
  end

  test "keeps an account idle for four days on the fewest Nodes until it runs again", %{job: job} do
    now = DateTime.utc_now()
    [volume_id] = published_mac_volumes(job, ~w(xcode))
    published_at = now |> DateTime.add(-6 * 24 * 60 * 60, :second) |> DateTime.truncate(:second)

    Repo.update_all(from(u in Usage, where: u.volume_id == ^volume_id),
      set: [inserted_at: published_at, finished_at: %{DateTime.add(published_at, 60, :second) | microsecond: {0, 6}}]
    )

    concurrent_uses(volume_id, DateTime.add(now, -5 * 24 * 60 * 60, :second))

    assert Enum.count(@peers, &MapSet.member?(placed_volumes(&1, now), volume_id)) == 2

    other_job = %{job | repository: "org/other", workflow_job_id: job.workflow_job_id + 1}
    [other] = published_mac_volumes(other_job, ~w(other-xcode))
    used_hours_ago(other, now, [72])

    assert Enum.count(@peers, &MapSet.member?(placed_volumes(&1, now), volume_id)) == 5
  end

  test "places a Linux repository on at most half the fleet, however concurrent its jobs", %{job: job} do
    now = DateTime.utc_now()
    {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), attrs("gradle"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", use.id)
    volume_id = Repo.get!(Usage, use.id).volume_id
    concurrent_uses(volume_id, DateTime.add(now, -3 * 60 * 60, :second))
    weights = Map.new(@peers, &{&1, 1})

    holders =
      Enum.filter(@peers, fn node ->
        Enum.any?(
          CacheVolumes.prefetch_heads("linux", @peers, now, node: node, weights: weights),
          &(Repo.get!(Usage, &1.id).volume_id == volume_id)
        )
      end)

    assert length(holders) == 3
  end

  test "keeps a Linux host's custom list within its byte budget, skipping heads that do not fit", %{job: job} do
    now = DateTime.utc_now()

    uses =
      for {key, gb} <- [{"first", 60}, {"too-big", 90}, {"small", 30}] do
        {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs(key), :key, key))
        {use, gb * 1_000_000_000}
      end

    complete(job)

    [first, too_big, small] =
      for {use, bytes} <- uses do
        assert {:ok, %{action: "keep"}} =
                 publish_report("node", use.id, %{"size_bytes" => bytes, "capacity_bytes" => 2 * bytes})

        Repo.get!(Usage, use.id).volume_id
      end

    used_hours_ago(first, now, [1])
    used_hours_ago(too_big, now, [2])
    used_hours_ago(small, now, [3])

    listed = for head <- CacheVolumes.prefetch_heads("linux", ["node"], now), do: Repo.get!(Usage, head.id).volume_id
    assert listed == [first, small]
  end

  # Three jobs ten minutes long, a minute apart. With `ended_at_once`, each
  # job's use ends as it starts, as a host that had no cached checkout for the
  # job reports it, and only the job's completion says how long it ran.
  defp concurrent_uses(volume_id, start, opts \\ []) do
    start = DateTime.truncate(start, :second)

    for minute <- 0..2 do
      at = DateTime.add(start, minute * 60, :second)
      ended = %{DateTime.add(at, 10 * 60, :second) | microsecond: {0, 6}}
      workflow_job_id = System.unique_integer([:positive])
      volume = Repo.get!(Volume, volume_id)

      use_end =
        if opts[:ended_at_once],
          do: [deleted_at: %{at | microsecond: {0, 6}}],
          else: [finished_at: ended]

      Repo.insert!(
        struct!(
          %Usage{
            volume_id: volume_id,
            generation: volume.generation,
            workflow_job_id: workflow_job_id,
            workflow_run_id: System.unique_integer([:positive]),
            pod_name: "pod-#{minute}",
            pod_uid: "pod-#{minute}",
            node_name: "mac-0#{minute + 2}",
            can_publish: false,
            inserted_at: at,
            updated_at: at
          },
          use_end
        )
      )

      if opts[:ended_at_once] do
        Repo.insert!(%WorkflowJob{
          workflow_job_id: workflow_job_id,
          workflow_run_id: System.unique_integer([:positive]),
          account_id: volume.account_id,
          fleet_name: "test",
          status: "completed",
          enqueued_at: %{at | microsecond: {0, 6}},
          completed_at: ended
        })
      end
    end
  end

  test "records the older generation a host mounted, and only that", %{job: job} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    {:ok, second} = CacheVolumes.allocate_for_job(job, identity(), attrs("second"))
    assert {:ok, %{action: "keep"}} = publish_report("node", second.id)
    {:ok, stale} = CacheVolumes.allocate_for_job(job, identity(), attrs("stale"))
    {:ok, current} = CacheVolumes.allocate_for_job(job, identity(), attrs("current"))
    assert stale.base_generation == 2

    assert {:ok, _} = CacheVolumes.report("node", stale.id, Map.put(report("active", false), "mounted_generation", 1))
    assert {:ok, _} = CacheVolumes.report("node", stale.id, Map.put(report("active", false), "mounted_generation", 0))
    assert %Usage{mounted_generation: 1} = stale = Repo.get!(Usage, stale.id)
    assert CacheVolumes.older_copy?(stale)

    for generation <- [2, 5, "1"] do
      assert {:ok, _} =
               CacheVolumes.report("node", current.id, Map.put(report("active", false), "mounted_generation", generation))
    end

    assert %Usage{mounted_generation: nil} = current = Repo.get!(Usage, current.id)
    refute CacheVolumes.older_copy?(current)
  end

  test "a use built on an older copy is discarded", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    {:ok, second} = CacheVolumes.allocate_for_job(job, identity(), attrs("second"))
    assert {:ok, %{action: "keep"}} = publish_report("node", second.id)
    {:ok, stale} = CacheVolumes.allocate_for_job(job, identity(), attrs("stale"))
    {:ok, current} = CacheVolumes.allocate_for_job(job, identity(), attrs("current"))
    assert {:ok, _} = CacheVolumes.report("node", stale.id, Map.put(report("active", false), "mounted_generation", 1))

    assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", stale.id, report())
    assert Repo.get!(Usage, stale.id).status == "discarded"
    assert volume(account).head_id == second.id
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", current.id, report())
  end

  test "records why a host had no copy of a warm use's volume, and only a known reason", %{job: job} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    {:ok, evicted} = CacheVolumes.allocate_for_job(job, identity(), attrs("evicted"))
    {:ok, unknown} = CacheVolumes.allocate_for_job(job, identity(), attrs("unknown"))
    {:ok, warm} = CacheVolumes.allocate_for_job(job, identity(), attrs("warm"))
    assert evicted.base_generation == 1

    assert {:ok, _} =
             CacheVolumes.report("node", evicted.id, Map.put(report("active", false), "cold_reason", "evicted_unlisted"))

    # A later report never replaces the reason the attach recorded.
    assert {:ok, _} =
             CacheVolumes.report("node", evicted.id, Map.put(report("active", false), "cold_reason", "not_on_host"))

    assert %Usage{cold_reason: "evicted_unlisted"} = evicted = Repo.get!(Usage, evicted.id)
    assert CacheVolumes.cold_reason_description(evicted) =~ "removed its copy to free disk space"

    for reason <- ["evicted_", "evicted_anything", "", 1] do
      assert {:ok, _} = CacheVolumes.report("node", unknown.id, Map.put(report("active", false), "cold_reason", reason))
    end

    assert %Usage{cold_reason: nil} = unknown = Repo.get!(Usage, unknown.id)
    assert is_nil(CacheVolumes.cold_reason_description(unknown))

    warm_report = "active" |> report(false) |> Map.put("warm", true) |> Map.put("cold_reason", "not_on_host")
    assert {:ok, _} = CacheVolumes.report("node", warm.id, warm_report)
    assert %Usage{cold_reason: nil} = Repo.get!(Usage, warm.id)
  end

  test "a cold use without a saved head records that there was nothing to start from", %{job: job} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    assert first.base_generation == 0

    # Whatever the host says, a volume without a head had no copy anywhere.
    assert {:ok, _} =
             CacheVolumes.report("node", first.id, Map.put(report("active", false), "cold_reason", "not_on_host"))

    assert %Usage{cold_reason: "no_saved_copy"} = first = Repo.get!(Usage, first.id)
    assert CacheVolumes.cold_reason_description(first) =~ "no saved copy yet"
  end

  test "a use the host ended without a branch keeps only the reason the host gave", %{job: job} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    {:ok, missing} = CacheVolumes.allocate_for_job(job, identity(), attrs("missing"))
    {:ok, refused} = CacheVolumes.allocate_for_job(job, identity(), attrs("refused"))
    {:ok, served} = CacheVolumes.allocate_for_job(job, identity(), attrs("served"))
    deleted = report("deleted")

    assert {:ok, %{action: "forget"}} =
             CacheVolumes.report("node", missing.id, Map.put(deleted, "cold_reason", "not_on_host"))

    assert {:ok, _} = CacheVolumes.report("node", refused.id, Map.put(deleted, "cold_reason", "refused"))
    assert {:ok, _} = CacheVolumes.report("node", served.id, deleted)

    assert %Usage{cold_reason: "not_on_host", warm: nil, attached_at: nil} = Repo.get!(Usage, missing.id)
    assert %Usage{cold_reason: "refused"} = refused = Repo.get!(Usage, refused.id)
    assert CacheVolumes.cold_reason_description(refused) =~ "no cached checkout"
    assert %Usage{cold_reason: nil} = Repo.get!(Usage, served.id)
  end

  test "a job's download keeps its own base after the head advances", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    {:ok, live} = CacheVolumes.allocate_for_job(job, identity(), attrs("live"))
    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next", "other-node"))
    assert {:ok, %{action: "keep"}} = publish_report("other-node", next.id)
    name = CacheVolumes.storage_name(volume(account))
    assert %{generation: 2} = VolumeHeads.get_head(account.id, name)

    expect(Runners, :volume_master_download_url, fn _account_id, ^name, digest, content ->
      assert {digest, content} == {live.image_digest, live.content_digest}
      {:ok, "https://1.1.1.1/image"}
    end)

    assert {:ok, %{generation: 1, download_url: "https://1.1.1.1/image"}} =
             CacheVolumes.image("node", live.id, %{"operation" => "download", "generation" => 1})
  end

  test "provider and instance namespaces cannot collide, and each preserves warm reuse", %{job: job} do
    scopes = [
      %{provider: "github", provider_instance: "github.com", scope_id: "123", repository_id: 123, trusted: true},
      %{provider: "gitlab", provider_instance: "gitlab.com", scope_id: "123", repository_id: 123, trusted: true},
      %{provider: "gitlab", provider_instance: "self-managed", scope_id: "123", repository_id: 123, trusted: true},
      %{
        provider: "buildkite",
        provider_instance: "organization",
        scope_id: "pipeline:repo",
        repository_id: nil,
        trusted: true
      }
    ]

    uses =
      for {scope, index} <- Enum.with_index(scopes) do
        scoped_job = %{job | workflow_job_id: job.workflow_job_id + index}
        {:ok, first} = CacheVolumes.allocate_for_job(scoped_job, scope, attrs("provider-#{index}"))
        complete(scoped_job)
        assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", first.id, report())
        assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
        {:ok, second} = CacheVolumes.allocate_for_job(scoped_job, scope, attrs("provider-#{index}-warm"))
        assert second.parent_id == first.id
        first.scope
      end

    assert length(Enum.uniq(uses)) == 4
  end

  test "job volumes include mounted volumes once and scope both account and job identity", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    {:ok, retry} = CacheVolumes.allocate_for_job(job, identity(), attrs("retry"))
    {:ok, unmounted} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("unmounted") | key: "unused"})

    {:ok, other_job} =
      CacheVolumes.allocate_for_job(%{job | workflow_job_id: job.workflow_job_id + 1}, identity(), attrs("other-job"))

    {:ok, other_run} =
      CacheVolumes.allocate_for_job(%{job | workflow_run_id: job.workflow_run_id + 1}, identity(), attrs("other-run"))

    other_account = AccountsFixtures.account_fixture()

    {:ok, other_tenant} =
      CacheVolumes.allocate_for_job(%{job | account_id: other_account.id}, identity(), attrs("other-account"))

    for {use, at} <- [
          {first, ~U[2026-09-22 10:00:00.000000Z]},
          {retry, ~U[2026-09-22 11:00:00.000000Z]},
          {other_job, ~U[2026-09-22 12:00:00.000000Z]},
          {other_run, ~U[2026-09-22 12:00:00.000000Z]},
          {other_tenant, ~U[2026-09-22 12:00:00.000000Z]}
        ] do
      Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, use.id), attached_at: at))
    end

    assert [usage] = CacheVolumes.for_job(account.id, job.workflow_run_id, job.workflow_job_id)
    assert usage.id == retry.id
    assert usage.volume.key == "gradle/caches"
    assert usage.volume.account_id == account.id
    refute usage.id == unmounted.id
    assert [] = CacheVolumes.for_job(account.id, -1, job.workflow_job_id)
    assert [] = CacheVolumes.for_job(AccountsFixtures.account_fixture().id, job.workflow_run_id, job.workflow_job_id)

    Repo.update!(Ecto.Changeset.change(usage, deleted_at: DateTime.utc_now()))
    assert [%{id: id}] = CacheVolumes.for_job(account.id, job.workflow_run_id, job.workflow_job_id)
    assert id == retry.id
  end

  test "inventory sorts the full account result before paginating and preserves search", %{job: job, account: account} do
    volumes =
      for index <- 1..22 do
        key = "cache-#{String.pad_leading(to_string(index), 2, "0")}"
        {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("pod-#{index}") | key: key})
        usage = Repo.get!(Usage, use.id)
        Repo.update!(Ecto.Changeset.change(usage, size_bytes: index * 1024, capacity_bytes: (23 - index) * 2048))

        Repo.update!(
          Ecto.Changeset.change(Repo.get!(Volume, usage.volume_id),
            last_used_at: DateTime.add(~U[2026-09-22 00:00:00.000000Z], index)
          )
        )
      end

    for {sort_by, direction, expected} <- [
          {"volume", "asc", volumes},
          {"volume", "desc", Enum.reverse(volumes)},
          {"used_space", "desc", Enum.reverse(volumes)},
          {"used_space", "asc", volumes},
          {"capacity", "desc", volumes},
          {"capacity", "asc", Enum.reverse(volumes)},
          {"last_used", "desc", Enum.reverse(volumes)}
        ] do
      options = [sort_by: sort_by, sort_order: direction]
      assert %{volumes: first, more?: true} = CacheVolumes.list(account.id, "", 1, options)
      assert %{volumes: second, more?: false} = CacheVolumes.list(account.id, "", 2, options)
      assert length(first) == 20
      assert length(second) == 2
      assert Enum.map(first ++ second, & &1.id) == Enum.map(expected, & &1.id)
    end

    assert %{volumes: [found], more?: false} = CacheVolumes.list(account.id, "cache-22", 1, sort_by: "used_space")
    assert found.id == List.last(volumes).id
    assert %{volumes: []} = CacheVolumes.list(AccountsFixtures.account_fixture().id, "", 1, sort_by: "capacity")

    first = CacheVolumes.list(account.id, "", 1, sort_by: "repository", sort_order: "asc")
    second = CacheVolumes.list(account.id, "", 2, sort_by: "repository", sort_order: "asc")
    ids = Enum.map(first.volumes ++ second.volumes, & &1.id)
    assert ids == Enum.sort(Enum.map(volumes, & &1.id))
  end

  test "size sorting sums retained copies and keeps unknown values last", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    {:ok, second} = CacheVolumes.allocate_for_job(job, identity(), attrs("second"))
    {:ok, single} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("single") | key: "single"})
    {:ok, empty} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("empty") | key: "empty"})
    {:ok, unknown} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("unknown") | key: "unknown"})

    for {use, size} <- [{first, 100}, {second, 100}, {single, 150}] do
      Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, use.id), size_bytes: size, capacity_bytes: size * 2))
    end

    unknown_volume = Repo.get!(Volume, Repo.get!(Usage, unknown.id).volume_id)
    Repo.update!(Ecto.Changeset.change(unknown_volume, head_id: unknown.id))

    assert Enum.map(CacheVolumes.list(account.id, "", 1, sort_by: "used_space").volumes, & &1.key) ==
             ["gradle/caches", "single", "empty", "unknown"]

    assert Enum.map(CacheVolumes.list(account.id, "", 1, sort_by: "used_space", sort_order: "asc").volumes, & &1.key) ==
             ["empty", "single", "gradle/caches", "unknown"]

    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, second.id), deleted_at: DateTime.utc_now()))
    assert hd(CacheVolumes.list(account.id, "", 1, sort_by: "used_space").volumes).key == "single"
    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, empty.id), deleted_at: DateTime.utc_now()))
    assert hd(CacheVolumes.list(account.id, "", 1, sort_by: "capacity", sort_order: "asc").volumes).key == "empty"
  end

  test "keys support repository prefixes but never become paths" do
    assert CacheVolumes.valid_key?("org/repo-gradle-v1")
    refute CacheVolumes.valid_key?("")
    refute CacheVolumes.valid_key?("x\nInjected")
    refute CacheVolumes.valid_key?(String.duplicate("x", 201))
  end

  test "GitHub identity grants PR reads separately from publication", %{job: job} do
    run = %{
      "id" => 321,
      "run_attempt" => 1,
      "repository" => %{"id" => 123, "full_name" => "org/repo", "default_branch" => "main"},
      "head_repository" => %{"id" => 123},
      "head_branch" => "main",
      "event" => "push"
    }

    assert {:ok, %{trusted: true}} = CacheVolumes.run_identity(job, run)

    for event <- ["pull_request", "pull_request_target", "merge_group"] do
      assert {:ok, %{trusted: false}} = CacheVolumes.run_identity(job, %{run | "event" => event})
    end

    assert {:ok, %{trusted: false, same_repository: false}} =
             CacheVolumes.run_identity(job, %{run | "head_repository" => %{"id" => 999}})

    assert {:error, _} = CacheVolumes.run_identity(job, %{run | "id" => 322})
    assert {:error, _} = CacheVolumes.run_identity(job, %{run | "run_attempt" => 2})
  end

  test "allocation retries are idempotent and different users are isolated", %{job: job, account: account} do
    assert {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert {:ok, ^first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert length(CacheVolumes.history(account.id, volume(account).id)) == 1
    assert {:ok, other} = CacheVolumes.allocate_for_job(job, identity(), %{attrs() | uid: 0})
    refute other.scope == first.scope
  end

  test "only successful completed jobs may publish; repeated reports don't resurrect old heads", %{
    job: job,
    account: account
  } do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert {:ok, %{action: "hold"}} = CacheVolumes.report("node", first.id, report("active", false))
    assert {:ok, %{action: "wait"}} = CacheVolumes.report("node", first.id, report())
    complete(job)
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", first.id, report())
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    assert volume(account).head_id == first.id
    {:ok, second} = CacheVolumes.allocate_for_job(job, identity(), attrs("pod2", "other-node"))
    assert second.parent_id == first.id
    assert {:ok, %{action: "keep"}} = publish_report("node", first.id)
    assert {:ok, %{action: "keep"}} = publish_report("other-node", second.id)
    assert {:ok, %{action: "delete"}} = publish_report("node", first.id)
    assert volume(account).head_id == second.id
  end

  test "a use whose base another use's publication superseded is discarded instead of sealed", %{
    job: job,
    account: account
  } do
    {:ok, winner} = CacheVolumes.allocate_for_job(job, identity(), attrs("winner"))
    {:ok, loser} = CacheVolumes.allocate_for_job(job, identity(), attrs("loser"))
    complete(job)
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", loser.id, report())

    assert {:ok, %{action: "keep"}} = publish_report("node", winner.id)

    assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", loser.id, report())
    assert Repo.get!(Usage, loser.id).status == "discarded"
    assert volume(account).head_id == winner.id
    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
    assert next.parent_id == winner.id
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", next.id, report())
  end

  test "acknowledging an unmounted allocation releases its retired parent", %{job: job, account: account} do
    {:ok, parent} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    assert {:ok, %{action: "keep"}} = publish_report("node", parent.id)
    {:ok, rejected} = CacheVolumes.allocate_for_job(job, identity(), attrs("rejected"))
    {:ok, replacement} = CacheVolumes.allocate_for_job(job, identity(), attrs("replacement"))
    assert rejected.parent_id == parent.id
    assert {:ok, %{action: "keep"}} = publish_report("node", replacement.id)
    assert volume(account).head_id == replacement.id
    assert {:ok, %{action: "keep"}} = publish_report("node", parent.id)

    assert {:ok, %{action: "forget"}} = CacheVolumes.report("node", rejected.id, %{"state" => "deleted"})
    assert {:ok, %{action: "forget"}} = CacheVolumes.report("node", rejected.id, %{"state" => "deleted"})
    rejected_use = Repo.get!(Usage, rejected.id)
    assert rejected_use.status == "discarded"
    assert rejected_use.finished_at
    assert rejected_use.deleted_at
    assert is_nil(rejected_use.attached_at)
    assert {:ok, %{action: "delete"}} = publish_report("node", parent.id)
  end

  test "PR clones consume the shared parent but are discarded", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", first.id)
    {:ok, pr} = CacheVolumes.allocate_for_job(job, %{identity() | trusted: false}, attrs("pr"))
    assert pr.parent_id == first.id
    refute pr.can_publish
    assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", pr.id, report())
    assert volume(account).head_id == first.id
  end

  test "failed jobs never replace the parent", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job, "failure")
    assert {:ok, %{action: "delete"}} = publish_report("node", clone.id)
    assert is_nil(volume(account).head_id)
  end

  test "delete invalidates running clones and new uses start a fresh generation", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    assert {:ok, _} = CacheVolumes.delete(account.id, volume(account).id)
    assert {:ok, %{action: "hold"}} = CacheVolumes.report("node", clone.id, report("active", false))
    assert {:ok, %{action: "delete"}} = publish_report("node", clone.id)
    {:ok, fresh} = CacheVolumes.allocate_for_job(job, identity(), attrs("new"))
    assert is_nil(fresh.parent_id)
    refute fresh.scope == clone.scope
    assert {:ok, %{action: "forget"}} = CacheVolumes.report("node", clone.id, %{"state" => "deleted"})
    assert is_nil(volume(account).head_id)
  end

  defp report_size(node, id, size, capacity \\ 20_000_000_000),
    do:
      CacheVolumes.report(
        node,
        id,
        Map.merge(report("active", false), %{"size_bytes" => size, "capacity_bytes" => capacity})
      )

  test "a nearly full saved snapshot that a clone ran out of space on starts a fresh lineage", %{
    job: job,
    account: account
  } do
    {:ok, full} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    {:ok, running} = CacheVolumes.allocate_for_job(job, identity(), attrs("running"))
    complete(job)
    publish_report("node", full.id, %{"size_bytes" => 16_000_000_000, "capacity_bytes" => 20_000_000_000})
    {:ok, filled} = CacheVolumes.allocate_for_job(job, identity(), attrs("filled"))
    assert filled.parent_id == full.id
    assert {:ok, %{action: "hold"}} = report_size("node", filled.id, 19_800_000_000)

    {:ok, fresh} = CacheVolumes.allocate_for_job(job, identity(), attrs("fresh"))

    assert is_nil(fresh.parent_id)
    assert fresh.base_generation == 0
    refute fresh.scope == full.scope
    assert is_nil(volume(account).head_id)
    now = DateTime.utc_now()
    assert [%{used_bytes: 0}] = CacheVolumes.saved_size_history(account.id, volume(account).id, {now, now})
    assert {:ok, %{action: "delete"}} = publish_report("node", running.id)
    assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", fresh.id, report())
  end

  test "a nearly full snapshot a sibling saved starts a fresh lineage when its parent's clone ran out of space", %{
    job: job,
    account: account
  } do
    {:ok, parent} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", parent.id, %{"size_bytes" => 16_000_000_000, "capacity_bytes" => 20_000_000_000})
    {:ok, filled} = CacheVolumes.allocate_for_job(job, identity(), attrs("filled"))
    {:ok, sibling} = CacheVolumes.allocate_for_job(job, identity(), attrs("sibling"))
    assert filled.parent_id == parent.id and sibling.parent_id == parent.id
    assert {:ok, %{action: "hold"}} = report_size("node", filled.id, 19_800_000_000)

    assert {:ok, %{action: "keep"}} =
             publish_report("node", sibling.id, %{"size_bytes" => 17_000_000_000, "capacity_bytes" => 20_000_000_000})

    assert volume(account).head_id == sibling.id

    {:ok, fresh} = CacheVolumes.allocate_for_job(job, identity(), attrs("fresh"))

    assert is_nil(fresh.parent_id)
    refute fresh.scope == parent.scope
  end

  test "a nearly full saved snapshot keeps chaining warm while its clones have room", %{job: job} do
    complete(job)
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("job-0"))
    publish_report("node", first.id, %{"size_bytes" => 17_400_000_000, "capacity_bytes" => 20_000_000_000})

    Enum.reduce(1..4, first, fn n, parent ->
      {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), attrs("job-#{n}"))
      assert use.parent_id == parent.id
      assert use.base_generation > 0
      assert use.scope == first.scope

      assert {:ok, %{action: "keep"}} =
               publish_report("node", use.id, %{"size_bytes" => 17_400_000_000, "capacity_bytes" => 20_000_000_000})

      use
    end)
  end

  test "a saved snapshot below the fill limit stays the parent even when a clone ran out of space", %{job: job} do
    {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", saved.id, %{"size_bytes" => 15_990_000_000, "capacity_bytes" => 20_000_000_000})
    {:ok, filled} = CacheVolumes.allocate_for_job(job, identity(), attrs("filled"))
    report_size("node", filled.id, 20_000_000_000)

    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))

    assert next.parent_id == saved.id
    assert next.scope == saved.scope
  end

  test "a clone that stayed below the out-of-space limit keeps the saved snapshot", %{job: job} do
    {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", saved.id, %{"size_bytes" => 19_000_000_000, "capacity_bytes" => 20_000_000_000})
    {:ok, roomy} = CacheVolumes.allocate_for_job(job, identity(), attrs("roomy"))
    report_size("node", roomy.id, 19_790_000_000)

    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))

    assert next.parent_id == saved.id
  end

  test "a saved snapshot with unknown size stays the parent", %{job: job} do
    {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", saved.id, %{"size_bytes" => nil, "capacity_bytes" => nil})

    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))

    assert next.parent_id == saved.id
  end

  describe "volume sizes" do
    defp gb(n), do: n * 1_000_000_000

    defp sized(pod, bytes, extra \\ %{}),
      do: pod |> attrs() |> Map.merge(%{requested_volume_bytes: bytes, max_volume_bytes: gb(100)}) |> Map.merge(extra)

    defp saved_volume(account), do: Repo.get!(Volume, volume(account).id)

    defp uses(account),
      do:
        Repo.aggregate(
          from(u in Usage, join: v in Volume, on: v.id == u.volume_id, where: v.account_id == ^account.id),
          :count
        )

    test "without a request a volume starts at 20 GB and keeps a grown capacity", %{job: job} do
      complete(job)

      assert {:ok, %{volume_bytes: 20_000_000_000, head_size_bytes: nil} = first} =
               CacheVolumes.allocate_for_job(job, identity(), attrs("first"))

      publish_report("node", first.id)

      assert {:ok, %{volume_bytes: 50_000_000_000} = grown} =
               CacheVolumes.allocate_for_job(job, identity(), sized("grown", gb(50)))

      assert grown.parent_id == first.id
      publish_report("node", grown.id, %{"size_bytes" => 4096})

      assert {:ok, %{volume_bytes: 50_000_000_000, head_size_bytes: 4096} = next} =
               CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("next"), :max_volume_bytes, gb(100)))

      assert next.parent_id == grown.id
      assert {:error, :capacity} = CacheVolumes.allocate_for_job(job, identity(), attrs("legacy-host"))
      assert Repo.get!(Usage, next.id).volume_bytes == gb(50)
    end

    test "a smaller request waits for the volume to start empty and is shown as pending", %{job: job, account: account} do
      complete(job)
      {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
      publish_report("node", first.id)

      assert {:ok, %{volume_bytes: 20_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), sized("small", gb(5)))

      assert saved_volume(account).requested_volume_bytes == gb(5)
      id = volume(account).id

      assert {:ok, %{volume_bytes: 20_000_000_000, pending_volume_bytes: 5_000_000_000}} =
               Query.run(:show, account.id, %{"volume_id" => id})

      CacheVolumes.delete(account.id, id)

      assert {:ok, %{volume_bytes: 5_000_000_000, parent_id: nil}} =
               CacheVolumes.allocate_for_job(job, identity(), sized("cleared", gb(5)))

      assert {:ok, %{volume_bytes: 5_000_000_000, pending_volume_bytes: nil}} =
               Query.run(:show, account.id, %{"volume_id" => id})
    end

    test "new volumes take the requested size", %{job: job, account: account} do
      assert {:ok, %{volume_bytes: 5_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("a", gb(5)) | key: "small"})

      assert {:ok, %{volume_bytes: 50_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("b", gb(50)) | key: "large"})

      assert Repo.get_by!(Volume, account_id: account.id, key: "large").requested_volume_bytes == gb(50)

      assert {:ok, %{volume_bytes: 100_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("c", gb(100)) | key: "largest"})
    end

    test "invalid requests are no request", %{job: job} do
      for {bytes, n} <- Enum.with_index([1_500_000_000, 0, gb(101), "50", -gb(1)]) do
        assert {:ok, %{volume_bytes: 20_000_000_000}} =
                 CacheVolumes.allocate_for_job(job, identity(), %{sized("invalid-#{n}", bytes) | key: "invalid-#{n}"})
      end
    end

    test "managed volumes start at their own default and honor requests like any volume", %{job: job, account: account} do
      complete(job)

      assert {:ok, %{volume_bytes: 30_000_000_000} = first} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("xcode", nil) | key: "tuist-xcode"})

      assert {:ok, %{volume_bytes: 20_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("module", nil) | key: "tuist-module"})

      publish_report("node", first.id)

      assert {:ok, %{volume_bytes: 50_000_000_000} = grown} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("grown", gb(50)) | key: "tuist-xcode"})

      assert grown.parent_id == first.id
      publish_report("node", grown.id)

      assert {:ok, %{volume_bytes: 50_000_000_000} = next} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("smaller", gb(10)) | key: "tuist-xcode"})

      assert next.parent_id == grown.id
      xcode = Repo.get_by!(Volume, account_id: account.id, key: "tuist-xcode")
      assert xcode.requested_volume_bytes == gb(10)

      assert {:ok, %{volume_bytes: 50_000_000_000, pending_volume_bytes: 10_000_000_000}} =
               Query.run(:show, account.id, %{"volume_id" => xcode.id})

      assert {:ok, %{volume_bytes: 50_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{sized("gradle", gb(50)) | key: "tuist-gradle"})

      assert {:ok, %{volume_bytes: 50_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{
                 sized("other-module", gb(50), %{uid: 1002})
                 | key: "tuist-module"
               })
    end

    test "a capacity above the host maximum allocates nothing", %{job: job, account: account} do
      assert {:error, :capacity} =
               CacheVolumes.allocate_for_job(job, identity(), sized("small-host", gb(50), %{max_volume_bytes: gb(20)}))

      assert CacheVolumes.list(account.id).volumes == []
      assert uses(account) == 0

      assert {:error, :capacity} =
               CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("legacy"), :requested_volume_bytes, gb(33)))

      assert {:ok, %{volume_bytes: 32_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("legacy"), :requested_volume_bytes, gb(32)))

      assert {:ok, %{volume_bytes: 100_000_000_000}} =
               CacheVolumes.allocate_for_job(job, identity(), %{
                 sized("large-host", gb(100), %{max_volume_bytes: gb(100)})
                 | key: "other"
               })
    end

    test "a refused allocation leaves a full volume's reset undone", %{job: job, account: account} do
      complete(job)
      {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs("saved"))
      publish_report("node", saved.id, %{"size_bytes" => gb(19), "capacity_bytes" => gb(20)})
      {:ok, filled} = CacheVolumes.allocate_for_job(job, identity(), attrs("filled"))
      report_size("node", filled.id, 19_900_000_000, gb(20))
      before = saved_volume(account)
      count = uses(account)

      assert {:error, :capacity} =
               CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("refused"), :max_volume_bytes, gb(10)))

      assert Map.take(saved_volume(account), [:generation, :head_id]) == Map.take(before, [:generation, :head_id])
      assert VolumeHeads.get_head(account.id, CacheVolumes.storage_name(before))
      assert uses(account) == count
    end

    test "a pull request gets the larger copy without changing the volume's size", %{job: job, account: account} do
      complete(job)
      {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs("saved"))
      publish_report("node", saved.id)

      assert {:ok, %{can_publish: false, volume_bytes: 50_000_000_000}} =
               CacheVolumes.allocate_for_job(job, %{identity() | trusted: false}, sized("pr", gb(50)))

      assert is_nil(saved_volume(account).requested_volume_bytes)
      assert {:ok, %{volume_bytes: 20_000_000_000}} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
    end

    test "the full-volume reset measures the saved head against the job's capacity", %{job: job, account: account} do
      complete(job)
      {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs("saved"))
      publish_report("node", saved.id, %{"size_bytes" => gb(19), "capacity_bytes" => gb(20)})
      {:ok, filled} = CacheVolumes.allocate_for_job(job, identity(), attrs("filled"))
      report_size("node", filled.id, 19_900_000_000, gb(20))

      assert {:ok, %{volume_bytes: 50_000_000_000, head_size_bytes: 19_000_000_000} = grown} =
               CacheVolumes.allocate_for_job(job, identity(), sized("grown", gb(50)))

      assert grown.parent_id == saved.id

      assert {:ok, %{volume_bytes: 20_000_000_000, parent_id: nil, base_generation: 0, head_size_bytes: nil}} =
               CacheVolumes.allocate_for_job(job, identity(), attrs("reset"))

      assert is_nil(saved_volume(account).head_id)
    end

    test "the nearly full warning uses the capacity the next job gets", %{job: job, account: account} do
      complete(job)
      {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs("saved"))
      publish_report("node", saved.id, %{"size_bytes" => gb(17), "capacity_bytes" => gb(20)})
      volume = saved_volume(account)
      stats = CacheVolumes.statistics([volume.id])[volume.id]
      assert CacheVolumes.full?(stats.saved_bytes, CacheVolumes.next_volume_bytes(volume, stats.head_volume_bytes))

      CacheVolumes.allocate_for_job(job, identity(), sized("grown", gb(50)))
      volume = saved_volume(account)
      assert CacheVolumes.volume_bytes(volume, stats.head_volume_bytes) == gb(20)
      refute CacheVolumes.full?(stats.saved_bytes, CacheVolumes.next_volume_bytes(volume, stats.head_volume_bytes))
    end
  end

  test "statistics report the saved snapshot's size separately from retained copies", %{job: job, account: account} do
    {:ok, saved} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    {:ok, _clone} = CacheVolumes.allocate_for_job(job, identity(), attrs("clone"))
    complete(job)
    publish_report("node", saved.id, %{"size_bytes" => 1700, "capacity_bytes" => 2048})
    id = volume(account).id

    assert %{saved_bytes: 1700, saved_capacity_bytes: 2048} = CacheVolumes.statistics([id])[id]
    assert CacheVolumes.full?(1639, 2048)
    refute CacheVolumes.full?(1638, 2048)
    refute CacheVolumes.full?(nil, 2048)
    refute CacheVolumes.full?(1024, 0)
  end

  test "tenant and node boundaries apply to every operation", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    other = AccountsFixtures.account_fixture()
    id = volume(account).id
    assert is_nil(CacheVolumes.get(other.id, id))
    assert {:error, :not_found} = CacheVolumes.delete(other.id, id)
    assert [] = CacheVolumes.history(other.id, id)
    assert {:error, :not_found} = CacheVolumes.report("foreign", clone.id, report())
  end

  test "same-repository PRs and forks cannot publish cache updates", %{job: job} do
    {:ok, same_repo_pr} = CacheVolumes.allocate_for_job(job, %{identity() | trusted: false}, attrs("pr"))
    refute same_repo_pr.can_publish

    {:ok, fork} =
      CacheVolumes.allocate_for_job(job, %{identity() | trusted: false, same_repository: false}, attrs("fork"))

    refute fork.can_publish
  end

  test "analytics deduplicate reports and preserve unknown attachment state", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert %{uses: 0, hits: 0} = CacheVolumes.statistics([volume(account).id])[volume(account).id]
    for _ <- 1..3, do: CacheVolumes.report("node", clone.id, %{report("active", false) | "warm" => true})
    stats = CacheVolumes.statistics([volume(account).id])[volume(account).id]
    assert stats.reported_at
    use = Repo.get!(Usage, clone.id)
    Repo.update!(Ecto.Changeset.change(use, last_reported_at: ~U[2020-01-01 00:00:00.000000Z]))
    CacheVolumes.report("node", clone.id, %{report("active", false) | "warm" => true})
    assert DateTime.after?(Repo.get!(Usage, clone.id).last_reported_at, ~U[2020-01-01 00:00:00.000000Z])
    assert stats.uses == 1 and stats.hits == 1 and stats.active == 1
    assert Decimal.equal?(stats.retained_bytes, 1024)
    assert {:error, :invalid_report} = CacheVolumes.report("node", clone.id, Map.put(report(), "size_bytes", -1))
  end

  test "only the first successful mount of each job refreshes last used", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert is_nil(volume(account).last_used_at)
    assert {:ok, _} = CacheVolumes.report("node", first.id, report("active", false))
    assert volume(account).last_used_at

    previous_mount = DateTime.add(DateTime.utc_now(), -86_400)
    Repo.update!(Ecto.Changeset.change(volume(account), last_used_at: previous_mount))
    assert {:ok, ^first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    assert {:ok, _} = CacheVolumes.report("node", first.id, report("active", false))
    assert volume(account).last_used_at == previous_mount

    {:ok, next} = CacheVolumes.allocate_for_job(job, identity(), attrs("next"))
    assert volume(account).last_used_at == previous_mount
    assert {:ok, _} = CacheVolumes.report("node", next.id, report("active", false))
    assert DateTime.after?(volume(account).last_used_at, previous_mount)
    mounted = volume(account).last_used_at
    complete(job)
    publish_report("node", next.id)
    assert volume(account).last_used_at == mounted
  end

  test "sweep retires copies their hosts stopped reporting, but never the saved head", %{job: job, account: account} do
    now = DateTime.utc_now()
    {:ok, superseded} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", superseded.id)

    next_job = %{job | workflow_job_id: System.unique_integer([:positive])}
    {:ok, head} = CacheVolumes.allocate_for_job(next_job, identity(), attrs("head", "other"))
    CacheVolumes.report("other", head.id, report("active", false))
    complete(next_job)
    publish_report("other", head.id)
    assert volume(account).head_id == head.id

    running_job = %{job | workflow_job_id: System.unique_integer([:positive])}
    {:ok, running} = CacheVolumes.allocate_for_job(running_job, identity(), attrs("running", "gone"))
    CacheVolumes.report("gone", running.id, report("active", false))

    stale = DateTime.add(now, -2 * 86_400)

    for id <- [superseded.id, head.id, running.id] do
      Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, id), last_reported_at: stale))
    end

    assert {:ok, 2} = CacheVolumes.retire_unreported(now)
    assert Repo.get!(Usage, superseded.id).deleted_at == now
    assert %{deleted_at: ^now, finished_at: ^now, status: "discarded"} = Repo.get!(Usage, running.id)
    assert is_nil(Repo.get!(Usage, head.id).deleted_at)
    assert volume(account).head_id == head.id
    volume_id = Repo.get!(Usage, head.id).volume_id
    assert %{retained_copies: 1, retained_bytes: 1024} = CacheVolumes.statistics([volume_id])[volume_id]
    assert {:ok, 0} = CacheVolumes.retire_unreported(now)

    assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", superseded.id, report("sealed"))

    assert {:ok, %{action: "forget"}} =
             CacheVolumes.report("node", superseded.id, %{report("sealed") | "state" => "deleted"})
  end

  test "sweep keeps copies their hosts reported within the last day", %{job: job} do
    now = DateTime.utc_now()
    {:ok, copy} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    CacheVolumes.report("node", copy.id, report("active", false))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, copy.id), last_reported_at: DateTime.add(now, -86_399)))

    assert {:ok, 0} = CacheVolumes.retire_unreported(now)
    assert is_nil(Repo.get!(Usage, copy.id).deleted_at)
  end

  test "sweep evicts at seven days and preserves volumes mounted within the window", %{job: job, account: account} do
    now = DateTime.utc_now()
    threshold = DateTime.add(now, -7 * 86_400)
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", first.id)
    idle = volume(account)
    Repo.update!(Ecto.Changeset.change(idle, last_used_at: threshold))
    {:ok, recent} = CacheVolumes.allocate_for_job(job, identity(), %{attrs("recent") | key: "recent"})
    CacheVolumes.report("node", recent.id, report("active", false))
    recent_volume = Repo.get!(Volume, Repo.get!(Usage, recent.id).volume_id)
    Repo.update!(Ecto.Changeset.change(recent_volume, last_used_at: DateTime.add(threshold, 1)))

    assert {:ok, 1} = CacheVolumes.expire_inactive(now)
    expired = Repo.get!(Volume, idle.id)
    assert expired.deleted_at == now
    assert expired.generation == idle.generation + 1
    assert is_nil(expired.head_id)
    assert is_nil(Repo.get!(Usage, first.id).deleted_at)
    assert is_nil(Repo.get!(Volume, recent_volume.id).deleted_at)
    assert {:ok, 0} = CacheVolumes.expire_inactive(now)
    assert {:ok, %{action: "delete"}} = publish_report("node", first.id)
    assert Repo.get!(Volume, idle.id).last_used_at == threshold
  end

  test "evicted live copies are held until fenced and cannot resurrect the cache", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    CacheVolumes.report("node", first.id, report("active", false))
    idle = volume(account)
    Repo.update!(Ecto.Changeset.change(idle, last_used_at: DateTime.add(DateTime.utc_now(), -8 * 86_400)))
    assert :ok = Tuist.Runners.Workers.CacheVolumeCleanupWorker.perform(%Oban.Job{args: %{"action" => "evict"}})
    assert {:ok, %{action: "hold"}} = CacheVolumes.report("node", first.id, report("active", false))
    complete(job)
    assert {:ok, %{action: "delete"}} = publish_report("node", first.id)
    assert is_nil(Repo.get!(Volume, idle.id).head_id)

    {:ok, fresh} = CacheVolumes.allocate_for_job(job, identity(), attrs("fresh"))
    assert is_nil(fresh.parent_id)
    refute fresh.scope == first.scope
    assert is_nil(volume(account).last_used_at)
    CacheVolumes.report("node", fresh.id, report("active", false))
    assert volume(account).last_used_at
    assert is_nil(volume(account).deleted_at)
  end

  test "agent reports enforce idle eviction even before the sweep runs", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", first.id)
    idle = volume(account)
    Repo.update!(Ecto.Changeset.change(idle, last_used_at: DateTime.add(DateTime.utc_now(), -8 * 86_400)))
    assert {:ok, %{action: "delete"}} = publish_report("node", first.id)
    assert volume(account).deleted_at
    assert volume(account).generation == idle.generation + 1
  end

  test "idle expiration changes generation before reuse", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    complete(job)
    publish_report("node", first.id)
    Repo.update!(Ecto.Changeset.change(volume(account), last_used_at: DateTime.add(DateTime.utc_now(), -8 * 86_400)))
    {:ok, fresh} = CacheVolumes.allocate_for_job(job, identity(), attrs("later"))
    assert is_nil(fresh.parent_id)
    refute fresh.scope == first.scope
  end

  test "deletion acknowledgement retains history", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, %{identity() | trusted: false}, attrs())
    CacheVolumes.report("node", clone.id, report())
    CacheVolumes.report("node", clone.id, %{"state" => "deleted"})

    assert %Usage{deleted_at: deleted_at, status: "discarded"} =
             hd(CacheVolumes.history(account.id, volume(account).id))

    assert deleted_at
    assert %Volume{} = CacheVolumes.get(account.id, volume(account).id)
  end

  test "admission caps new keys without preventing retries", %{job: job} do
    for n <- 1..8 do
      assert {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), %{attrs() | key: "cache-#{n}"})
    end

    assert {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), %{attrs() | key: "cache-1"})
    assert {:error, :volume_limit} = CacheVolumes.allocate_for_job(job, identity(), %{attrs() | key: "cache-9"})
  end

  test "history cleanup removes only old acknowledged deletions", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    old = DateTime.add(DateTime.utc_now(), -91 * 86_400)
    use = Repo.get!(Usage, clone.id)
    Repo.update!(Ecto.Changeset.change(use, inserted_at: DateTime.truncate(old, :second)))
    assert :ok = CacheVolumes.prune_history()
    assert Repo.get(Usage, clone.id)
    Repo.update!(Ecto.Changeset.change(use, deleted_at: old))
    assert :ok = CacheVolumes.prune_history()
    assert is_nil(Repo.get(Usage, clone.id))
    assert %Volume{} = volume(account)
  end

  test "size changes are preserved, retries deduplicated, and deletion closes storage", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    id = volume(account).id
    metrics = report("active", false)
    for _ <- 1..3, do: CacheVolumes.report("node", clone.id, metrics)
    assert [first] = CacheVolumes.size_history(account.id, id)
    assert first.measurement.size_bytes == 1024

    CacheVolumes.report("node", clone.id, %{metrics | "size_bytes" => 1536})
    assert [grown, original] = CacheVolumes.size_history(account.id, id)
    assert grown.measurement.size_bytes == 1536
    assert original.measurement.id == first.measurement.id

    CacheVolumes.delete(account.id, id)
    assert Decimal.equal?(CacheVolumes.storage_summary(account.id).retained_bytes, 1536)
    assert length(CacheVolumes.size_history(account.id, id)) == 2

    for _ <- 1..2, do: CacheVolumes.report("node", clone.id, %{"state" => "deleted"})
    assert [deleted, _, _] = CacheVolumes.size_history(account.id, id)
    assert deleted.measurement.deleted
    assert deleted.measurement.size_bytes == 0
    assert deleted.measurement.capacity_bytes == 0
    assert CacheVolumes.storage_summary(account.id).retained_copies == 0
    assert [] = CacheVolumes.size_history(AccountsFixtures.account_fixture().id, id)
  end

  test "account totals include all keys and mark missing sizes instead of silently treating them as zero", %{
    job: job,
    account: account
  } do
    {:ok, measured} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    {:ok, missing} = CacheVolumes.allocate_for_job(job, identity(), %{attrs() | key: "other"})
    CacheVolumes.report("node", measured.id, report("active", false))
    other = AccountsFixtures.account_fixture()
    {:ok, foreign} = CacheVolumes.allocate_for_job(%{job | account_id: other.id}, identity(), attrs())
    CacheVolumes.report("node", foreign.id, report("active", false))

    totals = CacheVolumes.storage_summary(account.id)
    assert totals.volumes == 2
    assert totals.retained_copies == 2
    assert totals.unmeasured_copies == 1
    assert totals.unmeasured_capacity_copies == 1
    assert Decimal.equal?(totals.retained_bytes, 1024)
    assert Decimal.equal?(totals.retained_capacity_bytes, 2048)
    assert length(CacheVolumes.list(account.id, "gradle").volumes) == 1
    assert CacheVolumes.storage_summary(account.id) == totals

    CacheVolumes.report("node", missing.id, %{report("active", false) | "size_bytes" => nil})
    unknown_id = Repo.get!(Usage, missing.id).volume_id
    assert [unknown] = CacheVolumes.size_history(account.id, unknown_id)
    assert is_nil(unknown.measurement.size_bytes)
    assert CacheVolumes.storage_summary(account.id).unmeasured_copies == 1
    assert CacheVolumes.storage_summary(account.id).unmeasured_capacity_copies == 0
  end

  test "volume storage history and recent jobs are scoped and bounded", %{job: job, account: account} do
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    {:ok, other} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("other"), :key, "other"))
    CacheVolumes.report("node", first.id, report())
    CacheVolumes.report("node", other.id, %{report() | "size_bytes" => 8192})
    volume_id = Repo.get!(Usage, first.id).volume_id
    now = DateTime.add(DateTime.utc_now(), 1, :second)
    assert List.last(CacheVolumes.storage_history(account.id, now, volume_id)).used_bytes == 1024
    assert CacheVolumes.storage_history(AccountsFixtures.account_fixture().id, now, volume_id) == []

    for n <- 1..7 do
      {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), attrs("recent-#{n}"))
    end

    recent = CacheVolumes.history(account.id, volume_id, 1, 5)
    assert length(recent) == 5
    assert Enum.all?(recent, &(&1.volume_id == volume_id))
    assert CacheVolumes.history(AccountsFixtures.account_fixture().id, volume_id, 1, 5) == []
  end

  test "history keeps uses when job names are missing and scopes names to account and run", %{job: job, account: account} do
    {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    volume_id = volume(account).id
    assert [usage] = CacheVolumes.history(account.id, volume_id)
    assert is_nil(usage.job_name)
    assert is_nil(usage.workflow_name)

    metadata =
      Repo.insert!(%WorkflowJob{
        workflow_job_id: job.workflow_job_id,
        workflow_run_id: job.workflow_run_id,
        account_id: account.id,
        fleet_name: "test",
        status: "completed",
        job_name: "Build and test",
        workflow_name: "Continuous integration",
        enqueued_at: DateTime.utc_now()
      })

    assert [%{job_name: "Build and test", workflow_name: "Continuous integration"}] =
             CacheVolumes.history(account.id, volume_id)

    metadata = Repo.update!(Ecto.Changeset.change(metadata, workflow_run_id: job.workflow_run_id + 1))
    assert [%{job_name: nil, workflow_name: nil}] = CacheVolumes.history(account.id, volume_id)

    Repo.update!(
      Ecto.Changeset.change(metadata,
        account_id: AccountsFixtures.account_fixture().id,
        workflow_run_id: job.workflow_run_id
      )
    )

    assert [%{job_name: nil, workflow_name: nil}] = CacheVolumes.history(account.id, volume_id)
  end

  test "usage analytics count mounts in the period and preserve missing cache results", %{job: job, account: account} do
    mounts = [
      {~U[2026-09-21 10:15:00.000000Z], true},
      {~U[2026-09-21 10:45:00.000000Z], false},
      {~U[2026-09-21 11:15:00.000000Z], nil},
      {~U[2026-09-21 13:15:00.000000Z], false},
      {nil, true}
    ]

    volume_id =
      mounts
      |> Enum.with_index()
      |> Enum.map(fn {{attached_at, warm}, n} ->
        {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs("mount-#{n}"))
        usage = Repo.get!(Usage, clone.id)

        Repo.update!(
          Ecto.Changeset.change(usage, attached_at: attached_at, warm: warm, inserted_at: ~U[2026-09-01 00:00:00Z])
        )

        usage.volume_id
      end)
      |> hd()

    {:ok, other} = CacheVolumes.allocate_for_job(job, identity(), Map.put(attrs("other"), :key, "other"))

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Usage, other.id), attached_at: ~U[2026-09-21 10:00:00.000000Z], warm: false)
    )

    period = {~U[2026-09-21 10:00:00Z], ~U[2026-09-21 12:00:00Z]}
    analytics = CacheVolumes.usage_analytics(account.id, volume_id, period)
    assert analytics.uses == 3
    assert analytics.hit_rate == 50.0
    account_analytics = CacheVolumes.usage_analytics(account.id, period)
    assert account_analytics.uses == 4
    assert account_analytics.hit_rate == 33.3
    assert Enum.map(account_analytics.points, & &1.hit_rate) == [33.3, nil, nil]
    other_account_analytics = CacheVolumes.usage_analytics(AccountsFixtures.account_fixture().id, period)
    assert other_account_analytics.uses == 0
    assert is_nil(other_account_analytics.hit_rate)
    assert Enum.map(analytics.points, & &1.uses) == [2, 1, 0]
    assert Enum.map(analytics.points, & &1.hit_rate) == [50.0, nil, nil]
    other_account = CacheVolumes.usage_analytics(AccountsFixtures.account_fixture().id, volume_id, period)
    assert other_account.uses == 0
    assert is_nil(other_account.hit_rate)
    daily = CacheVolumes.usage_analytics(account.id, volume_id, {~U[2026-09-19 00:00:00Z], ~U[2026-09-22 00:00:00Z]})
    assert daily.uses == 4
    assert Enum.map(daily.points, & &1.uses) == [0, 0, 4, 0]
  end

  test "storage history carries prior sizes, replaces reports, and subtracts confirmed deletions", %{
    job: job,
    account: account
  } do
    now = ~U[2026-09-22 12:30:00.000000Z]
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())

    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, clone.id), inserted_at: ~U[2026-09-01 11:00:00Z]))

    insert_measurement = fn at, size, deleted ->
      Repo.insert!(%Measurement{
        usage_id: clone.id,
        observed_at: at,
        size_bytes: size,
        capacity_bytes: if(deleted, do: 0, else: 8192),
        deleted: deleted
      })
    end

    insert_measurement.(~U[2026-09-01 12:00:00.000000Z], 1024, false)
    insert_measurement.(~U[2026-09-21 12:05:00.000000Z], 2048, false)
    insert_measurement.(~U[2026-09-21 12:10:00.000000Z], 4096, false)
    insert_measurement.(~U[2026-09-22 11:05:00.000000Z], 0, true)
    insert_measurement.(~U[2026-09-23 12:00:00.000000Z], 9999, false)
    points = CacheVolumes.storage_history(account.id, now)
    assert Enum.map(points, & &1.volumes) == [1, 1, 0, 0]
    assert Enum.map(points, & &1.used_bytes) == [1024, 4096, 0, 0]
    assert Enum.map(points, & &1.capacity_bytes) == [8192, 8192, 0, 0]
    assert hd(points).at == DateTime.add(now, -7 * 86_400)
    assert List.last(points).at == now
    assert CacheVolumes.storage_history(AccountsFixtures.account_fixture().id, now) == []

    period = {~U[2026-09-21 12:06:00.000000Z], ~U[2026-09-21 12:08:00.000000Z]}
    historical = CacheVolumes.storage_history(account.id, period)
    assert Enum.map(historical, & &1.used_bytes) == [2048, 2048]
    assert hd(historical).at == elem(period, 0)
    assert List.last(historical).at == elem(period, 1)
    assert CacheVolumes.storage_history(account.id, {~U[2026-08-01 00:00:00Z], ~U[2026-08-02 00:00:00Z]}) == []
  end

  test "storage history sums concurrent copies and preserves entirely unmeasured fields", %{job: job, account: account} do
    now = ~U[2026-09-22 12:30:00.000000Z]
    {:ok, first} = CacheVolumes.allocate_for_job(job, identity(), attrs("first"))
    {:ok, second} = CacheVolumes.allocate_for_job(job, identity(), attrs("second"))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, first.id), inserted_at: ~U[2026-09-22 10:00:00Z]))
    Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, second.id), inserted_at: ~U[2026-09-22 11:00:00Z]))

    Repo.insert!(%Measurement{
      usage_id: first.id,
      observed_at: ~U[2026-09-22 10:05:00.000000Z],
      size_bytes: nil,
      capacity_bytes: 8192
    })

    Repo.insert!(%Measurement{
      usage_id: first.id,
      observed_at: ~U[2026-09-22 11:05:00.000000Z],
      size_bytes: 1024,
      capacity_bytes: 8192
    })

    Repo.insert!(%Measurement{
      usage_id: second.id,
      observed_at: ~U[2026-09-22 11:10:00.000000Z],
      size_bytes: 2048,
      capacity_bytes: 8192
    })

    points = CacheVolumes.storage_history(account.id, now)
    assert Enum.map(points, & &1.volumes) == [1, 1, 1]
    assert Enum.map(points, & &1.used_bytes) == [nil, 3072, 3072]
    assert Enum.map(points, & &1.capacity_bytes) == [8192, 16_384, 16_384]
  end

  test "volume history includes unmeasured allocations without treating missing sizes as zero", %{
    job: job,
    account: account
  } do
    {:ok, _} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    points = CacheVolumes.storage_history(account.id)
    assert List.last(points).volumes == 1
    assert is_nil(List.last(points).used_bytes)
    assert is_nil(List.last(points).capacity_bytes)
  end

  test "invalid reports leave size history unchanged and pruning follows usage retention", %{job: job, account: account} do
    {:ok, clone} = CacheVolumes.allocate_for_job(job, identity(), attrs())
    id = volume(account).id
    CacheVolumes.report("node", clone.id, report("active", false))
    assert {:error, :invalid_report} = CacheVolumes.report("node", clone.id, %{report() | "size_bytes" => -1})
    assert [_] = CacheVolumes.size_history(account.id, id)
    use = Repo.get!(Usage, clone.id)
    Repo.update!(Ecto.Changeset.change(use, deleted_at: DateTime.add(DateTime.utc_now(), -91 * 86_400)))
    CacheVolumes.prune_history()
    assert [] = CacheVolumes.size_history(account.id, id)
  end

  describe "runner profile writer policy" do
    setup %{account: account, job: job} do
      other_account = AccountsFixtures.account_fixture()
      stub(Catalog, :shapes, fn _ -> [%{vcpus: 4, memory_gb: 16}] end)

      # Limited to the default branch, so each test can widen it explicitly.
      profile =
        Repo.insert!(%Profile{
          account_id: account.id,
          name: "ci-#{System.unique_integer([:positive])}",
          platform: :linux,
          vcpus: 4,
          memory_gb: 16,
          cache_writer_all_branches: false
        })

      %{
        profile: profile,
        other_account: other_account,
        job: Map.put(job, :requested_dispatch_label, Profile.dispatch_label(profile))
      }
    end

    test "by default every successful job from the repository saves, forks never", %{job: job, account: account} do
      profile =
        Repo.insert!(%Profile{account_id: account.id, name: "default-policy", platform: :linux, vcpus: 4, memory_gb: 16})

      job = %{job | requested_dispatch_label: Profile.dispatch_label(profile)}

      for {identity, pod} <- [
            {main_identity(), "main"},
            {branch_identity("feature/x"), "feature"},
            {branch_identity("release/1.0"), "release"}
          ] do
        assert {:ok, %{can_publish: true, read_only_reason: nil}} =
                 CacheVolumes.allocate_for_job(job, identity, attrs(pod))
      end

      fork = %{branch_identity("feature/x") | same_repository: false, writer_branch: nil}

      assert {:ok, %{can_publish: false, read_only_reason: "no_writer_branch"}} =
               CacheVolumes.allocate_for_job(job, fork, attrs("fork"))

      assert {:ok, %{can_publish: false}} =
               CacheVolumes.allocate_for_job(job, branch_identity(nil), attrs("pull-request-target"))

      triggered = nil |> branch_identity() |> Map.put(:read_only_reason, "trigger_job_build")

      assert {:ok, %{can_publish: false, read_only_reason: "trigger_job_build"}} =
               CacheVolumes.allocate_for_job(job, triggered, attrs("triggered"))
    end

    test "limiting a profile to specific branches revokes pending saves from other branches", %{
      job: job,
      account: account
    } do
      profile =
        Repo.insert!(%Profile{account_id: account.id, name: "limited", platform: :linux, vcpus: 4, memory_gb: 16})

      job = %{job | requested_dispatch_label: Profile.dispatch_label(profile)}
      {:ok, main} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main"))
      {:ok, feature} = CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("feature"))
      assert main.can_publish and feature.can_publish

      set_policy(profile, %{cache_writer_all_branches: false})

      assert Repo.get!(Usage, main.id).can_publish
      refute Repo.get!(Usage, feature.id).can_publish

      assert {:ok, %{can_publish: false}} =
               CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("feature-again"))
    end

    test "jobs without a profile follow the default policy", %{job: job} do
      for label <- ["shape-linux-4vcpu-16gb", ""] do
        legacy = %{job | requested_dispatch_label: label}

        assert {:ok, %{can_publish: true}} =
                 CacheVolumes.allocate_for_job(legacy, branch_identity("feature"), attrs("feature-#{label}"))

        fork = %{branch_identity("feature") | same_repository: false, writer_branch: nil}
        assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(legacy, fork, attrs("fork-#{label}"))
      end
    end

    test "deleting a narrowed profile falls back to the default policy", %{job: job, profile: profile} do
      {:ok, feature} = CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("feature"))
      refute feature.can_publish
      {:ok, release} = CacheVolumes.allocate_for_job(job, branch_identity("release"), attrs("release"))
      profile = set_policy(profile, %{cache_writer_branches: ["release"]})
      {:ok, release_again} = CacheVolumes.allocate_for_job(job, branch_identity("release"), attrs("release-again"))
      assert release_again.can_publish
      refute Repo.get!(Usage, release.id).can_publish

      assert {:ok, _} = Profiles.delete(profile)

      assert Repo.get!(Usage, release_again.id).can_publish
      assert {:ok, %{can_publish: true}} = CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("after"))
    end

    test "a profile narrowed to the default branch saves only that branch", %{
      job: job,
      account: account,
      profile: profile
    } do
      assert {:ok, %{can_publish: true} = main} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main"))

      assert %{writer_profile_id: profile_id, writer_default_branch: true, writer_branch: "main"} =
               Repo.get!(Usage, main.id)

      assert profile_id == profile.id

      assert {:ok, %{can_publish: false, read_only_reason: "runner_profile"}} =
               CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("pr"))

      legacy = %{job | requested_dispatch_label: "shape-linux-4vcpu-16gb"}

      assert {:ok, %{can_publish: true} = legacy_use} =
               CacheVolumes.allocate_for_job(legacy, main_identity(), attrs("legacy"))

      assert is_nil(Repo.get!(Usage, legacy_use.id).writer_profile_id)

      assert volume(account).default_branch == "main"
    end

    test "a matching verified branch saves only when its job succeeds", %{
      job: job,
      account: account,
      profile: profile
    } do
      branch_identity = branch_identity("codex/volume-test")
      requested = attrs()
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, branch_identity, requested)
      set_policy(profile, %{cache_writer_branches: ["codex/volume-test"]})
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, branch_identity, requested)

      assert {:ok, %{can_publish: true} = permitted} =
               CacheVolumes.allocate_for_job(job, branch_identity, attrs("new"))

      assert Repo.get!(Usage, permitted.id).writer_profile_id == profile.id

      fork = %{branch_identity | same_repository: false, writer_branch: nil}
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, fork, attrs("fork"))
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, branch_identity("other"), attrs("other"))

      complete(job, "failure")
      assert {:ok, %{action: "delete"}} = publish_report("node", permitted.id)
      assert is_nil(volume(account).head_id)
    end

    test "additional branches match * patterns and the default branch can be turned off", %{job: job, profile: profile} do
      set_policy(profile, %{cache_writer_branches: ["release/*"]})
      assert {:ok, %{can_publish: true}} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main"))

      assert {:ok, %{can_publish: true}} =
               CacheVolumes.allocate_for_job(job, branch_identity("release/1.0"), attrs("release"))

      assert {:ok, %{can_publish: false}} =
               CacheVolumes.allocate_for_job(job, branch_identity("releases"), attrs("releases"))

      set_policy(profile, %{cache_writer_default_branch: false})
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("off-main"))

      assert {:ok, %{can_publish: true}} =
               CacheVolumes.allocate_for_job(job, branch_identity("release/2.0"), attrs("off-release"))

      set_policy(profile, %{cache_writer_branches: ["*"]})

      for {identity, pod} <- [{main_identity(), "any-main"}, {branch_identity("feature/x"), "any-feature"}] do
        assert {:ok, %{can_publish: true}} = CacheVolumes.allocate_for_job(job, identity, attrs(pod))
      end

      assert {:ok, %{can_publish: false}} =
               CacheVolumes.allocate_for_job(job, branch_identity(nil), attrs("pull-request-target"))

      set_policy(profile, %{cache_writer_branches: []})
      assert is_nil(Repo.get!(Profile, profile.id).cache_writer_branches)
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("none"))
    end

    test "jobs outside the profile follow the default policy, not the profile's", %{
      job: job,
      profile: profile,
      other_account: other
    } do
      set_policy(profile, %{cache_writer_default_branch: false, cache_writer_branches: nil})
      assert {:ok, %{can_publish: false}} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("profile"))

      for {label, pod} <- [{"shape-linux-4vcpu-16gb", "legacy"}, {"", "unlabelled"}] do
        assert {:ok, %{can_publish: true}} =
                 CacheVolumes.allocate_for_job(
                   %{job | requested_dispatch_label: label},
                   branch_identity("feature"),
                   attrs(pod)
                 )
      end

      other_job = %{job | account_id: other.id, workflow_job_id: System.unique_integer([:positive])}

      assert {:ok, %{can_publish: true}} =
               CacheVolumes.allocate_for_job(other_job, branch_identity("feature"), attrs("other-account"))
    end

    test "GitLab and Buildkite jobs follow their profile's policy", %{job: job, account: account, profile: profile} do
      default_policy =
        Repo.insert!(%Profile{account_id: account.id, name: "every-branch", platform: :linux, vcpus: 4, memory_gb: 16})

      providers = [
        %{provider: "gitlab", provider_instance: "gitlab.com", scope_id: "123", repository_id: 123},
        %{provider: "buildkite", provider_instance: "org", scope_id: "pipeline:repo", repository_id: nil}
      ]

      for scope <- providers do
        every_branch = %{job | requested_dispatch_label: Profile.dispatch_label(default_policy)}
        pod = &"#{scope.provider}-#{&1}"

        for identity <- [main_identity(), branch_identity("feature/x")] do
          assert {:ok, %{can_publish: true}} =
                   CacheVolumes.allocate_for_job(
                     every_branch,
                     Map.merge(identity, scope),
                     attrs(pod.(identity.writer_branch))
                   )
        end

        assert {:ok, %{can_publish: false}} =
                 CacheVolumes.allocate_for_job(every_branch, Map.merge(branch_identity(nil), scope), attrs(pod.("mr")))

        set_policy(profile, %{cache_writer_default_branch: true, cache_writer_branches: ["release/*"]})

        assert {:ok, %{can_publish: true}} =
                 CacheVolumes.allocate_for_job(job, Map.merge(main_identity(), scope), attrs(pod.("limited-main")))

        assert {:ok, %{can_publish: true}} =
                 CacheVolumes.allocate_for_job(
                   job,
                   Map.merge(branch_identity("release/1.0"), scope),
                   attrs(pod.("limited-release"))
                 )

        assert {:ok, %{can_publish: false}} =
                 CacheVolumes.allocate_for_job(
                   job,
                   Map.merge(branch_identity("feature/x"), scope),
                   attrs(pod.("limited-feature"))
                 )

        set_policy(profile, %{cache_writer_default_branch: false, cache_writer_branches: nil})

        assert {:ok, %{can_publish: false}} =
                 CacheVolumes.allocate_for_job(job, Map.merge(main_identity(), scope), attrs(pod.("no-default")))
      end
    end

    test "turning off the default branch revokes pending GitLab saves granted without a profile", %{
      job: job,
      account: account,
      profile: profile
    } do
      gitlab = %{provider: "gitlab", provider_instance: "gitlab.com", scope_id: "123", repository_id: 123}
      {:ok, legacy} = CacheVolumes.allocate_for_job(job, Map.merge(main_identity(), gitlab), attrs("legacy"))
      Repo.update!(Ecto.Changeset.change(Repo.get!(Usage, legacy.id), writer_profile_id: nil, writer_branch: nil))

      Repo.insert!(%WorkflowJob{
        workflow_job_id: job.workflow_job_id,
        workflow_run_id: job.workflow_run_id,
        account_id: account.id,
        fleet_name: "test",
        status: "running",
        provider: "gitlab",
        requested_dispatch_label: job.requested_dispatch_label,
        enqueued_at: DateTime.utc_now()
      })

      assert Repo.get!(Usage, legacy.id).can_publish
      set_policy(profile, %{cache_writer_default_branch: false})
      refute Repo.get!(Usage, legacy.id).can_publish
    end

    test "narrowing the policy revokes pending saves it no longer allows", %{job: job, profile: profile} do
      set_policy(profile, %{cache_writer_branches: ["*"]})
      {:ok, main} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main"))
      {:ok, feature} = CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("feature"))
      {:ok, release} = CacheVolumes.allocate_for_job(job, branch_identity("release/1.0"), attrs("release"))

      set_policy(profile, %{cache_writer_branches: ["feature", "release/*"]})
      assert Repo.get!(Usage, main.id).can_publish
      assert Repo.get!(Usage, feature.id).can_publish
      assert Repo.get!(Usage, release.id).can_publish

      set_policy(profile, %{cache_writer_default_branch: false})
      refute Repo.get!(Usage, main.id).can_publish
      assert Repo.get!(Usage, feature.id).can_publish
      assert Repo.get!(Usage, release.id).can_publish

      set_policy(profile, %{cache_writer_default_branch: true, cache_writer_branches: nil})
      refute Repo.get!(Usage, feature.id).can_publish
      refute Repo.get!(Usage, release.id).can_publish
      {:ok, main} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main-again"))
      assert main.can_publish
    end

    test "turning off the default branch revokes pending saves allocated before uses recorded their profile", %{
      job: job,
      account: account,
      profile: profile
    } do
      {:ok, legacy} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("legacy"))

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Usage, legacy.id),
          writer_profile_id: nil,
          writer_branch: nil,
          writer_default_branch: false
        )
      )

      pool_job = %{
        job
        | workflow_job_id: System.unique_integer([:positive]),
          requested_dispatch_label: "shape-linux-4vcpu-16gb"
      }

      {:ok, unrelated} = CacheVolumes.allocate_for_job(pool_job, main_identity(), attrs("pool"))

      for executed <- [job, pool_job] do
        Repo.insert!(%WorkflowJob{
          workflow_job_id: executed.workflow_job_id,
          workflow_run_id: executed.workflow_run_id,
          account_id: account.id,
          fleet_name: "test",
          status: "running",
          requested_dispatch_label: executed.requested_dispatch_label,
          enqueued_at: DateTime.utc_now()
        })
      end

      set_policy(profile, %{cache_writer_branches: ["release/*"]})
      assert Repo.get!(Usage, legacy.id).can_publish

      set_policy(profile, %{cache_writer_default_branch: false})
      refute Repo.get!(Usage, legacy.id).can_publish
      assert Repo.get!(Usage, unrelated.id).can_publish
      complete(job)
      assert {:ok, %{action: "delete"}} = publish_report("node", legacy.id)
    end

    test "additions and reordering keep pending saves; deleting the profile falls back to the default policy",
         %{job: job, account: account, profile: profile} do
      legacy = %{job | requested_dispatch_label: ""}
      {:ok, legacy_main} = CacheVolumes.allocate_for_job(legacy, main_identity(), attrs("legacy-main"))
      {:ok, main} = CacheVolumes.allocate_for_job(job, main_identity(), attrs("main"))
      profile = set_policy(profile, %{cache_writer_branches: ["feature", "retained"]})
      {:ok, removed} = CacheVolumes.allocate_for_job(job, branch_identity("feature"), attrs("removed"))
      {:ok, retained} = CacheVolumes.allocate_for_job(job, branch_identity("retained"), attrs("retained"))

      for branches <- [["retained", "feature"], ["new", "feature", "retained"]] do
        set_policy(profile, %{cache_writer_branches: branches})

        for use <- [legacy_main, main, removed, retained], do: assert(Repo.get!(Usage, use.id).can_publish)
      end

      profile = set_policy(profile, %{cache_writer_branches: ["retained"]})
      refute Repo.get!(Usage, removed.id).can_publish
      assert Repo.get!(Usage, retained.id).can_publish

      assert {:ok, _} = Profiles.delete(profile)
      assert Repo.get!(Usage, legacy_main.id).can_publish
      assert Repo.get!(Usage, main.id).can_publish
      assert Repo.get!(Usage, retained.id).can_publish
      refute Repo.get!(Usage, removed.id).can_publish
      complete(job)
      assert {:ok, %{action: "keep"}} = publish_report("node", main.id)
      assert volume(account).head_id == main.id
    end
  end

  describe "cache_grant/1" do
    # GitHub hands a JIT runner any queued job its labels match, so the claimed
    # job (`workflow_job_id`) and the executed one differ; only the second counts.
    setup %{account: account, job: job} do
      fork_run = 900
      own_run = job.workflow_run_id

      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, %{installation_id: "99", client_url: nil}} end)

      stub(GitHubClient, :get_workflow_run, fn %{run_id: run_id} ->
        head_id = if run_id == fork_run, do: 456, else: 123

        {:ok,
         %{
           "id" => run_id,
           "run_attempt" => 1,
           "head_branch" => "feature",
           "event" => "pull_request",
           "repository" => %{"id" => 123},
           "head_repository" => %{"id" => head_id}
         }}
      end)

      stub(GitHubClient, :get_repository, fn _, _ ->
        {:ok, %{"id" => 123, "full_name" => job.repository, "default_branch" => "main"}}
      end)

      stub(Sites, :shard_storage_site, fn "linux-node" -> "gra" end)

      insert_job = fn run_id ->
        id = System.unique_integer([:positive])

        Repo.insert!(
          struct(
            WorkflowJob,
            Map.merge(job, %{
              workflow_job_id: id,
              workflow_run_id: run_id,
              provider: "github",
              status: "running",
              fleet_name: "linux",
              enqueued_at: DateTime.utc_now()
            })
          )
        )

        id
      end

      insert_session = fn claimed, executed ->
        Repo.insert!(%RunnerSession{
          account_id: account.id,
          workflow_job_id: claimed,
          executed_workflow_job_id: executed,
          fleet_name: "linux",
          pod_name: "linux-pod",
          node_name: "linux-node",
          platform: :linux,
          vcpus: 2,
          memory_gb: 8,
          billing_multiplier: 10_000,
          started_at: DateTime.utc_now()
        })
      end

      %{
        fork_job: insert_job.(fork_run),
        own_job: insert_job.(own_run),
        insert_session: insert_session,
        params: %{"pod_name" => "linux-pod", "node_name" => "linux-node"}
      }
    end

    test "grants the repository's own job run on a runner claimed for a fork's", %{
      account: account,
      fork_job: fork_job,
      own_job: own_job,
      insert_session: insert_session,
      params: params
    } do
      insert_session.(fork_job, own_job)
      account_id = account.id

      expect(CacheGrant, :mint, fn ^account_id, [site: "gra", platform: :linux] -> "signed-grant" end)

      assert {:ok, "signed-grant"} = CacheVolumes.cache_grant(params)
    end

    test "withholds it from a fork's job run on a runner claimed for the repository's own", %{
      fork_job: fork_job,
      own_job: own_job,
      insert_session: insert_session,
      params: params
    } do
      insert_session.(own_job, fork_job)
      reject(&CacheGrant.mint/2)

      assert {:error, :untrusted} = CacheVolumes.cache_grant(params)
    end

    test "is pending until GitHub says which job the runner runs", %{
      own_job: own_job,
      insert_session: insert_session,
      params: params
    } do
      session = insert_session.(own_job, nil)
      reject(&CacheGrant.mint/2)

      assert {:error, :pending} = CacheVolumes.cache_grant(params)
      assert_enqueued(worker: ExecutionLookupWorker, args: %{session_id: session.id})
    end
  end

  describe "allocate_checkout/1" do
    setup %{account: account, job: job} do
      job = Map.merge(job, %{head_sha: String.duplicate("a", 40), head_branch: "feature"})

      Repo.insert!(
        struct(
          WorkflowJob,
          Map.merge(job, %{provider: "github", status: "running", fleet_name: "macos", enqueued_at: DateTime.utc_now()})
        )
      )

      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: job.workflow_job_id,
        executed_workflow_job_id: job.workflow_job_id,
        fleet_name: "macos",
        pod_name: "mac-pod",
        node_name: "mac-node",
        platform: :macos,
        vcpus: 2,
        memory_gb: 8,
        billing_multiplier: 10_000,
        started_at: DateTime.utc_now()
      })

      installation = %{installation_id: "99", client_url: nil}
      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, installation} end)
      stub(VCS, :installation_api_url, fn _ -> "https://api.github.com" end)

      stub(GitHubClient, :get_workflow_run, fn _ ->
        {:ok,
         %{
           "id" => job.workflow_run_id,
           "run_attempt" => job.run_attempt,
           "head_branch" => "main",
           "event" => "push",
           "repository" => %{"id" => 123},
           "head_repository" => %{"id" => 123}
         }}
      end)

      stub(GitHubClient, :get_repository, fn _, _ ->
        {:ok, %{"id" => 123, "full_name" => job.repository, "default_branch" => "main"}}
      end)

      params = %{
        "pod_name" => "mac-pod",
        "pod_uid" => "mac-uid",
        "node_name" => "mac-node",
        "architecture" => "arm64",
        "uid" => 501
      }

      %{job: job, params: params}
    end

    test "allocates the repository's checkout volume with what the host needs to build its master", %{
      account: account,
      job: job,
      params: params
    } do
      assert {:ok, checkout} = CacheVolumes.allocate_checkout(params)

      assert checkout.clone_url == "https://github.com/org/repo"
      assert checkout.default_branch == "main"
      assert checkout.commit == job.head_sha
      assert checkout.default_branch_job
      refute Map.has_key?(checkout, :token)
      assert checkout.generation == Repo.get!(Volume, Repo.get!(Usage, checkout.id).volume_id).generation
      assert volume(account).key == "checkout"
      assert volume(account).platform == "macos"
    end

    test "keeps a macOS 27 guest's ASIF checkout on a lineage of its own", %{params: params} do
      {:ok, sparse} = CacheVolumes.allocate_checkout(params)

      assert {:ok, disk} =
               CacheVolumes.allocate_checkout(Map.merge(params, %{"pod_uid" => "mac-uid-2", "format" => "asif"}))

      assert disk.format == "asif"
      refute sparse.format
      assert disk.scope != sparse.scope
      assert disk.volume_key != sparse.volume_key
      assert Repo.get!(Volume, Repo.get!(Usage, disk.id).volume_id).format == "asif"
      assert Repo.get!(Volume, Repo.get!(Usage, sparse.id).volume_id).format == "sparse"
      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(Map.put(params, "format", "raw"))
    end

    test "allocates a Linux job's checkout volume on its own platform and architecture", %{
      account: account,
      job: job,
      params: params
    } do
      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: job.workflow_job_id,
        executed_workflow_job_id: job.workflow_job_id,
        fleet_name: "linux",
        pod_name: "linux-pod",
        node_name: "linux-node",
        platform: :linux,
        vcpus: 2,
        memory_gb: 8,
        billing_multiplier: 10_000,
        started_at: DateTime.utc_now()
      })

      {:ok, mac} = CacheVolumes.allocate_checkout(params)

      assert {:ok, linux} =
               CacheVolumes.allocate_checkout(%{
                 params
                 | "pod_name" => "linux-pod",
                   "pod_uid" => "linux-uid",
                   "node_name" => "linux-node",
                   "architecture" => "amd64",
                   "uid" => 1000
               })

      assert linux.clone_url == "https://github.com/org/repo"
      assert linux.default_branch_job
      refute linux.can_publish
      assert linux.scope != mac.scope
      assert linux.volume_key != mac.volume_key

      volume = Repo.get!(Volume, Repo.get!(Usage, linux.id).volume_id)
      assert {volume.key, volume.platform, volume.architecture, volume.uid} == {"checkout", "linux", "amd64", 1000}
      assert CacheVolumes.storage_name(volume) =~ ~r/^linux-/

      # The Linux host publishes its master as the volume's HEAD, and a cold Linux host restores it.
      digest = String.duplicate("e", 40)
      content = String.duplicate("f", 64)

      assert {:ok, %{generation: 1}} =
               CacheVolumes.image("linux-node", linux.id, %{
                 "operation" => "publish",
                 "image_digest" => digest,
                 "content_digest" => content
               })

      assert {:ok, next} =
               CacheVolumes.allocate_checkout(%{
                 params
                 | "pod_name" => "linux-pod",
                   "pod_uid" => "next-linux-uid",
                   "node_name" => "linux-node",
                   "architecture" => "amd64",
                   "uid" => 1000
               })

      assert {next.base_generation, next.content_digest} == {1, content}
    end

    test "never lets a use of the checkout volume publish, even from the default branch", %{params: params} do
      assert {:ok, %{can_publish: false} = checkout} = CacheVolumes.allocate_checkout(params)
      refute Repo.get!(Usage, checkout.id).can_publish
    end

    test "a pull request from a fork's branch named like the default branch is not a default-branch job", %{
      job: job,
      params: params
    } do
      WorkflowJob |> Repo.get!(job.workflow_job_id) |> Ecto.Changeset.change(head_branch: "main") |> Repo.update!()

      stub(GitHubClient, :get_workflow_run, fn _ ->
        {:ok,
         %{
           "id" => job.workflow_run_id,
           "run_attempt" => job.run_attempt,
           "head_branch" => "main",
           "event" => "pull_request",
           "repository" => %{"id" => 123},
           "head_repository" => %{"id" => 456}
         }}
      end)

      assert {:ok, %{default_branch_job: false}} = CacheVolumes.allocate_checkout(params)
    end

    test "names the volume with a key that survives a clear", %{account: account, params: params} do
      {:ok, first} = CacheVolumes.allocate_checkout(params)
      {:ok, _} = CacheVolumes.delete(account.id, Repo.get!(Usage, first.id).volume_id)
      {:ok, second} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "next-uid"})

      refute second.scope == first.scope
      assert second.volume_key == first.volume_key
    end

    test "a host restores the HEAD under a use whose job is already gone", %{params: params} do
      {:ok, first} = CacheVolumes.allocate_checkout(params)

      publish = %{
        "operation" => "publish",
        "image_digest" => String.duplicate("b", 40),
        "content_digest" => String.duplicate("c", 64)
      }

      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", first.id, publish)

      {:ok, cold} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "cold-uid"})
      CacheVolumes.report("mac-node", cold.id, report())
      CacheVolumes.report("mac-node", cold.id, report("deleted"))
      stub(Runners, :volume_master_download_url, fn _, _, _, _ -> {:ok, "https://storage/head"} end)

      assert {:ok, %{download_url: "https://storage/head", generation: 1}} =
               CacheVolumes.image("other-node", cold.id, %{"operation" => "download", "generation" => 1})
    end

    test "a use seeded on a host without the HEAD still uploads the host's next master", %{params: params} do
      stub(Runners, :volume_master_upload_url, fn _, _, _, _ -> {:ok, "https://storage/upload", "checksum"} end)
      stub(Runners, :track_volume_master_upload, fn _, _, _, _ -> :ok end)
      {:ok, first} = CacheVolumes.allocate_checkout(params)

      publish = %{
        "operation" => "publish",
        "image_digest" => String.duplicate("b", 40),
        "content_digest" => String.duplicate("c", 64)
      }

      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", first.id, publish)
      {:ok, seeded} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "seeded-uid"})
      assert seeded.base_generation == 1
      CacheVolumes.report("mac-node", seeded.id, Map.put(report("active", false), "warm", false))

      assert {:ok, %{upload_url: "https://storage/upload"}} =
               CacheVolumes.image("mac-node", seeded.id, %{
                 publish
                 | "operation" => "upload",
                   "content_digest" => String.duplicate("d", 64)
               })
    end

    test "the host publishes its master once, under a use whose job is already gone", %{params: params} do
      {:ok, checkout} = CacheVolumes.allocate_checkout(params)
      assert {:ok, %{action: "delete"}} = CacheVolumes.report("mac-node", checkout.id, report())
      CacheVolumes.report("mac-node", checkout.id, report("deleted"))
      digest = String.duplicate("b", 40)
      content = String.duplicate("c", 64)
      publish = %{"operation" => "publish", "image_digest" => digest, "content_digest" => content}

      assert {:error, :not_found} = CacheVolumes.image("other-node", checkout.id, publish)
      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", checkout.id, publish)
      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", checkout.id, publish)

      assert {:error, :conflict} =
               CacheVolumes.image("mac-node", checkout.id, %{publish | "content_digest" => String.duplicate("d", 64)})

      assert {:ok, %{base_generation: 1, image_digest: ^digest, content_digest: ^content}} =
               CacheVolumes.allocate_checkout(%{params | "pod_uid" => "next-uid"})
    end

    test "a published checkout use releases its branch and is listed, beside the custom volumes' caps, with what a host restores it from",
         %{account: account, job: job, params: params} do
      {:ok, checkout} = CacheVolumes.allocate_checkout(params)
      digest = String.duplicate("b", 40)
      content = String.duplicate("c", 64)
      publish = %{"operation" => "publish", "image_digest" => digest, "content_digest" => content}

      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", checkout.id, publish)
      assert {:ok, %{action: "delete"}} = CacheVolumes.report("mac-node", checkout.id, report())
      custom = published_mac_volumes(job, for(n <- 1..65, do: "custom-#{n}"))

      account_id = account.id
      checkout_id = checkout.id
      scope = checkout.scope
      volume_key = checkout.volume_key
      checkout_generation = checkout.generation
      heads = CacheVolumes.prefetch_heads("macos", ["node", "mac-node"], DateTime.utc_now())

      listed_custom = for %{kind: "custom"} = head <- heads, do: Repo.get!(Usage, head.id).volume_id
      assert length(listed_custom) == 64
      assert MapSet.subset?(MapSet.new(listed_custom), MapSet.new(custom))

      assert [
               %{
                 kind: "checkout",
                 id: ^checkout_id,
                 account_id: ^account_id,
                 scope: ^scope,
                 generation: 1,
                 image_digest: ^digest,
                 content_digest: ^content,
                 reason: "recent",
                 checkout_generation: ^checkout_generation,
                 clone_url: "https://github.com/org/repo",
                 default_branch: "main",
                 uid: 501,
                 volume_key: ^volume_key
               }
             ] = Enum.filter(heads, &(&1.kind == "checkout"))

      stub(Runners, :volume_master_download_url, fn _, _, ^digest, ^content -> {:ok, "https://storage/head"} end)

      assert {:ok, %{generation: 1, download_url: "https://storage/head"}} =
               CacheVolumes.image("other-node", checkout_id, %{"operation" => "download", "generation" => 1})
    end

    test "follows the setting of the profile the job was dispatched to", %{account: account, job: job, params: params} do
      profile =
        Repo.insert!(%Profile{
          account_id: account.id,
          name: "mac",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          cached_checkouts: false
        })

      WorkflowJob
      |> Repo.get!(job.workflow_job_id)
      |> Ecto.Changeset.change(requested_dispatch_label: Profile.dispatch_label(profile))
      |> Repo.update!()

      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(params)

      profile |> Ecto.Changeset.change(cached_checkouts: true) |> Repo.update!()
      assert {:ok, _} = CacheVolumes.allocate_checkout(params)
    end

    test "is unavailable for GitHub Enterprise Server installations", %{params: params} do
      stub(VCS, :installation_api_url, fn _ -> "https://ghes.example.com/api/v3" end)
      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(params)
    end

    test "is pending until the executed job is known", %{account: account, params: params} do
      Repo.insert!(%RunnerSession{
        account_id: account.id,
        workflow_job_id: System.unique_integer([:positive]),
        fleet_name: "macos",
        pod_name: "waiting-pod",
        node_name: "mac-node",
        platform: :macos,
        vcpus: 2,
        memory_gb: 8,
        billing_multiplier: 10_000,
        started_at: DateTime.utc_now()
      })

      assert {:error, :pending} = CacheVolumes.allocate_checkout(%{params | "pod_name" => "waiting-pod"})
    end

    test "the reserved name cannot be requested as a custom volume", %{params: params} do
      assert {:error, :unavailable} = CacheVolumes.allocate(Map.put(params, "key", "checkout"))
      assert {:ok, _} = CacheVolumes.allocate(Map.put(params, "key", "checkouts"))
    end

    test "a default-branch job may start a master", %{params: params} do
      assert {:ok, %{default_branch_job: true, may_start_master: true}} = CacheVolumes.allocate_checkout(params)
    end

    test "a same-repository branch job starts the first master, and only a default-branch job moves it", %{
      job: job,
      params: params
    } do
      stub_checkout_run(job, %{"head_branch" => "feature", "event" => "push"})
      assert {:ok, branch} = CacheVolumes.allocate_checkout(params)
      assert {branch.default_branch_job, branch.may_start_master, branch.base_generation} == {false, true, 0}

      assert {:ok, %{generation: 1}} = CacheVolumes.image("mac-node", branch.id, checkout_publish("b"))

      assert {:ok, %{base_generation: 1} = next} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "next-uid"})
      assert {:error, :conflict} = CacheVolumes.image("mac-node", next.id, checkout_publish("d"))

      stub_checkout_run(job, %{"head_branch" => "main", "event" => "push"})
      assert {:ok, main} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "main-uid"})
      assert {:ok, %{generation: 2}} = CacheVolumes.image("mac-node", main.id, checkout_publish("e"))
    end

    test "a fork's pull request never starts a master, even when every branch saves", %{job: job, params: params} do
      stub_checkout_run(job, %{
        "head_branch" => "feature",
        "event" => "pull_request",
        "head_repository" => %{"id" => 456},
        "pull_requests" => [%{"head" => %{"repo" => %{"id" => 456}, "ref" => "feature"}}]
      })

      assert {:ok, %{may_start_master: false} = fork} = CacheVolumes.allocate_checkout(params)
      assert {:error, :conflict} = CacheVolumes.image("mac-node", fork.id, checkout_publish("b"))
    end

    test "a same-repository pull request may start a master", %{job: job, params: params} do
      stub_checkout_run(job, %{
        "head_branch" => "feature",
        "event" => "pull_request",
        "pull_requests" => [%{"head" => %{"repo" => %{"id" => 123}, "ref" => "feature"}}]
      })

      assert {:ok, %{may_start_master: true}} = CacheVolumes.allocate_checkout(params)
    end

    test "pull_request_target never starts a master", %{job: job, params: params} do
      stub_checkout_run(job, %{"head_branch" => "feature", "event" => "pull_request_target"})
      assert {:ok, %{may_start_master: false}} = CacheVolumes.allocate_checkout(params)
    end

    test "a profile that saves only listed branches lets only those start a master", %{
      account: account,
      job: job,
      params: params
    } do
      profile =
        Repo.insert!(%Profile{
          account_id: account.id,
          name: "mac",
          platform: :macos,
          vcpus: 6,
          memory_gb: 14,
          cache_writer_all_branches: false,
          cache_writer_branches: ["release/*"]
        })

      WorkflowJob
      |> Repo.get!(job.workflow_job_id)
      |> Ecto.Changeset.change(requested_dispatch_label: Profile.dispatch_label(profile))
      |> Repo.update!()

      stub_checkout_run(job, %{"head_branch" => "feature", "event" => "push"})
      assert {:ok, %{may_start_master: false}} = CacheVolumes.allocate_checkout(params)

      stub_checkout_run(job, %{"head_branch" => "release/1.0", "event" => "push"})
      assert {:ok, %{may_start_master: true}} = CacheVolumes.allocate_checkout(%{params | "pod_uid" => "release-uid"})
    end
  end

  # Queue refs name the pull request they add and the head of the entry before it.
  describe "merge queue jobs" do
    @base_sha String.duplicate("b", 40)
    @queue_ref "gh-readonly-queue/main/pr-7-" <> @base_sha

    setup %{account: account, job: job} do
      stub(KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      installation = %{installation_id: "99", client_url: nil}
      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, installation} end)
      stub(VCS, :installation_api_url, fn _ -> "https://api.github.com" end)

      stub(GitHubClient, :get_repository, fn _, _ ->
        {:ok, %{"id" => 123, "full_name" => job.repository, "default_branch" => "main"}}
      end)

      profile = Repo.insert!(%Profile{account_id: account.id, name: "queue", platform: :linux, vcpus: 4, memory_gb: 16})

      %{profile: profile, job: Map.put(job, :requested_dispatch_label, Profile.dispatch_label(profile))}
    end

    test "a fork's queued pull request never replaces the volume the default branch restores", %{
      account: account,
      job: job
    } do
      stub_queued_pull_request(456)
      queued = running_job(job, "queue-pod", "merge_group", @queue_ref)
      assert {:ok, queue_use} = CacheVolumes.allocate(volume_params("queue-pod"))
      complete(queued)
      publish_report("node", queue_use.id)

      running_job(job, "main-pod", "push", "main")
      assert {:ok, main} = CacheVolumes.allocate(volume_params("main-pod"))

      assert %{base_generation: 0, image_digest: nil, content_digest: nil} = main
      assert is_nil(volume(account).head_id)
      refute queue_use.can_publish
    end

    test "a fork's queued pull request never saves, even when the profile names the queue", %{job: job, profile: profile} do
      set_policy(profile, %{cache_writer_branches: ["gh-readonly-queue/*"]})
      stub_queued_pull_request(456)
      running_job(job, "fork-pod", "merge_group", @queue_ref)

      assert {:ok, %{can_publish: false, read_only_reason: "no_writer_branch"}} =
               CacheVolumes.allocate(volume_params("fork-pod"))
    end

    test "a new profile saves the repository's own entries and records who wrote them", %{job: job} do
      stub_queued_pull_request(123)
      queued = running_job(job, "queue-pod", "merge_group", @queue_ref)
      assert {:ok, %{can_publish: true} = queue_use} = CacheVolumes.allocate(volume_params("queue-pod"))
      complete(queued)
      publish_report("node", queue_use.id)

      running_job(job, "main-pod", "push", "main")
      assert {:ok, %{base_generation: 1} = main} = CacheVolumes.allocate(volume_params("main-pod"))
      assert main.parent_id == queue_use.id

      writer = Repo.get!(Usage, queue_use.id)
      assert {writer.published_generation, writer.writer_branch} == {1, @queue_ref}
      assert {writer.workflow_job_id, writer.workflow_run_id} == {queued.workflow_job_id, queued.workflow_run_id}
      refute writer.writer_default_branch
    end

    test "a profile limited to specific branches saves the queue's jobs only when a pattern names the queue", %{
      job: job,
      profile: profile
    } do
      for {policy, saves?} <- [
            {%{cache_writer_all_branches: true, cache_writer_branches: nil}, true},
            {%{cache_writer_all_branches: false, cache_writer_branches: nil}, false},
            {%{cache_writer_all_branches: false, cache_writer_branches: ["*", "gh-*"]}, false},
            {%{cache_writer_all_branches: false, cache_writer_branches: ["gh-readonly-queue/release/*"]}, false},
            {%{cache_writer_all_branches: false, cache_writer_branches: ["gh-readonly-queue/main/*"]}, true}
          ] do
        set_policy(profile, policy)
        pod = Ecto.UUID.generate()
        assert {:ok, use} = CacheVolumes.allocate_for_job(job, branch_identity(@queue_ref), attrs(pod))
        assert {policy, use.can_publish} == {policy, saves?}
        assert use.read_only_reason == if(saves?, do: nil, else: "runner_profile")
      end

      set_policy(profile, %{cache_writer_all_branches: true, cache_writer_branches: nil})
      assert {:ok, pending} = CacheVolumes.allocate_for_job(job, branch_identity(@queue_ref), attrs("pending"))
      assert pending.can_publish
      set_policy(profile, %{cache_writer_all_branches: false, cache_writer_branches: ["*"]})
      refute Repo.get!(Usage, pending.id).can_publish

      unprofiled = %{job | requested_dispatch_label: ""}

      assert {:ok, %{can_publish: true}} =
               CacheVolumes.allocate_for_job(unprofiled, branch_identity(@queue_ref), attrs("unprofiled"))
    end

    test "a fork's queued pull request never starts a checkout master", %{job: job} do
      job = Map.put(job, :head_sha, String.duplicate("a", 40))

      stub_queued_pull_request(456)
      running_job(job, "fork-pod", "merge_group", @queue_ref)
      assert {:ok, fork} = CacheVolumes.allocate_checkout(volume_params("fork-pod"))
      assert {fork.default_branch_job, fork.may_start_master} == {false, false}
      assert {:error, :conflict} = CacheVolumes.image("node", fork.id, checkout_publish("b"))

      stub_queued_pull_request(123)
      running_job(job, "queue-pod", "merge_group", @queue_ref)

      assert {:ok, %{default_branch_job: false, may_start_master: true}} =
               CacheVolumes.allocate_checkout(volume_params("queue-pod"))
    end

    test "a queue that may hold a fork's pull request never gets the cache-signing grant", %{job: job, profile: profile} do
      stub(Sites, :shard_storage_site, fn "node" -> nil end)
      stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant" end)

      for {name, head_repository, event, policy, reason} <- [
            {"a fork's", 456, "merge_group", %{}, "merge_queue_fork"},
            {"a fork's in a run its push started", 456, "push", %{}, "merge_queue_fork"},
            {"a fork's in a run that has no writer branch", 456, "create", %{}, "merge_queue_fork"},
            {"a fork's when the profile doesn't save the queue", 456, "merge_group", %{cache_writer_all_branches: false},
             "merge_queue_fork"},
            {"one GitHub can't read", :unavailable, "merge_group", %{}, "merge_queue_unverified"}
          ] do
        set_policy(profile, Map.merge(%{cache_writer_all_branches: true}, policy))
        stub_queued_pull_request(head_repository)
        pod = Ecto.UUID.generate()
        queued = running_job(job, pod, event, @queue_ref)

        log =
          capture_log(fn ->
            assert {name, CacheVolumes.cache_grant(%{"pod_name" => pod, "node_name" => "node"})} ==
                     {name, {:error, :untrusted}}
          end)

        assert log =~ "refused for run #{queued.workflow_run_id} of org/repo: #{reason}"
      end
    end

    test "the repository's own queue gets the cache-signing grant, whether or not its profile saves the queue", %{
      job: job,
      profile: profile
    } do
      stub(Sites, :shard_storage_site, fn "node" -> nil end)
      stub(CacheGrant, :mint, fn _account_id, _opts -> "signed-grant" end)
      stub_queued_pull_request(123)

      for saves? <- [true, false] do
        set_policy(profile, %{cache_writer_all_branches: saves?})
        pod = Ecto.UUID.generate()
        running_job(job, pod, "merge_group", @queue_ref)
        assert {:ok, "signed-grant"} = CacheVolumes.cache_grant(%{"pod_name" => pod, "node_name" => "node"})
      end
    end
  end

  # A job of its own, running on a pod of its own, whose run GitHub reports the way
  # it reports merge groups: the repository is its own head and no pull request is listed.
  defp running_job(job, pod, event, branch) do
    id = System.unique_integer([:positive])
    job = %{job | workflow_job_id: id, workflow_run_id: id}

    Repo.insert!(
      struct(
        WorkflowJob,
        Map.merge(job, %{provider: "github", status: "running", fleet_name: "linux", enqueued_at: DateTime.utc_now()})
      )
    )

    Repo.insert!(%RunnerSession{
      account_id: job.account_id,
      workflow_job_id: id,
      executed_workflow_job_id: id,
      fleet_name: "linux",
      pod_name: pod,
      node_name: "node",
      platform: :linux,
      vcpus: 4,
      memory_gb: 16,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now()
    })

    stub_checkout_run(job, %{"event" => event, "head_branch" => branch, "pull_requests" => []})
    job
  end

  defp volume_params(pod) do
    %{
      "pod_name" => pod,
      "pod_uid" => pod,
      "node_name" => "node",
      "key" => "gradle/caches",
      "architecture" => "amd64",
      "uid" => 1001
    }
  end

  # Pull request 7, alone in the queue: the entry before it is already on main.
  defp stub_queued_pull_request(head_repository_id) do
    stub(GitHubClient, :get_pull_request, fn %{repository_full_handle: "org/repo", pr_number: 7} ->
      case head_repository_id do
        :unavailable -> {:error, :server_error}
        id -> {:ok, %{"head" => %{"repo" => %{"id" => id}}}}
      end
    end)

    stub(GitHubClient, :compare_commits, fn %{base: @base_sha, head: "main"} -> {:ok, %{"status" => "ahead"}} end)
  end

  defp stub_checkout_run(job, run) do
    stub(GitHubClient, :get_workflow_run, fn _ ->
      {:ok,
       Map.merge(
         %{
           "id" => job.workflow_run_id,
           "run_attempt" => job.run_attempt,
           "repository" => %{"id" => 123},
           "head_repository" => %{"id" => 123}
         },
         run
       )}
    end)
  end

  defp checkout_publish(digit) do
    %{
      "operation" => "publish",
      "image_digest" => String.duplicate(digit, 40),
      "content_digest" => String.duplicate(digit, 64)
    }
  end

  describe "allocate_checkout/1 for an API job" do
    setup %{account: account} do
      %{account: account, params: api_checkout_job(account, %{})}
    end

    test "a default-branch job gets a checkout of its repository URL, which other spellings of the URL share", %{
      account: account,
      params: params
    } do
      assert {:ok, checkout} = CacheVolumes.allocate_checkout(params)

      assert checkout.clone_url == "https://git.example.com/acme/app"
      assert checkout.default_branch == "main"
      assert checkout.default_branch_job
      assert checkout.may_start_master
      refute checkout.can_publish

      volume = volume(account)
      assert {volume.provider, volume.provider_instance, volume.key} == {"api", "git.example.com", "checkout"}
      assert volume.clone_url == "https://git.example.com/acme/app"
      assert volume.default_branch == "main"

      other =
        api_checkout_job(account, %{repository_url: "https://GIT.example.com:443/acme/app.git/", pod: "other"})

      assert {:ok, %{scope: scope}} = CacheVolumes.allocate_checkout(other)
      assert scope == checkout.scope

      elsewhere = api_checkout_job(account, %{repository_url: "https://git.example.com/acme/other", pod: "elsewhere"})
      assert {:ok, %{scope: elsewhere_scope}} = CacheVolumes.allocate_checkout(elsewhere)
      assert elsewhere_scope != checkout.scope
    end

    test "a job on another branch, or one without a default branch, reads the master but never starts or moves it",
         %{account: account, params: params} do
      branch = api_checkout_job(account, %{ref: "refs/heads/feature", pod: "branch"})
      tag = api_checkout_job(account, %{ref: "refs/tags/main", pod: "tag"})
      unnamed = api_checkout_job(account, %{default_branch: nil, pod: "unnamed"})

      # Nothing recorded the default branch yet, so a job that names none has no master to read.
      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(unnamed)

      for job <- [branch, tag] do
        assert {:ok, checkout} = CacheVolumes.allocate_checkout(job)
        refute checkout.default_branch_job
        refute checkout.may_start_master
      end

      {:ok, _} = CacheVolumes.allocate_checkout(params)
      assert {:ok, read} = CacheVolumes.allocate_checkout(unnamed)
      assert read.default_branch == "main"
      refute read.default_branch_job
      refute read.may_start_master
    end

    test "is refused when the job opts out or the URL is not a plain HTTPS URL", %{
      account: account
    } do
      opted_out = api_checkout_job(account, %{cached_checkout: false, pod: "opted-out"})
      query = api_checkout_job(account, %{repository_url: "https://git.example.com/acme/app?x=1", pod: "query"})
      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(opted_out)
      assert {:error, :unavailable} = CacheVolumes.allocate_checkout(query)
    end

    test "never reaches custom volumes, and its master is listed with the URL a host restores it from", %{
      account: account,
      params: params
    } do
      assert {:error, :unavailable} = CacheVolumes.allocate(Map.put(params, "key", "gradle"))
      assert {:error, :unavailable} = CacheVolumes.cache_grant(params)

      {:ok, checkout} = CacheVolumes.allocate_checkout(params)
      assert {:ok, %{generation: 1}} = CacheVolumes.image("api-node", checkout.id, checkout_publish("b"))

      account_id = account.id

      assert [
               %{
                 kind: "checkout",
                 account_id: ^account_id,
                 generation: 1,
                 clone_url: "https://git.example.com/acme/app",
                 default_branch: "main",
                 uid: 1000
               }
             ] = CacheVolumes.prefetch_heads("linux", ["api-node"], DateTime.utc_now())

      assert {:ok, %{base_generation: 1}} = CacheVolumes.allocate_checkout(api_checkout_job(account, %{pod: "next"}))
    end
  end

  # An API job running on a Linux pod `api-<pod>` of node `api-node`, and the
  # agent's checkout request for it.
  defp api_checkout_job(account, overrides) do
    overrides =
      Map.merge(
        %{
          repository_url: "https://git.example.com/acme/app",
          ref: "refs/heads/main",
          default_branch: "main",
          cached_checkout: true,
          pod: "pod"
        },
        overrides
      )

    id = System.unique_integer([:positive])

    Repo.insert!(%APIJob{
      workflow_job_id: id,
      account_id: account.id,
      name: "check",
      repository: "acme/app",
      repository_url: overrides.repository_url,
      ref: overrides.ref,
      commit_sha: String.duplicate("a", 40),
      default_branch: overrides.default_branch,
      cached_checkout: overrides.cached_checkout,
      payload: "{}"
    })

    Repo.insert!(%WorkflowJob{
      workflow_job_id: id,
      workflow_run_id: id,
      account_id: account.id,
      provider: "api",
      status: "running",
      fleet_name: "linux",
      repository: "acme/app",
      head_sha: String.duplicate("a", 40),
      run_attempt: 1,
      enqueued_at: DateTime.utc_now()
    })

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: id,
      executed_workflow_job_id: id,
      fleet_name: "linux",
      pod_name: "api-" <> overrides.pod,
      node_name: "api-node",
      platform: :linux,
      vcpus: 2,
      memory_gb: 8,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now()
    })

    %{
      "pod_name" => "api-" <> overrides.pod,
      "pod_uid" => "api-uid-" <> overrides.pod,
      "node_name" => "api-node",
      "architecture" => "amd64",
      "uid" => 1000
    }
  end

  describe "a use that started empty although its volume has a saved head" do
    setup do
      stub(Runners, :volume_master_upload_url, fn _, _, _, _ -> {:ok, "https://1.1.1.1/upload", "checksum"} end)
      stub(Runners, :track_volume_master_upload, fn _, _, _, _ -> :ok end)
      :ok
    end

    defp mac_attrs(pod, key), do: Map.put(%{attrs(pod) | key: key}, :platform, "macos")

    defp saved_head(job, key, size) do
      {:ok, head} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("head", key))
      if is_nil(Repo.get_by(JobCompletion, workflow_job_id: job.workflow_job_id)), do: complete(job)
      assert {:ok, %{action: "keep"}} = publish_report("node", head.id, %{"size_bytes" => size})
      head
    end

    defp finished(id, size, warm \\ false),
      do: CacheVolumes.report("node", id, Map.merge(report(), %{"size_bytes" => size, "warm" => warm}))

    defp image(id, operation) do
      CacheVolumes.image("node", id, %{
        "operation" => operation,
        "image_digest" => :sha |> :crypto.hash(id) |> Base.encode16(case: :lower),
        "content_digest" => :sha256 |> :crypto.hash(id) |> Base.encode16(case: :lower)
      })
    end

    test "replaces it only with at least twice its size and 1 GB more", %{job: job} do
      for {key, head_size, size, replaces?} <- [
            {"tiny-head", 80_000_000, 15_000_000_000, true},
            {"double", 1_000_000_000, 2_000_000_000, true},
            {"less-than-double", 1_000_000_000, 1_999_999_999, false},
            {"less-than-1-gb-more", 300_000_000, 1_299_999_999, false},
            {"exactly-1-gb-more", 300_000_000, 1_300_000_000, true},
            {"smaller", 9_000_000_000, 4_900_000_000, false},
            {"same", 4_622_692_352, 4_625_457_152, false}
          ] do
        saved_head(job, key, head_size)
        {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("cold", key))
        assert cold.base_generation == 1

        if replaces? do
          assert {:ok, %{action: "seal", cold_publish: true}} = finished(cold.id, size), key
          assert {:ok, %{upload_url: _}} = image(cold.id, "upload"), key
          assert {:ok, %{generation: 2}} = image(cold.id, "publish"), key
        else
          assert {:ok, decision} = finished(cold.id, size)
          assert decision == %{action: "seal"}, key
          assert {:error, :conflict} = image(cold.id, "upload"), key
        end
      end
    end

    test "a warm use is not held to the rule", %{job: job} do
      saved_head(job, "warm", 9_000_000_000)
      {:ok, warm} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("warm", "warm"))
      assert {:ok, decision} = finished(warm.id, 1_000_000, true)
      assert decision == %{action: "seal"}
      assert {:ok, %{upload_url: _}} = image(warm.id, "upload")
    end

    test "an unknown size never replaces the saved head", %{job: job} do
      saved_head(job, "unknown-head", nil)
      {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("cold", "unknown-head"))
      assert {:ok, decision} = finished(cold.id, 15_000_000_000)
      assert decision == %{action: "seal"}
      assert {:error, :conflict} = image(cold.id, "upload")

      saved_head(job, "unknown-use", 80_000_000)
      {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("cold", "unknown-use"))
      assert {:ok, decision} = finished(cold.id, nil)
      assert decision == %{action: "seal"}
      assert {:error, :conflict} = image(cold.id, "upload")
    end

    test "only the head it started from can be replaced", %{job: job} do
      saved_head(job, "advanced", 80_000_000)
      {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("cold", "advanced"))
      {:ok, warm} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("warm", "advanced"))
      assert {:ok, %{action: "keep"}} = publish_report("node", warm.id, %{"size_bytes" => 100_000_000})

      assert {:ok, %{action: "delete"}} = finished(cold.id, 15_000_000_000)
      assert {:error, :conflict} = image(cold.id, "upload")
    end

    test "races a warm use of the same base through the head's compare-and-swap", %{job: job, account: account} do
      saved_head(job, "race", 80_000_000)
      {:ok, cold} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("cold", "race"))
      {:ok, warm} = CacheVolumes.allocate_for_job(job, identity(), mac_attrs("warm", "race"))
      assert {:ok, %{action: "seal", cold_publish: true}} = finished(cold.id, 15_000_000_000)
      assert {:ok, %{action: "seal"}} = finished(warm.id, 100_000_000, true)
      assert {:ok, %{upload_url: _}} = image(cold.id, "upload")
      assert {:ok, %{upload_url: _}} = image(warm.id, "upload")

      assert {:ok, %{generation: 2}} = image(cold.id, "publish")
      assert {:ok, %{conflict: true}} = image(warm.id, "publish")
      assert Repo.get!(Usage, warm.id).status == "discarded"
      volume = Repo.get!(Volume, Repo.get!(Usage, cold.id).volume_id)
      assert volume.head_id == cold.id
      assert %{generation: 2} = VolumeHeads.get_head(account.id, CacheVolumes.storage_name(volume))
    end
  end

  describe "multipart master uploads" do
    @md5 Base.encode64(:crypto.hash(:md5, "part"))

    setup %{job: job} do
      {:ok, use} = CacheVolumes.allocate_for_job(job, identity(), attrs())
      complete(job)

      params = %{
        "image_digest" => String.duplicate("b", 40),
        "content_digest" => String.duplicate("c", 64),
        "upload_id" => "upload-1"
      }

      %{use: use, params: params}
    end

    defp multipart(id, operation, params, extra \\ %{}),
      do: CacheVolumes.image("node", id, params |> Map.merge(extra) |> Map.put("operation", operation))

    defp sums(numbers), do: Enum.map(numbers, &%{"part_number" => &1, "content_md5" => @md5})

    test "a host uploads its master in parts, completes it and publishes it", %{use: use, params: params} do
      expect(Runners, :start_volume_master_upload, fn _, _, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", _ ->
        {:ok, "upload-1"}
      end)

      expect(Runners, :volume_master_part_urls, fn _, _, _, _, "upload-1", [{1, @md5}, {2, @md5}] ->
        {:ok, [%{part_number: 1, url: "https://1.1.1.1/1"}, %{part_number: 2, url: "https://1.1.1.1/2"}]}
      end)

      expect(Runners, :complete_volume_master_upload, fn _, _, _, _, "upload-1", parts ->
        assert parts == [{1, ~s("a")}, {2, ~s("b")}]
        :ok
      end)

      assert {:ok, %{upload_id: "upload-1"}} = multipart(use.id, "upload", params, %{"multipart" => true})

      assert {:ok, %{parts: [%{part_number: 1}, %{part_number: 2}]}} =
               multipart(use.id, "upload_parts", params, %{"parts" => sums([1, 2])})

      parts = [%{"part_number" => 2, "etag" => ~s("b")}, %{"part_number" => 1, "etag" => ~s("a")}]
      assert {:ok, %{}} = multipart(use.id, "complete", params, %{"parts" => parts})
      assert {:ok, %{generation: 1}} = multipart(use.id, "publish", params)
    end

    test "a host that does not ask for parts, or storage that cannot take them, gets one PUT", %{
      use: use,
      params: params
    } do
      stub(Runners, :volume_master_upload_url, fn _, _, _, _ -> {:ok, "https://1.1.1.1/upload", "checksum"} end)
      stub(Runners, :track_volume_master_upload, fn _, _, _, _ -> :ok end)
      # Only the request that asks for parts may start a multipart upload.
      expect(Runners, :start_volume_master_upload, fn _, _, _, _ -> :unsupported end)
      assert {:ok, %{upload_url: "https://1.1.1.1/upload"}} = multipart(use.id, "upload", params)

      assert {:ok, %{upload_url: "https://1.1.1.1/upload"}} =
               multipart(use.id, "upload", params, %{"multipart" => true})
    end

    test "part links and completion stop once another job advanced the lineage", %{
      use: use,
      params: params,
      job: job
    } do
      {:ok, other} = CacheVolumes.allocate_for_job(job, identity(), attrs("other"))
      assert {:ok, %{action: "keep"}} = publish_report("node", other.id)
      reject(&Runners.volume_master_part_urls/6)
      reject(&Runners.complete_volume_master_upload/6)

      assert {:error, :conflict} = multipart(use.id, "upload_parts", params, %{"parts" => sums([1])})

      assert {:error, :conflict} =
               multipart(use.id, "complete", params, %{"parts" => [%{"part_number" => 1, "etag" => "e"}]})
    end

    test "malformed part requests are refused", %{use: use, params: params} do
      reject(&Runners.volume_master_part_urls/6)
      reject(&Runners.complete_volume_master_upload/6)

      for parts <- [
            [],
            sums([0]),
            sums([10_001]),
            sums([1, 1]),
            sums(1..65),
            [%{"part_number" => 1}],
            [%{"part_number" => 1, "content_md5" => "not-base64-md5"}],
            [%{"part_number" => "1", "content_md5" => @md5}],
            nil
          ] do
        assert {:error, :invalid_request} = multipart(use.id, "upload_parts", params, %{"parts" => parts})
      end

      for parts <- [
            [],
            [%{"part_number" => 1}],
            [%{"part_number" => 1, "etag" => ""}],
            [%{"part_number" => 1, "etag" => "a"}, %{"part_number" => 1, "etag" => "b"}],
            nil
          ] do
        assert {:error, :invalid_request} = multipart(use.id, "complete", params, %{"parts" => parts})
      end

      assert {:error, :invalid_request} =
               multipart(use.id, "upload_parts", Map.delete(params, "upload_id"), %{"parts" => sums([1])})
    end

    test "storage failures are unavailable, so the host retries them", %{use: use, params: params} do
      stub(Runners, :start_volume_master_upload, fn _, _, _, _ -> :error end)
      stub(Runners, :volume_master_part_urls, fn _, _, _, _, _, _ -> :error end)
      stub(Runners, :complete_volume_master_upload, fn _, _, _, _, _, _ -> :error end)

      assert {:error, :unavailable} = multipart(use.id, "upload", params, %{"multipart" => true})
      assert {:error, :unavailable} = multipart(use.id, "upload_parts", params, %{"parts" => sums([1])})

      assert {:error, :unavailable} =
               multipart(use.id, "complete", params, %{"parts" => [%{"part_number" => 1, "etag" => "e"}]})
    end

    test "the host that started an upload can abort it, even after a conflict", %{
      use: use,
      params: params,
      job: job
    } do
      {:ok, other} = CacheVolumes.allocate_for_job(job, identity(), attrs("other"))
      assert {:ok, %{action: "keep"}} = publish_report("node", other.id)
      expect(Runners, :abort_volume_master_upload, fn _, _, _, _, "upload-1" -> :ok end)

      assert {:ok, %{}} = multipart(use.id, "abort", params)
      assert {:error, :not_found} = CacheVolumes.image("other-node", use.id, Map.put(params, "operation", "abort"))
    end
  end

  describe "allocate_sandbox_checkout/3" do
    setup %{account: account} do
      installation = %{installation_id: "99", client_url: nil}
      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, installation} end)
      stub(VCS, :installation_api_url, fn _ -> "https://api.github.com" end)

      stub(GitHubClient, :get_repository, fn _, "Org/Repo" ->
        {:ok, %{"id" => 123, "full_name" => "org/repo", "default_branch" => "trunk"}}
      end)

      stub(GitHubClient, :get_branch, fn _, "org/repo", "trunk" ->
        {:ok, %{"commit" => %{"sha" => String.duplicate("c", 40)}}}
      end)

      %{sandbox: %{account_id: account.id, node_name: "mac-node", platform: :darwin}}
    end

    test "allocates the volume the repository's CI jobs use, at the default branch's head", %{
      account: account,
      job: job,
      sandbox: sandbox
    } do
      # A CI job of the repository ran as UID 501, not the runner image's default.
      {:ok, ci} =
        CacheVolumes.allocate_for_job(
          job,
          %{repository_id: 123, trusted: true, default_branch: "trunk", writer_branch: "trunk"},
          %{
            pod_name: "ci-pod",
            pod_uid: "ci-uid",
            node_name: "mac-node",
            key: "checkout",
            architecture: "arm64",
            platform: "macos",
            uid: 501
          }
        )

      assert {:ok, checkout} = CacheVolumes.allocate_sandbox_checkout(sandbox, "Org/Repo", "claude-code-work")

      assert Repo.get!(Usage, checkout.id).volume_id == Repo.get!(Usage, ci.id).volume_id
      assert checkout.uid == 501
      assert checkout.commit == String.duplicate("c", 40)
      assert checkout.default_branch == "trunk"
      assert checkout.clone_url == "https://github.com/org/repo"
      # Only an export of that commit moves the master, and the use itself never publishes.
      assert checkout.default_branch_job
      refute checkout.may_start_master
      refute checkout.can_publish

      usage = Repo.get!(Usage, checkout.id)
      assert usage.writer_default_branch
      assert is_nil(usage.workflow_job_id)
      assert usage.node_name == "mac-node"

      # A retried start of the same worker reuses its use.
      assert {:ok, %{id: id}} = CacheVolumes.allocate_sandbox_checkout(sandbox, "Org/Repo", "claude-code-work")
      assert id == checkout.id
      assert Repo.aggregate(from(v in Volume, where: v.account_id == ^account.id), :count) == 1
    end

    test "takes the runner image's user for a repository without CI checkouts", %{sandbox: sandbox} do
      assert {:ok, %{uid: 502}} = CacheVolumes.allocate_sandbox_checkout(sandbox, "Org/Repo", "work")

      assert {:ok, %{uid: 1000}} =
               CacheVolumes.allocate_sandbox_checkout(%{sandbox | platform: :linux}, "Org/Repo", "work")
    end

    test "recent_sandbox_checkout_nodes/4 lists the nodes sandboxes recently used the checkout on, newest first", %{
      account: account,
      job: job,
      sandbox: sandbox
    } do
      linux = %{sandbox | platform: :linux}
      now = DateTime.utc_now()

      # A CI job's use leaves a master on its node but no prepared workspace.
      {:ok, _ci} =
        CacheVolumes.allocate_for_job(
          job,
          %{repository_id: 123, trusted: true, default_branch: "trunk", writer_branch: "trunk"},
          %{
            pod_name: "ci-pod",
            pod_uid: "ci-uid",
            node_name: "ci-node",
            key: "checkout",
            architecture: "amd64",
            platform: "linux",
            uid: 1000
          }
        )

      {:ok, old} = CacheVolumes.allocate_sandbox_checkout(%{linux | node_name: "old-node"}, "Org/Repo", "w1")
      {:ok, earlier} = CacheVolumes.allocate_sandbox_checkout(%{linux | node_name: "earlier-node"}, "Org/Repo", "w2")
      {:ok, _latest} = CacheVolumes.allocate_sandbox_checkout(%{linux | node_name: "latest-node"}, "Org/Repo", "w3")
      {:ok, _mac} = CacheVolumes.allocate_sandbox_checkout(sandbox, "Org/Repo", "w4")

      for {use, hours} <- [{old, 7}, {earlier, 1}] do
        at = DateTime.add(now, -hours * 60 * 60, :second)
        Repo.update_all(from(u in Usage, where: u.id == ^use.id), set: [inserted_at: at])
      end

      since = DateTime.add(now, -6 * 60 * 60, :second)

      assert CacheVolumes.recent_sandbox_checkout_nodes(account.id, "ORG/repo", "linux", since) ==
               ["latest-node", "earlier-node"]

      assert CacheVolumes.recent_sandbox_checkout_nodes(account.id, "org/other", "linux", since) == []
    end

    test "is unavailable for a repository the installation cannot read", %{account: account, sandbox: sandbox} do
      stub(GitHubClient, :get_repository, fn _, _ -> {:error, "Not Found"} end)

      assert {:error, :unavailable} = CacheVolumes.allocate_sandbox_checkout(sandbox, "org/private", "work")
      assert {:error, :unavailable} = CacheVolumes.allocate_sandbox_checkout(sandbox, "../repo", "work")
      refute Repo.exists?(from(v in Volume, where: v.account_id == ^account.id))
    end
  end

  describe "sandbox_caches/2" do
    setup do
      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:ok, %{installation_id: "99", client_url: nil}} end)
      stub(VCS, :installation_api_url, fn _ -> "https://api.github.com" end)

      stub(GitHubClient, :get_repository, fn _, "Org/Repo" ->
        {:ok, %{"id" => 123, "full_name" => "org/repo", "default_branch" => "main"}}
      end)

      stub(Runners, :volume_master_upload_url, fn _, _, _, _ -> {:ok, "https://1.1.1.1/upload", "checksum"} end)
      stub(Runners, :track_volume_master_upload, fn _, _, _, _ -> :ok end)
      :ok
    end

    # A Linux volume of the repository whose default-branch job saved a head,
    # last used `hours` ago.
    # `paths` is what the host reported for its manifest, or :unreported.
    defp saved_linux_volume(job, key, hours, paths \\ :unreported) do
      job = %{job | workflow_job_id: System.unique_integer([:positive])}
      {:ok, use} = CacheVolumes.allocate_for_job(job, main_identity(), %{attrs("pod-" <> key) | key: key})
      complete(job)

      if paths != :unreported do
        assert {:ok, %{generation: _}} =
                 CacheVolumes.image("node", use.id, %{
                   "operation" => "publish",
                   "image_digest" => :sha |> :crypto.hash(use.id) |> Base.encode16(case: :lower),
                   "content_digest" => :sha256 |> :crypto.hash(use.id) |> Base.encode16(case: :lower),
                   "paths" => paths
                 })
      end

      assert {:ok, %{action: "keep"}} = publish_report("node", use.id)
      volume_id = Repo.get!(Usage, use.id).volume_id
      used_at = DateTime.utc_now() |> DateTime.add(-hours * 60 * 60, :second) |> DateTime.truncate(:second)
      Repo.update_all(from(v in Volume, where: v.id == ^volume_id), set: [last_used_at: used_at])
      volume_id
    end

    test "lists the heads the repository's next CI jobs would mount, most recently used Linux volume first", %{
      account: account,
      job: job
    } do
      older = saved_linux_volume(job, "older", 5)
      recent = saved_linux_volume(job, "recent", 1)
      # Newer still, but never offered: the session's checkout comes separately,
      # and a Docker data root is not a cache drive.
      for key <- ["checkout", "docker"] do
        id = saved_linux_volume(job, "reserved-" <> key, 0)
        Repo.update_all(from(v in Volume, where: v.id == ^id), set: [key: key])
      end

      # The same head a CI job allocated now starts from.
      {:ok, next_job} =
        CacheVolumes.allocate_for_job(%{job | workflow_job_id: 999_001}, identity(), %{attrs("next") | key: "recent"})

      assert [%{volume_id: ^recent} = cache, %{volume_id: ^older}] = CacheVolumes.sandbox_caches(account.id, "Org/Repo")
      assert cache.base_generation == next_job.base_generation
      assert cache.base_generation > 0
      assert cache.image_digest == next_job.image_digest
      assert cache.content_digest == next_job.content_digest
      assert cache.scope == next_job.scope
      # Nothing is allocated for the sandbox.
      refute Repo.exists?(from(u in Usage, where: u.volume_id == ^recent and like(u.pod_name, "sandbox-%")))
    end

    test "ranks volumes whose paths a session binds into its checkout first, then into its home", %{
      account: account,
      job: job
    } do
      # Ordered oldest to newest; each newer volume binds less of what a session uses.
      checkout = saved_linux_volume(job, "deps", 4, ["server/deps", "/opt/mise"])
      home = saved_linux_volume(job, "mix", 3, ["~/.cache/mix"])
      unknown = saved_linux_volume(job, "legacy", 2)
      runner_only = saved_linux_volume(job, "toolchain", 1, ["/opt/hostedtoolcache"])

      assert Repo.get!(Volume, checkout).paths == ["server/deps", "/opt/mise"]
      assert Repo.get!(Volume, runner_only).paths == ["/opt/hostedtoolcache"]

      # The volume with only the runner's own paths is not listed at all.
      assert [%{volume_id: ^checkout}, %{volume_id: ^home}, %{volume_id: ^unknown}] =
               CacheVolumes.sandbox_caches(account.id, "Org/Repo")
    end

    test "leaves paths unknown when a host reports more than it may", %{job: job} do
      too_many = saved_linux_volume(job, "many", 1, Enum.map(1..17, &"dir#{&1}"))
      too_long = saved_linux_volume(job, "long", 1, [String.duplicate("a", 257)])
      not_strings = saved_linux_volume(job, "odd", 1, [1])

      for id <- [too_many, too_long, not_strings], do: assert(is_nil(Repo.get!(Volume, id).paths))
    end

    test "offers nothing without a saved head the repository can use", %{account: account, job: job} do
      # A fork's pull request reads the volume but never saves it.
      {:ok, fork} =
        CacheVolumes.allocate_for_job(job, %{identity() | trusted: false, same_repository: false}, attrs("fork"))

      complete(job)
      publish_report("node", fork.id)
      assert CacheVolumes.sandbox_caches(account.id, "Org/Repo") == []

      # A macOS volume, and one idle past retention that the next sweep clears.
      mac = saved_linux_volume(job, "mac", 1)
      Repo.update_all(from(v in Volume, where: v.id == ^mac), set: [platform: "macos"])
      saved_linux_volume(job, "idle", 8 * 24)
      assert CacheVolumes.sandbox_caches(account.id, "Org/Repo") == []

      # A repository the installation cannot read gets nothing, even with a head.
      saved_linux_volume(job, "fresh", 1)
      assert [%{}] = CacheVolumes.sandbox_caches(account.id, "Org/Repo")
      stub(GitHubClient, :get_repository, fn _, _ -> {:error, "Not Found"} end)
      assert CacheVolumes.sandbox_caches(account.id, "Org/Repo") == []
    end
  end

  describe "allocate_image_build/1" do
    test "gives every build of an account the same BuildKit volume, only while it builds", %{account: account} do
      first = building_image(account)
      second = building_image(account)

      assert {:ok, one} = CacheVolumes.allocate_image_build(build_params(first))
      assert {:ok, two} = CacheVolumes.allocate_image_build(build_params(second))
      assert one.can_publish and two.can_publish
      assert one.uid == 0
      assert Repo.get!(Usage, one.id).volume_id == Repo.get!(Usage, two.id).volume_id
      assert %Volume{key: "buildkit", repository_id: nil} = volume(account)

      # Another account's build gets its own.
      other = building_image(AccountsFixtures.account_fixture())
      assert {:ok, three} = CacheVolumes.allocate_image_build(build_params(other))
      refute Repo.get!(Usage, three.id).volume_id == Repo.get!(Usage, one.id).volume_id

      pushed = building_image(account)
      Repo.update!(Ecto.Changeset.change(pushed, source: "images.tuist.dev/x@sha256:#{String.duplicate("a", 64)}"))
      assert {:error, :unavailable} = CacheVolumes.allocate_image_build(build_params(pushed))

      assert {:error, :unavailable} =
               CacheVolumes.allocate_image_build(%{build_params(first) | "pod_name" => "image-#{first.build_id}-abcde"})

      assert {:error, :unavailable} = CacheVolumes.allocate_image_build(%{build_params(first) | "uid" => 1000})

      assert {:error, :unavailable} =
               CacheVolumes.allocate_image_build(build_params(%{first | build_id: Ecto.UUID.generate()}))
    end

    test "jobs cannot request the BuildKit key", %{job: job} do
      assert {:error, :unavailable} =
               CacheVolumes.allocate(%{
                 "pod_name" => "pod",
                 "pod_uid" => "pod",
                 "node_name" => "node",
                 "key" => "buildkit",
                 "architecture" => "amd64",
                 "uid" => 1001,
                 "workflow_job_id" => job.workflow_job_id
               })
    end

    test "publishes once the build pushed its image, whatever its conversion does", %{account: account} do
      image = building_image(account)
      {:ok, use} = CacheVolumes.allocate_image_build(build_params(image))
      digests = %{"image_digest" => String.duplicate("1", 40), "content_digest" => String.duplicate("2", 64)}

      assert {:ok, %{action: "wait"}} = CacheVolumes.report("node", use.id, report())
      assert {:error, :conflict} = CacheVolumes.image("node", use.id, Map.put(digests, "operation", "publish"))

      Repo.update!(
        Ecto.Changeset.change(image,
          source: "images.tuist.dev/x@sha256:#{String.duplicate("a", 64)}",
          state: "failed",
          build_error: "conversion_failed"
        )
      )

      assert {:ok, %{action: "seal"}} = CacheVolumes.report("node", use.id, report())
      assert {:ok, %{action: "keep"}} = publish_report("node", use.id)
      assert volume(account).head_id == use.id

      {:ok, warm} = CacheVolumes.allocate_image_build(build_params(building_image(account)))
      assert warm.base_generation == 1
    end

    test "discards the state of a failed or retried build", %{account: account} do
      failed = building_image(account)
      {:ok, failed_use} = CacheVolumes.allocate_image_build(build_params(failed))
      Repo.update!(Ecto.Changeset.change(failed, state: "failed", build_error: "build_failed"))
      assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", failed_use.id, report())

      retried = building_image(account)
      {:ok, retried_use} = CacheVolumes.allocate_image_build(build_params(retried))
      Repo.update!(Ecto.Changeset.change(retried, build_id: Ecto.UUID.generate()))
      assert {:ok, %{action: "delete"}} = CacheVolumes.report("node", retried_use.id, report())
      assert is_nil(volume(account).head_id)
    end
  end
end
