defmodule Tuist.Images.BuildsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.Images.Builds
  alias Tuist.Images.CleanupBuildWorker
  alias Tuist.Images.Image
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @builder "ghcr.io/tuist/tuist-sandbox-template@sha256:#{String.duplicate("b", 64)}"
  @source "docker.io/library/ubuntu@sha256:#{String.duplicate("a", 64)}"

  setup do
    stub(Environment, :account_image_builder, fn -> @builder end)
    account = AccountsFixtures.user_fixture().account
    {:ok, image} = Images.register(account, %{name: "ubuntu", source: @source})
    %{account: account, image: image}
  end

  test "admission is durable, idempotent, account scoped and disabled without a builder pin", %{
    account: account,
    image: image
  } do
    other = AccountsFixtures.user_fixture().account
    assert {:error, :not_found} = Builds.request(other, image.id)
    stub(Environment, :account_image_builder, fn -> nil end)
    assert {:error, :builds_disabled} = Builds.request(account, image.id)
    stub(Environment, :account_image_builder, fn -> @builder end)
    assert {:ok, queued} = Builds.request(account, image.id)
    assert queued.state == "queued"
    assert {:ok, ^queued} = Builds.request(account, image.id)
    jobs = Repo.all(Oban.Job)
    assert Enum.count(jobs, &(&1.worker == "Tuist.Images.Builds")) == 1
    assert Enum.count(jobs, &(&1.worker == "Tuist.Images.CleanupBuildWorker")) == 1
    {:ok, second} = Images.register(account, %{name: "second", source: @source})
    assert {:error, :build_in_progress} = Builds.request(account, second.id)
    assert {:error, :build_in_progress} = Images.delete(account, image.id)
  end

  test "recovery observes the same completed job and validates its uploaded artifact", %{account: account, image: image} do
    {:ok, image} = Builds.request(account, image.id)
    args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
    stub(Storage, :generate_upload_url, fn _, _, _ -> "https://storage.example.test/object?signed=hidden" end)
    stub(Client, :get, fn _, _ -> {:error, :not_found} end)
    stub(Client, :apply, fn manifest -> {:ok, manifest} end)
    assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
    assert Repo.get!(Image, image.id).state == "building"

    # The run deadline counts from the Pod's start on a node, not the Job's
    # creation, so time waiting for a seat does not eat into it.
    manifest = Builds.manifest(image, @builder)
    refute Map.has_key?(manifest["spec"], "activeDeadlineSeconds")
    assert manifest["spec"]["template"]["spec"]["activeDeadlineSeconds"] == 1200
    # Pinned to the runner fleet so the runners-controller sees a waiting builder.
    assert manifest["spec"]["template"]["spec"]["nodeSelector"]["node.cluster.x-k8s.io/pool"] == "runners-linux"

    result = %{
      "sha256" => String.duplicate("c", 64),
      "bytes" => 1234,
      "rootfs_bytes" => 2_000_000,
      "image_digest" => "sha256:#{String.duplicate("d", 64)}"
    }

    job = %{
      "metadata" => %{"uid" => "job-uid"},
      "status" => %{"conditions" => [%{"type" => "Complete", "status" => "True"}]}
    }

    pod = %{
      "metadata" => %{"ownerReferences" => [%{"uid" => "job-uid"}]},
      "status" => %{
        "containerStatuses" => [
          %{"name" => "builder", "state" => %{"terminated" => %{"exitCode" => 0, "message" => JSON.encode!(result)}}}
        ]
      }
    }

    stub(Client, :get, fn _, _ -> {:ok, job} end)
    stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)
    stub(Storage, :get_object_size, fn _, _ -> {:ok, 1233} end)
    assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
    assert Repo.get!(Image, image.id).state == "building"
    stub(Storage, :get_object_size, fn _, _ -> {:ok, 1234} end)
    stub(Client, :delete, fn _ -> :ok end)
    assert :ok = Builds.perform(%Oban.Job{args: args})
    converted = Repo.get!(Image, image.id)
    assert converted.state == "converted"
    assert converted.artifact["sha256"] == result["sha256"]
    assert converted.artifact["key"] == Builds.object_key(account.id, image.id, image.build_id)
    assert :ok = Builds.perform(%Oban.Job{args: args})

    cleanup = Repo.one!(from j in Oban.Job, where: j.worker == "Tuist.Images.CleanupBuildWorker")

    stub(Storage, :delete_object, fn key, actor ->
      assert key == converted.artifact["key"]
      assert actor.id == account.id
      :ok
    end)

    assert :ok = CleanupBuildWorker.perform(cleanup)
    assert %{state: "expired", artifact: nil} = Repo.get!(Image, image.id)
  end

  test "an agent environment's image keeps its artifact until no environment selects it", %{
    account: account,
    image: image
  } do
    artifact = %{"sha256" => String.duplicate("c", 64), "key" => "account-images/key"}

    image =
      image
      |> Ecto.Changeset.change(state: "converted", build_id: Ecto.UUID.generate(), artifact: artifact)
      |> Repo.update!()

    {:ok, environment} =
      Tuist.Sandboxes.create_agent_environment(account, %{
        anthropic_environment_id: "env_kept",
        environment_key: "key",
        account_image_id: image.id
      })

    cleanup = account |> CleanupBuildWorker.for_build(image) |> Oban.insert!()
    cleanup = Repo.get!(Oban.Job, cleanup.id)
    stub(Client, :delete, fn _ -> :ok end)
    test_pid = self()

    stub(Storage, :delete_object, fn key, _actor ->
      send(test_pid, {:deleted, key})
      :ok
    end)

    assert {:snooze, 86_400} = CleanupBuildWorker.perform(cleanup)
    refute_received {:deleted, _}
    assert %{state: "converted", artifact: ^artifact} = Repo.get!(Image, image.id)

    {:ok, _} = Tuist.Sandboxes.update_agent_environment(environment, %{account_image_id: nil})

    assert :ok = CleanupBuildWorker.perform(cleanup)
    assert_received {:deleted, _}
    assert %{state: "expired", artifact: nil} = Repo.get!(Image, image.id)
  end

  test "deadline bounds retries, sanitizes failure, and releases admission", %{account: account, image: image} do
    {:ok, image} = Builds.request(account, image.id)
    args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
    stub(Client, :get, fn _, _ -> raise "external error with signed credentials" end)
    assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
    image |> Ecto.Changeset.change(build_requested_at: DateTime.add(DateTime.utc_now(:second), -1800)) |> Repo.update!()
    # Half an hour waiting for a seat is still within the build's deadline.
    assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
    image |> Ecto.Changeset.change(build_requested_at: DateTime.add(DateTime.utc_now(:second), -3000)) |> Repo.update!()
    stub(Client, :delete, fn _ -> :ok end)
    assert :ok = Builds.perform(%Oban.Job{args: args})
    assert %{state: "failed", build_error: "build_deadline_exceeded"} = Repo.get!(Image, image.id)
    assert :ok = Images.delete(account, image.id)
  end

  test "a failed build keeps the builder's explanation without URLs, or why its Pod stopped", %{
    account: account,
    image: image
  } do
    job = %{
      "metadata" => %{"uid" => "job-uid"},
      "status" => %{"conditions" => [%{"type" => "Failed", "status" => "True"}]}
    }

    fail_with = fn image, terminated ->
      {:ok, image} = Builds.request(account, image.id)

      pod = %{
        "metadata" => %{"ownerReferences" => [%{"uid" => "job-uid"}]},
        "status" => %{"containerStatuses" => [%{"name" => "builder", "state" => %{"terminated" => terminated}}]}
      }

      stub(Client, :get, fn _, _ -> {:ok, job} end)
      stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)
      stub(Client, :delete, fn _ -> :ok end)
      args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
      assert :ok = Builds.perform(%Oban.Job{args: args})
      Repo.get!(Image, image.id)
    end

    error = ~s(sandbox guest contract: missing /bin/sh; upload to https://storage.example.test/o?signed=hidden failed)
    failed = fail_with.(image, %{"exitCode" => 1, "message" => JSON.encode!(%{"error" => error})})

    assert %{state: "failed", build_error: "conversion_failed"} = failed
    assert failed.build_message == "sandbox guest contract: missing /bin/sh; upload to <url> failed"
    assert Images.serialize(failed).build_message == failed.build_message

    {:ok, second} = Images.register(account, %{name: "second", source: @source})
    oom = fail_with.(second, %{"exitCode" => 137, "reason" => "OOMKilled"})
    assert %{build_error: "conversion_failed", build_message: "The build ran out of its 4 GiB of memory."} = oom
  end

  test "an update builds the new source beside the image and replaces it only once it converts", %{
    account: account,
    image: image
  } do
    stub(Storage, :generate_upload_url, fn _, _, _ -> "https://storage.example.test/object" end)
    stub(Client, :apply, fn manifest -> {:ok, manifest} end)
    stub(Client, :delete, fn _ -> :ok end)

    convert = fn image, sha ->
      args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
      stub(Client, :get, fn _, _ -> {:error, :not_found} end)
      assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})

      result = %{
        "sha256" => sha,
        "bytes" => 10,
        "rootfs_bytes" => 20,
        "image_digest" => "sha256:#{String.duplicate("d", 64)}"
      }

      stub(Client, :get, fn _, _ ->
        {:ok,
         %{"metadata" => %{"uid" => "u"}, "status" => %{"conditions" => [%{"type" => "Complete", "status" => "True"}]}}}
      end)

      stub(Client, :list_pods, fn _, _ ->
        {:ok,
         [
           %{
             "metadata" => %{"ownerReferences" => [%{"uid" => "u"}]},
             "status" => %{
               "containerStatuses" => [
                 %{
                   "name" => "builder",
                   "state" => %{"terminated" => %{"exitCode" => 0, "message" => JSON.encode!(result)}}
                 }
               ]
             }
           }
         ]}
      end)

      stub(Storage, :get_object_size, fn _, _ -> {:ok, 10} end)
      assert :ok = Builds.perform(%Oban.Job{args: args})
    end

    {:ok, queued} = Builds.request(account, image.id)
    convert.(queued, String.duplicate("1", 64))
    old_template = "img-" <> String.duplicate("1", 64)

    {:ok, environment} =
      Tuist.Sandboxes.create_agent_environment(account, %{
        anthropic_environment_id: "env_update",
        environment_key: "key",
        account_image_id: image.id
      })

    assert environment.template == old_template

    new_source = "ghcr.io/acme/ci@sha256:#{String.duplicate("e", 64)}"
    assert {:error, %Ecto.Changeset{}} = Images.update_source(account, image.id, %{source: @source})
    assert {:ok, _} = Images.update_source(account, image.id, %{source: new_source})

    # The image keeps running its source while the update builds, and the
    # candidate is invisible to the account's lookups.
    candidate = Images.pending_update(Repo.get!(Image, image.id))
    assert candidate.state == "queued"
    assert [%{id: id, source: @source}] = Images.list(account)
    assert id == image.id
    assert {:error, :not_found} = Images.get(account, candidate.id)

    convert.(candidate, String.duplicate("2", 64))

    updated = Repo.get!(Image, image.id)
    assert %{state: "converted", source: ^new_source} = updated
    assert updated.build_id == candidate.build_id
    assert is_nil(Repo.get(Image, candidate.id))
    new_template = "img-" <> String.duplicate("2", 64)
    assert Images.sandbox_template(updated) == new_template
    assert Repo.get!(Tuist.Sandboxes.AgentEnvironment, environment.id).template == new_template
    assert [%{source: ^new_source}, %{source: @source}] = Images.versions(updated)

    # Usage counts the jobs and sandboxes of every version, and nothing else.
    for runner_image <- [@source, new_source, "docker.io/library/other@sha256:#{String.duplicate("f", 64)}"] do
      Repo.insert!(%Tuist.Runners.WorkflowJob{
        workflow_job_id: System.unique_integer([:positive]),
        account_id: account.id,
        fleet_name: "tuist-runner-pool-linux-4vcpu-16gb-images",
        status: "completed",
        platform: "linux",
        runner_image: runner_image,
        enqueued_at: DateTime.utc_now()
      })
    end

    for template <- [old_template, new_template, "default"] do
      TuistTestSupport.Fixtures.SandboxesFixtures.sandbox_fixture(account: account, template: template)
    end

    today = updated |> Images.usage() |> List.last()
    assert today == %{date: Date.utc_today(), jobs: 2, sandboxes: 2}
    assert length(Images.usage(updated)) == 14
  end
end
