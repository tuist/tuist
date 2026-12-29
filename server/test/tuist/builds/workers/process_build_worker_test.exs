defmodule Tuist.Builds.Workers.ProcessBuildWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.Builds
  alias Tuist.Builds.Build
  alias Tuist.Builds.Workers.ProcessBuildWorker
  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Processor.BuildProcessor
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  setup :verify_on_exit!

  @storage_key "tuist/builds/test-archive.zip"

  setup do
    %{account: account} =
      TuistTestSupport.Fixtures.AccountsFixtures.user_fixture(preload: [:account])

    project = ProjectsFixtures.project_fixture()

    {:ok, build} =
      RunsFixtures.build_fixture(
        project_id: project.id,
        user_id: account.id,
        status: "processing",
        tuist_version: "4.200.0-canary.2",
        duration: 0
      )

    %{account: account, project: project, build: build}
  end

  defp job_args(build_id, account_id, project_id) do
    %{
      "build_id" => build_id,
      "storage_key" => @storage_key,
      "account_id" => account_id,
      "project_id" => project_id,
      "xcode_cache_upload_enabled" => true
    }
  end

  defp oban_job(args, attempt \\ 1, max_attempts \\ 3) do
    %Oban.Job{args: args, attempt: attempt, max_attempts: max_attempts}
  end

  defp parsed_data do
    %{
      "duration" => 1200,
      "status" => "success",
      "targets" => [%{"name" => "App", "duration" => 800, "status" => "success"}],
      "issues" => [],
      "files" => [],
      "cacheable_tasks" => [],
      "cas_outputs" => [],
      "build_steps" => [
        %{
          "event_id" => 1,
          "title" => "Compile App.swift",
          "start_ms" => 100.0,
          "duration_ms" => 200.0,
          "target" => "App",
          "project" => "Workspace",
          "category" => "swiftCompilation",
          "status" => "success"
        }
      ],
      "machine_metrics" => []
    }
  end

  defp parsed_data_with_machine_metrics do
    Map.put(parsed_data(), "machine_metrics", [
      %{
        "timestamp" => 1_710_000_000,
        "offset_ms" => 0,
        "cpu_usage_percent" => 75.5,
        "memory_used_bytes" => 8_000_000_000,
        "memory_total_bytes" => 16_000_000_000,
        "network_bytes_in" => 1_000_000,
        "network_bytes_out" => 500_000,
        "disk_bytes_read" => 2_000_000,
        "disk_bytes_written" => 1_500_000
      },
      %{
        "timestamp" => 1_710_000_005,
        "offset_ms" => 5000,
        "cpu_usage_percent" => 82.3,
        "memory_used_bytes" => 8_500_000_000,
        "memory_total_bytes" => 16_000_000_000,
        "network_bytes_in" => 1_200_000,
        "network_bytes_out" => 600_000,
        "disk_bytes_read" => 2_500_000,
        "disk_bytes_written" => 1_800_000
      }
    ])
  end

  describe "perform/1 happy path" do
    test "downloads, parses and writes the build run", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn @storage_key, path, download_account ->
        assert download_account.id == project.account_id
        assert String.ends_with?(path, ".zip")
        {:ok, :done}
      end)

      expect(BuildProcessor, :process_build, fn path, true, consume ->
        assert String.ends_with?(path, ".zip")
        consume.(parsed_data())
      end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.id == build.id
        assert attrs.project_id == project.id
        assert attrs.duration == 1200
        assert attrs.status == "success"

        assert [%{event_id: 1, title: "Compile App.swift", start_ms: 100.0, duration_ms: 200.0}] =
                 Enum.to_list(attrs.build_steps)

        assert attrs.machine_metrics == []
        {:ok, %{id: build.id}}
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "expanded stored metadata survives processor replacement and validation", %{account: account, project: project} do
      values = Map.new(1..64, &{"future.#{&1}", "value #{&1}"})

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: account.id,
          status: "processing",
          custom_values: values
        )

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      expect(BuildProcessor, :process_build, fn _path, true, consume -> consume.(parsed_data()) end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.custom_values == values
        assert Build.create_changeset(attrs).valid?
        {:ok, %{id: build.id}}
      end)

      assert :ok == ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "atomizes known machine metric fields without creating atoms for unknown keys", %{
      account: account,
      project: project,
      build: build
    } do
      # Built at runtime so the compiler does not create the atom.
      unknown_key = "client_field_#{System.unique_integer([:positive])}"

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _path, true, consume ->
        parsed_data_with_machine_metrics()
        |> update_in(["machine_metrics"], fn samples -> Enum.map(samples, &Map.put(&1, unknown_key, 1)) end)
        |> consume.()
      end)

      expect(Builds, :create_build, fn attrs ->
        assert length(attrs.machine_metrics) == 2

        [first, second] = attrs.machine_metrics
        assert_raise ArgumentError, fn -> String.to_existing_atom(unknown_key) end

        assert Enum.sort(Map.keys(first)) ==
                 Enum.sort(
                   ~w(timestamp offset_ms cpu_usage_percent memory_used_bytes memory_total_bytes network_bytes_in network_bytes_out disk_bytes_read disk_bytes_written)a
                 )

        assert first.timestamp == 1_710_000_000
        assert first.offset_ms == 0
        assert first.cpu_usage_percent == 75.5
        assert first.memory_used_bytes == 8_000_000_000
        assert first.memory_total_bytes == 16_000_000_000
        assert first.network_bytes_in == 1_000_000
        assert first.network_bytes_out == 500_000
        assert first.disk_bytes_read == 2_000_000
        assert first.disk_bytes_written == 1_500_000

        assert second.timestamp == 1_710_000_005
        assert second.offset_ms == 5000
        assert second.cpu_usage_percent == 82.3
        {:ok, %{id: build.id}}
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end
  end

  describe "perform/1 failure handling" do
    test "does not mark build as failed on non-final download error", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :closed} end)
      reject(&Builds.create_build/1)

      assert {:error, :closed} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 1, 3))
    end

    test "marks build as failed when download fails on final attempt", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :not_found} end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.status == "failed_processing"
        {:ok, %{id: build.id}}
      end)

      assert {:error, :not_found} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 3, 3))
    end

    test "marks build as failed when parse errors on final attempt", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _path, _, _consume ->
        {:error, "NIF not loaded"}
      end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.status == "failed_processing"
        {:ok, %{id: build.id}}
      end)

      assert {:error, "NIF not loaded"} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 3, 3))
    end

    test "snoozes while the uploaded archive is not visible yet", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :object_not_found} end)
      reject(&Builds.create_build/1)

      assert {:snooze, 15} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 1, 5))
    end

    test "fails once the archive is still missing after the snoozes", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :object_not_found} end)
      reject(&Builds.create_build/1)

      job = %{oban_job(job_args(build.id, account.id, project.id)) | meta: %{"snoozed" => 2}}

      assert {:error, :object_not_found} = ProcessBuildWorker.perform(job)
    end

    test "discards the job when the project is not found", %{
      account: account,
      build: build
    } do
      reject(&Builds.create_build/1)
      reject(&Tuist.Storage.download_to_file/3)

      assert {:discard, :project_not_found} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, "999999")))
    end

    test "discards the job without retrying when the archive is corrupt", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _path, _, _consume ->
        {:error, :corrupt_archive}
      end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.status == "failed_processing"
        assert attrs.id == build.id
        {:ok, %{id: build.id}}
      end)

      assert {:discard, :corrupt_archive} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 1, 5))
    end
  end

  describe "perform/1 build identity" do
    setup do
      stub(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      stub(BuildProcessor, :process_build, fn _, _, consume -> consume.(%{parsed_data() | "targets" => []}) end)
      :ok
    end

    test "discards a job whose build id another project reported first", %{account: account, build: build} do
      other_project = ProjectsFixtures.project_fixture()

      assert {:discard, :id_conflict} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, other_project.id)))

      assert {:error, :not_found} = Builds.get_build(build.id, project_id: other_project.id)
    end

    test "keeps the time the build was reported when its placeholder isn't readable yet", %{
      account: account,
      project: project
    } do
      build_id = UUIDv7.generate()
      reported_at = ~N[2026-12-01 10:00:00.123456]
      metadata = %{"inserted_at" => NaiveDateTime.to_iso8601(reported_at)}
      job = %{oban_job(job_args(build_id, account.id, project.id)) | meta: %{"build_metadata" => metadata}}

      ProcessBuildWorker.perform(job)

      assert {:ok, %{status: "success", inserted_at: ^reported_at}} = Builds.get_build(build_id, project_id: project.id)
    end
  end

  describe "perform/1 VCS comment" do
    test "enqueues VCS comment after successful processing when vcs_comment_params present", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      expect(BuildProcessor, :process_build, fn _, _, consume -> consume.(parsed_data()) end)
      expect(Builds, :create_build, fn _attrs -> {:ok, %{id: build.id}} end)

      vcs_params = %{
        "git_commit_sha" => "abc123",
        "git_ref" => "refs/pull/1/merge",
        "git_remote_url_origin" => "https://github.com/tuist/tuist",
        "project_id" => project.id
      }

      expect(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn params ->
        assert params["git_commit_sha"] == "abc123"
        assert params["git_ref"] == "refs/pull/1/merge"
        assert params["project_id"] == project.id
        {:ok, %{}}
      end)

      job = %{oban_job(job_args(build.id, account.id, project.id)) | meta: %{"vcs_comment_params" => vcs_params}}

      assert ProcessBuildWorker.perform(job)
    end

    test "does not enqueue VCS comment when vcs_comment_params not present", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      expect(BuildProcessor, :process_build, fn _, _, consume -> consume.(parsed_data()) end)
      expect(Builds, :create_build, fn _attrs -> {:ok, %{id: build.id}} end)
      reject(&Tuist.VCS.enqueue_vcs_pull_request_comment/1)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "does not enqueue VCS comment on failed processing", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, _consume ->
        {:error, "boom"}
      end)

      expect(Builds, :create_build, fn _attrs -> {:ok, %{id: build.id}} end)
      reject(&Tuist.VCS.enqueue_vcs_pull_request_comment/1)

      assert {:error, _} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 3, 3))
    end
  end

  describe "perform/1 mark_failed_build_processing" do
    test "preserves existing build fields when marking as failed", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :timeout} end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.status == "failed_processing"
        assert attrs.duration == 0
        assert attrs.id == build.id
        assert attrs.account_id == account.id
        assert attrs.xcode_version == build.xcode_version
        assert attrs.macos_version == build.macos_version
        assert attrs.is_ci == build.is_ci
        {:ok, %{id: build.id}}
      end)

      assert {:error, :timeout} =
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id), 3, 3))
    end

    test "uses build metadata when no existing build found", %{
      account: account,
      project: project
    } do
      non_existent_build_id = Ecto.UUID.generate()

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :not_found} end)

      build_metadata = %{
        "xcode_version" => "16.0",
        "macos_version" => "15.0",
        "tuist_version" => "4.200.0-canary.2",
        "is_ci" => true,
        "scheme" => "App",
        "git_branch" => "main",
        "git_commit_sha" => "abc123",
        "actor_account_id" => account.id,
        "claimed_actor_id" => "developer-123",
        "submission_auth" => "token"
      }

      expect(Builds, :get_build, fn ^non_existent_build_id, _opts -> {:error, :not_found} end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.status == "failed_processing"
        assert attrs.duration == 0
        assert attrs.id == non_existent_build_id
        assert attrs.xcode_version == "16.0"
        assert attrs.macos_version == "15.0"
        assert attrs.tuist_version == "4.200.0-canary.2"
        assert attrs.is_ci == true
        assert attrs.scheme == "App"
        assert attrs.git_branch == "main"
        assert attrs.git_commit_sha == "abc123"
        assert attrs.actor_account_id == account.id
        assert attrs.claimed_actor_id == "developer-123"
        assert attrs.submission_auth == "token"
        {:ok, %{id: non_existent_build_id}}
      end)

      job = %{
        oban_job(job_args(non_existent_build_id, account.id, project.id), 3, 3)
        | meta: %{"build_metadata" => build_metadata}
      }

      assert {:error, _} = ProcessBuildWorker.perform(job)
    end
  end

  describe "perform/1 replace_build_run" do
    test "preserves original build fields when merging with parsed data", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      expect(BuildProcessor, :process_build, fn _, _, consume -> consume.(parsed_data()) end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.id == build.id
        assert attrs.project_id == project.id
        assert attrs.account_id == account.id
        assert attrs.is_ci == false
        assert attrs.duration == 1200
        assert attrs.status == "success"
        {:ok, %{id: build.id}}
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "preserves actor fields but strips a loaded actor association", %{
      account: account,
      project: project,
      build: build
    } do
      attributed_build = %{
        build
        | inserted_at: NaiveDateTime.utc_now(),
          updated_at: NaiveDateTime.utc_now(),
          actor_account_id: account.id,
          claimed_actor_id: "developer-123",
          submission_auth: "token",
          actor_account: %Tuist.Accounts.Account{id: account.id}
      }

      expect(Builds, :get_build, fn _, _ -> {:ok, attributed_build} end)
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)
      expect(BuildProcessor, :process_build, fn _, _, consume -> consume.(parsed_data()) end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.actor_account_id == account.id
        assert attrs.claimed_actor_id == "developer-123"
        assert attrs.submission_auth == "token"
        refute Map.has_key?(attrs, :actor_account)
        {:ok, %{id: build.id}}
      end)

      assert :ok = ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "does not carry over stale cacheable task counts from existing build", %{
      account: account,
      project: project,
      build: build
    } do
      parsed_data_with_cache =
        Map.put(parsed_data(), "cacheable_tasks", [
          %{
            "type" => "swift",
            "status" => "hit_remote",
            "key" => "cache-key-1",
            "description" => "Compiling Module",
            "read_duration" => 15.0,
            "write_duration" => nil,
            "cas_output_node_ids" => []
          },
          %{
            "type" => "swift",
            "status" => "hit_local",
            "key" => "cache-key-2",
            "description" => "Compiling OtherModule",
            "read_duration" => 10.0,
            "write_duration" => nil,
            "cas_output_node_ids" => []
          },
          %{
            "type" => "clang",
            "status" => "miss",
            "key" => "cache-key-3",
            "description" => "Compiling CModule",
            "read_duration" => nil,
            "write_duration" => 20.0,
            "cas_output_node_ids" => []
          }
        ])

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(parsed_data_with_cache)
      end)

      expect(Builds, :create_build, fn attrs ->
        refute Map.has_key?(attrs, :cacheable_tasks_count)
        refute Map.has_key?(attrs, :cacheable_task_local_hits_count)
        refute Map.has_key?(attrs, :cacheable_task_remote_hits_count)
        assert length(attrs.cacheable_tasks) == 3
        {:ok, %{id: build.id}}
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end

    test "handles missing machine_metrics in parsed data gracefully", %{
      account: account,
      project: project,
      build: build
    } do
      data_without_metrics = Map.delete(parsed_data(), "machine_metrics")

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(data_without_metrics)
      end)

      expect(Builds, :create_build, fn attrs ->
        assert attrs.machine_metrics == []
        {:ok, %{id: build.id}}
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))
    end
  end

  describe "perform/1 deduplication" do
    test "writes a processed row that supersedes the processing placeholder", %{
      account: account,
      project: project,
      build: build
    } do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(Map.put(parsed_data(), "targets", []))
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))

      Build.Buffer.flush()

      rows =
        ClickHouseRepo.all(
          from(b in Build,
            where: b.project_id == ^project.id and b.id == ^build.id,
            order_by: [asc: b.updated_at]
          )
        )

      assert [placeholder, processed] = rows
      assert placeholder.status == "processing"
      assert processed.status == "success"

      # Both rows describe the same build at the same point in time, so
      # inserted_at cannot order them. Only a version that advances per write
      # lets the merge and the read path pick the processed row.
      assert placeholder.inserted_at == processed.inserted_at
      assert NaiveDateTime.after?(processed.updated_at, placeholder.updated_at)

      IngestRepo.query!("OPTIMIZE TABLE build_runs FINAL")

      assert {:ok, merged} = Builds.get_build(build.id, project_id: project.id)
      assert merged.status == "success"
      assert merged.duration == 1200
      assert merged.tuist_version == "4.200.0-canary.2"
    end

    test "supersedes the placeholder even when the processing pod's clock is behind", %{
      account: account,
      project: project,
      build: build
    } do
      {:ok, placeholder} = Builds.get_build(build.id, project_id: project.id)

      # A processor pod whose clock trails the pod that wrote the placeholder.
      # The version has to come from the row being replaced, not from here.
      stub(NaiveDateTime, :utc_now, fn ->
        NaiveDateTime.add(placeholder.updated_at, -1, :hour)
      end)

      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(Map.put(parsed_data(), "targets", []))
      end)

      assert :ok ==
               ProcessBuildWorker.perform(oban_job(job_args(build.id, account.id, project.id)))

      Build.Buffer.flush()

      [_placeholder, processed] =
        ClickHouseRepo.all(
          from(b in Build,
            where: b.project_id == ^project.id and b.id == ^build.id,
            order_by: [asc: b.updated_at]
          )
        )

      assert processed.status == "success"
      assert NaiveDateTime.after?(processed.updated_at, placeholder.updated_at)

      IngestRepo.query!("OPTIMIZE TABLE build_runs FINAL")

      assert {:ok, merged} = Builds.get_build(build.id, project_id: project.id)
      assert merged.status == "success"
      assert merged.duration == 1200
    end
  end

  # The buffers hide a row from ClickHouse for seconds, so the worker can write
  # its result before the placeholder it replaces lands. The placeholders below
  # land afterwards, stamped three seconds later, as a duplicate create request
  # does.
  describe "perform/1 when the placeholder lands after the result" do
    setup do
      %{build_id: UUIDv7.generate(), ahead: NaiveDateTime.add(NaiveDateTime.utc_now(), 3, :second)}
    end

    test "a late download failure cannot replace a parsed result", %{
      account: account,
      project: project,
      build_id: build_id
    } do
      process_successfully(build_id, account, project)
      Build.Buffer.flush()
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :timeout} end)

      assert {:error, :timeout} = ProcessBuildWorker.perform(oban_job(job_args(build_id, account.id, project.id), 3, 3))
      assert %{status: "success", duration: 1200} = merged_build(build_id, project)
    end

    test "the processed row wins", %{account: account, project: project, build_id: build_id, ahead: ahead} do
      process_successfully(build_id, account, project)

      {:ok, _} =
        RunsFixtures.build_fixture(
          id: build_id,
          project_id: project.id,
          user_id: account.id,
          status: "processing",
          duration: 0,
          inserted_at: ahead
        )

      assert %{status: "success", duration: 1200} = merged_build(build_id, project)
    end

    test "the failed processing row wins", %{account: account, project: project, build_id: build_id, ahead: ahead} do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:error, :timeout} end)

      assert {:error, :timeout} =
               ProcessBuildWorker.perform(oban_job(job_args(build_id, account.id, project.id), 3, 3))

      {:ok, _} =
        RunsFixtures.build_fixture(
          id: build_id,
          project_id: project.id,
          user_id: account.id,
          status: "processing",
          duration: 0,
          inserted_at: ahead
        )

      assert %{status: "failed_processing"} = merged_build(build_id, project)
    end

    defp process_successfully(build_id, account, project) do
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(Map.put(parsed_data(), "targets", []))
      end)

      assert :ok = ProcessBuildWorker.perform(oban_job(job_args(build_id, account.id, project.id)))
    end

    defp merged_build(build_id, project) do
      Build.Buffer.flush()
      IngestRepo.query!("OPTIMIZE TABLE build_runs FINAL")
      {:ok, build} = Builds.get_build(build_id, project_id: project.id)
      build
    end
  end

  describe "perform/1 concurrency" do
    test "downloads to a distinct temp path per execution so concurrent jobs for the same build don't clobber each other",
         %{account: account, project: project, build: build} do
      test_pid = self()

      expect(Tuist.Storage, :download_to_file, 2, fn _key, path, _account ->
        send(test_pid, {:download_path, path})
        {:ok, :done}
      end)

      expect(BuildProcessor, :process_build, 2, fn _, _, consume -> consume.(parsed_data()) end)
      expect(Builds, :create_build, 2, fn _attrs -> {:ok, %{id: build.id}} end)

      job = oban_job(job_args(build.id, account.id, project.id))
      ProcessBuildWorker.perform(job)
      ProcessBuildWorker.perform(job)

      assert_receive {:download_path, path1}
      assert_receive {:download_path, path2}

      assert path1 != path2,
             "two jobs for the same build must use distinct download paths so one cannot overwrite/delete the other's archive mid-read"
    end
  end
end
