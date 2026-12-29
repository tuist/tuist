defmodule Tuist.Images.BuildsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.Images.Build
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
    # The template name feeds the conversion's bytes: a candidate rebuilding an
    # image must use the image's name so an unchanged digest keeps its template.
    args_of = fn manifest -> hd(manifest["spec"]["template"]["spec"]["containers"])["args"] end
    assert "image-#{image.id}" in args_of.(manifest)
    candidate = %{image | id: UUIDv7.generate(), replaces_id: image.id}
    assert "image-#{image.id}" in args_of.(Builds.manifest(candidate, @builder))
    refute "image-#{candidate.id}" in args_of.(Builds.manifest(candidate, @builder))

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

  describe "an image built from a Dockerfile" do
    @source_builder "docker.io/moby/buildkit:v0.35.2@sha256:#{String.duplicate("e", 64)}"
    @dockerfile "FROM docker.io/library/ubuntu:24.04\nRUN apt-get update && apt-get install -y git\n"

    setup do
      key = X509.PrivateKey.new_ec(:secp256r1)
      cert = X509.Certificate.self_signed(key, "/CN=tuist-account-image-registry")
      stub(Environment, :account_image_registry_host, fn -> "images.example.com" end)
      stub(Environment, :account_image_registry_signing_key, fn -> X509.PrivateKey.to_pem(key) end)
      stub(Environment, :account_image_registry_signing_cert, fn -> X509.Certificate.to_pem(cert) end)
      stub(Environment, :account_image_source_builder, fn -> @source_builder end)
      %{jwk: cert |> X509.Certificate.public_key() |> JOSE.JWK.from_key()}
    end

    defp finished_pod(message) do
      job = %{
        "metadata" => %{"uid" => "job-uid"},
        "status" => %{"conditions" => [%{"type" => "Complete", "status" => "True"}]}
      }

      pod = %{
        "metadata" => %{"ownerReferences" => [%{"uid" => "job-uid"}]},
        "status" => %{
          "containerStatuses" => [
            %{"name" => "builder", "state" => %{"terminated" => %{"exitCode" => 0, "message" => message}}}
          ]
        }
      }

      {job, pod}
    end

    defp access(jwk, token) do
      {true, %JOSE.JWT{fields: %{"access" => access}}, _} = JOSE.JWT.verify_strict(jwk, ["ES256"], token)
      access
    end

    test "keeps its account's BuildKit state in the runner fleet's cache volume", %{account: account} do
      stub(Environment, :account_image_build_cache_url, fn -> "http://agent.runners.svc.cluster.local:8090" end)
      stub(Environment, :account_image_build_cache_root, fn -> "/var/lib/tuist-runner-cache" end)
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      {:ok, image} = Builds.request(account, image.id)

      pod_spec = Builds.source_manifest(image, @source_builder)["spec"]["template"]["spec"]
      [container] = pod_spec["containers"]
      script = List.last(container["command"])
      assert script =~ "$TUIST_CACHE_VOLUME_URL/image-build"
      assert script =~ "volume.json"

      # Only the Pod's own directory crosses into the VM, under its UID.
      assert %{"hostPath" => %{"path" => "/var/lib/tuist-runner-cache/pods", "type" => "Directory"}} =
               Enum.find(pod_spec["volumes"], &(&1["name"] == "cache-volumes"))

      assert %{"mountPath" => "/cache", "subPathExpr" => "$(POD_UID)"} =
               Enum.find(container["volumeMounts"], &(&1["name"] == "cache-volumes"))

      assert %{"valueFrom" => %{"fieldRef" => %{"fieldPath" => "metadata.uid"}}} =
               Enum.find(container["env"], &(&1["name"] == "POD_UID"))
    end

    test "is refused without a pinned BuildKit, then pushes to its own repository and converts that digest", %{
      account: account,
      jwk: jwk
    } do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      assert %{source: nil, dockerfile: @dockerfile} = image
      repository = "accounts/#{account.id}/#{image.id}"

      stub(Environment, :account_image_source_builder, fn -> "docker.io/moby/buildkit:latest" end)
      assert {:error, :builds_disabled} = Builds.request(account, image.id)
      stub(Environment, :account_image_source_builder, fn -> @source_builder end)

      {:ok, image} = Builds.request(account, image.id)
      args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
      test_pid = self()

      stub(Client, :get, fn path, _ ->
        send(test_pid, {:get, path})
        {:error, :not_found}
      end)

      stub(Client, :apply, fn manifest ->
        send(test_pid, {:applied, manifest})
        {:ok, manifest}
      end)

      assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
      assert_received {:get, path}
      assert path == Builds.source_job_path(image.build_id)

      assert_received {:applied,
                       %{"kind" => "Secret", "metadata" => %{"namespace" => "tuist-image-sourcebuilds"}} = secret}

      assert_received {:applied, %{"kind" => "Job", "metadata" => %{"namespace" => "tuist-image-sourcebuilds"}} = job}
      assert Repo.get!(Image, image.id).state == "building"

      # The build holds a push token for its own repository and nothing else.
      assert Base.decode64!(secret["data"]["Dockerfile"]) == @dockerfile

      %{"auths" => %{"images.example.com" => %{"auth" => auth}}} =
        JSON.decode!(Base.decode64!(secret["data"]["config.json"]))

      ["token", push_token] = auth |> Base.decode64!() |> String.split(":", parts: 2)
      assert access(jwk, push_token) == [%{"type" => "repository", "name" => repository, "actions" => ["pull", "push"]}]

      pod_spec = job["spec"]["template"]["spec"]
      assert pod_spec["runtimeClassName"] == "kata-qemu"
      assert pod_spec["automountServiceAccountToken"] == false
      [container] = pod_spec["containers"]
      assert container["image"] == @source_builder
      assert container["securityContext"] == %{"privileged" => true}
      assert Enum.join(container["command"], " ") =~ "name=images.example.com/#{repository},push=true"
      # Without the fleet's cache agent, BuildKit starts empty.
      refute Enum.join(container["command"], " ") =~ "image-build"
      refute Enum.any?(pod_spec["volumes"], &Map.has_key?(&1, "hostPath"))

      # A message that is not a digest, such as one a RUN step forged, is not a source.
      {job, pod} = finished_pod("images.example.com/elsewhere@sha256:#{String.duplicate("1", 64)}")
      stub(Client, :get, fn _, _ -> {:ok, job} end)
      stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)
      assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
      assert %{state: "building", source: nil} = Repo.get!(Image, image.id)

      digest = "sha256:#{String.duplicate("f", 64)}"
      {job, pod} = finished_pod(digest <> "\n")
      stub(Client, :get, fn _, _ -> {:ok, job} end)
      stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)

      stub(Client, :delete, fn path ->
        send(test_pid, {:deleted, path})
        :ok
      end)

      assert {:snooze, 1} = Builds.perform(%Oban.Job{args: args})
      assert %{state: "queued", source: source} = Repo.get!(Image, image.id)
      assert source == "images.example.com/#{repository}@#{digest}"
      assert_received {:deleted, deleted}
      assert deleted =~ Builds.source_job_path(image.build_id)

      # Then the conversion pulls that digest with a pull-only token.
      stub(Storage, :generate_upload_url, fn _, _, _ -> "https://storage.example.test/object?signed=hidden" end)
      stub(Client, :get, fn _, _ -> {:error, :not_found} end)

      stub(Client, :apply, fn manifest ->
        send(test_pid, {:applied, manifest})
        {:ok, manifest}
      end)

      assert {:snooze, 15} = Builds.perform(%Oban.Job{args: args})
      assert_received {:applied, %{"kind" => "Secret", "metadata" => %{"namespace" => "tuist-image-builds"}} = secret}
      assert_received {:applied, %{"kind" => "Job", "metadata" => %{"namespace" => "tuist-image-builds"}} = job}
      pull_token = Base.decode64!(secret["data"]["registry-token"])
      assert access(jwk, pull_token) == [%{"type" => "repository", "name" => repository, "actions" => ["pull"]}]
      [container] = job["spec"]["template"]["spec"]["containers"]
      assert ["-source", ^source | _] = container["args"]

      assert Enum.take(container["args"], -4) == [
               "-registry-host",
               "images.example.com",
               "-registry-token-file",
               "/upload/registry-token"
             ]
    end

    test "a failed build says so and leaves no source", %{account: account} do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      {:ok, image} = Builds.request(account, image.id)
      args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
      {job, pod} = finished_pod("")
      job = put_in(job, ["status", "conditions"], [%{"type" => "Failed", "status" => "True"}])

      pod =
        put_in(pod, ["status", "containerStatuses"], [
          %{"name" => "builder", "state" => %{"terminated" => %{"exitCode" => 1}}}
        ])

      stub(Client, :get, fn _, _ -> {:ok, job} end)
      stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)
      stub(Client, :delete, fn _ -> :ok end)
      # PostgreSQL rejects NUL bytes and invalid UTF-8, which a RUN step can print.
      stub(Client, :pod_log, fn _, _, "builder", _, _ -> {:ok, "#6 RUN npm i\n\0#6 ERROR: \xFFnpm: not found\n"} end)

      Repo.update_all(from(i in Image, where: i.id == ^image.id), set: [state: "building"])
      Repo.update_all(from(b in Build, where: b.build_id == ^image.build_id), set: [state: "building"])
      assert "building" = Builds.phase(Repo.get!(Image, image.id))
      [running] = Builds.list(image)
      assert Builds.log(running) == "#6 RUN npm i\n#6 ERROR: npm: not found\n"
      assert :ok = Builds.perform(%Oban.Job{args: args})

      assert %{state: "failed", build_error: "image_build_failed", source: nil} = failed = Repo.get!(Image, image.id)
      assert Builds.phase(failed) == nil

      # The Job is gone once the build ends, so the output comes from the build.
      stub(Client, :pod_log, fn _, _, _, _, _ -> {:error, :not_found} end)

      assert [
               %Build{
                 kind: "build",
                 state: "failed",
                 dockerfile: @dockerfile,
                 build_error: "image_build_failed",
                 build_message: "The Dockerfile build failed.",
                 log: "#6 RUN npm i\n#6 ERROR: npm: not found\n",
                 finished_at: %DateTime{}
               } = ended
             ] = Builds.list(failed)

      assert Builds.log(ended) == ended.log
    end

    test "keeps each build's output and an image's 20 latest builds", %{account: account} do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      {:ok, first} = Builds.request(account, image.id)
      Repo.update_all(from(b in Build, where: b.build_id == ^first.build_id), set: [log: "first output"])

      # Each retry of a failed first build is a build of its own.
      for n <- 1..20 do
        Repo.update_all(from(i in Image, where: i.id == ^image.id),
          set: [state: "failed", build_requested_at: DateTime.add(DateTime.utc_now(:second), n, :second)]
        )

        Repo.update_all(from(b in Build, where: b.image_id == ^image.id), set: [state: "failed"])
        {:ok, _} = Images.update_source(account, image.id, %{dockerfile: @dockerfile <> "RUN echo #{n}\n"}, account)
        :ok
      end

      builds = Builds.list(image)
      assert length(builds) == 20
      refute Enum.any?(builds, &(&1.build_id == first.build_id))
      assert hd(builds).dockerfile =~ "RUN echo 20"
      assert {:error, :not_found} = Builds.get(image, first.build_id)
      assert {:ok, %Build{}} = Builds.get(image, hd(builds).build_id)
    end

    test "a successful build keeps the end of a long log and converts next", %{account: account} do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      {:ok, image} = Builds.request(account, image.id)
      args = %{"image_id" => image.id, "build_id" => image.build_id, "builder" => @builder}
      {job, pod} = finished_pod("sha256:" <> String.duplicate("a", 64))
      log = Enum.map_join(1..40_000, &"step #{&1}\n")

      stub(Client, :get, fn _, _ -> {:ok, job} end)
      stub(Client, :list_pods, fn _, _ -> {:ok, [pod]} end)
      stub(Client, :delete, fn _ -> :ok end)
      stub(Client, :pod_log, fn _, _, _, _, _ -> {:ok, log} end)

      Repo.update_all(from(i in Image, where: i.id == ^image.id), set: [state: "building"])
      Builds.perform(%Oban.Job{args: args})

      converting = Repo.get!(Image, image.id)
      assert %{state: "queued"} = converting
      assert Builds.phase(converting) == "converting"
      assert [%Build{state: "converting", source: "images.example.com/" <> _, log: kept}] = Builds.list(converting)
      assert "[earlier output trimmed]\nstep " <> _ = kept
      assert String.ends_with?(kept, "step 40000\n")
      assert byte_size(kept) <= 256 * 1024 + byte_size("[earlier output trimmed]\n")
      assert byte_size(kept) > 250 * 1024
    end

    test "an update without a source or Dockerfile builds the same Dockerfile again", %{account: account} do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})

      image =
        image
        |> Ecto.Changeset.change(
          state: "converted",
          source: "images.example.com/accounts/#{account.id}/#{image.id}@sha256:#{String.duplicate("f", 64)}"
        )
        |> Repo.update!()

      assert {:ok, _} = Images.update_source(account, image.id, %{}, account)
      assert %{dockerfile: @dockerfile, source: nil, state: "queued"} = Images.pending_update(image)
    end

    test "an image that never converted takes a new Dockerfile in place, also after a failed first build", %{
      account: account
    } do
      {:ok, image} = Images.register(account, %{name: "tools", dockerfile: @dockerfile})
      edited = @dockerfile <> "RUN apt-get install -y curl\n"

      assert {:ok, %{state: "queued", dockerfile: ^edited}} =
               Images.update_source(account, image.id, %{dockerfile: edited}, account)

      assert Images.pending_update(Repo.get!(Image, image.id)) == nil

      Repo.update_all(from(i in Image, where: i.id == ^image.id),
        set: [state: "failed", build_error: "image_build_failed", build_message: "The Dockerfile build failed."]
      )

      fixed = @dockerfile <> "RUN apt-get install -y wget\n"

      assert {:ok, %{state: "queued", dockerfile: ^fixed, build_error: nil, build_message: nil}} =
               Images.update_source(account, image.id, %{dockerfile: fixed}, account)

      assert [_] = Enum.filter(Images.list(account), &(&1.name == "tools"))
    end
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
    user = AccountsFixtures.user_fixture()
    assert {:error, %Ecto.Changeset{}} = Images.update_source(account, image.id, %{source: @source}, user)
    assert {:ok, _} = Images.update_source(account, image.id, %{source: new_source}, user)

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

    # The update's build stays in the image's history after its candidate is gone.
    assert [%Build{kind: "update", state: "converted", source: ^new_source}, %Build{kind: "build"}] =
             Builds.list(updated)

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

    # A range that ends before today leaves today's jobs and sandboxes out.
    yesterday = Date.add(Date.utc_today(), -1)

    assert updated
           |> Images.usage_between(Date.add(yesterday, -6), yesterday)
           |> Enum.map(&(&1.jobs + &1.sandboxes))
           |> Enum.sum() == 0
  end
end
