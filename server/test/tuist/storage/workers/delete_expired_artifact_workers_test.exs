defmodule Tuist.Storage.Workers.DeleteExpiredArtifactWorkersTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import TuistTestSupport.Fixtures.AppBuildsFixtures
  import TuistTestSupport.Fixtures.BillingFixtures
  import TuistTestSupport.Fixtures.CommandEventsFixtures
  import TuistTestSupport.Fixtures.ProjectsFixtures
  import TuistTestSupport.Fixtures.RunsFixtures
  import TuistTestSupport.Fixtures.ShardsFixtures

  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.AppBuild
  alias Tuist.Builds
  alias Tuist.CommandEvents
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Shards
  alias Tuist.Storage
  alias Tuist.Storage.ArtifactRetentionCursor
  alias Tuist.Storage.Workers.DeleteExpiredBuildArchivesWorker
  alias Tuist.Storage.Workers.DeleteExpiredPreviewArtifactsWorker
  alias Tuist.Storage.Workers.DeleteExpiredRunSessionsWorker
  alias Tuist.Storage.Workers.DeleteExpiredShardBundlesWorker
  alias Tuist.Storage.Workers.DeleteExpiredTestAttachmentsWorker
  alias Tuist.Tests

  describe "perform/1" do
    test "a shared icon expires with the last build, even across deletion retries" do
      project = project_fixture()
      preview = preview_fixture(project: project)
      old = app_build_fixture(preview: preview, inserted_at: DateTime.add(DateTime.utc_now(), -40, :day))
      recent = app_build_fixture(preview: preview, type: :apk, inserted_at: DateTime.add(DateTime.utc_now(), -20, :day))
      scope = %{account_handle: project.account.name, project_handle: project.name}
      icon = AppBuilds.icon_storage_key(Map.put(scope, :preview_id, preview.id))
      archive = AppBuilds.storage_key(Map.put(scope, :app_build, old))
      apk = AppBuilds.storage_key(Map.put(scope, :app_build, recent))

      for {days, keys, result} <- [
            {30, [archive], {:error, :timeout}},
            {30, [archive], :ok},
            {10, [apk, icon], :ok},
            {10, [], :ok}
          ] do
        stub(Environment, :artifact_retention_days, fn -> %{app_previews: days} end)

        stub(Storage, :delete_objects, fn actual, _, _ ->
          send(self(), {:deleted, actual})
          result
        end)

        assert ^result =
                 perform_job(DeleteExpiredPreviewArtifactsWorker, %{
                   "account_id" => project.account.id,
                   "self_hosted" => true
                 })

        assert_received {:deleted, actual}
        assert Enum.sort(actual) == Enum.sort(keys)
      end
    end

    test "the preview worker uses an explicit retention window" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)
      stub(Environment, :artifact_retention_days, fn -> %{app_previews: 60} end)

      expired_app_build =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -61, :day)
        )

      retained_app_build =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -59, :day)
        )

      expired_app_build_key =
        AppBuilds.storage_key(%{account_handle: account.name, project_handle: project.name, app_build: expired_app_build})

      expired_icon_key =
        AppBuilds.icon_storage_key(%{
          account_handle: account.name,
          project_handle: project.name,
          preview_id: expired_app_build.preview_id
        })

      retained_app_build_key =
        AppBuilds.storage_key(%{
          account_handle: account.name,
          project_handle: project.name,
          app_build: retained_app_build
        })

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, _opts ->
        assert account_id == account.id
        send(self(), {:deleted, object_keys})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredPreviewArtifactsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20,
                 "retention_days" => 30,
                 "self_hosted" => true
               })

      assert_received {:deleted, object_keys}
      assert expired_app_build_key in object_keys
      assert expired_icon_key in object_keys
      refute retained_app_build_key in object_keys
    end

    test "the preview worker persists progress across scheduled runs" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      expired_app_build =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -61, :day)
        )

      expired_app_build_key =
        AppBuilds.storage_key(%{account_handle: account.name, project_handle: project.name, app_build: expired_app_build})

      expired_app_build_id = expired_app_build.id

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, _opts ->
        assert account_id == account.id
        send(self(), {:deleted, object_keys})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredPreviewArtifactsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, first_keys}
      assert expired_app_build_key in first_keys

      assert %ArtifactRetentionCursor{
               artifact_type: :preview_app_build,
               after_id: ^expired_app_build_id
             } = Repo.get_by(ArtifactRetentionCursor, account_id: account.id, artifact_type: :preview_app_build)

      assert :ok =
               perform_job(DeleteExpiredPreviewArtifactsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, second_keys}
      assert second_keys == []
    end

    test "a full batch reschedules the next page and the cursor advances past the oldest rows" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      older =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -63, :day)
        )

      newer =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -62, :day)
        )

      older_key =
        AppBuilds.storage_key(%{account_handle: account.name, project_handle: project.name, app_build: older})

      newer_key =
        AppBuilds.storage_key(%{account_handle: account.name, project_handle: project.name, app_build: newer})

      stub(Storage, :delete_objects, fn object_keys, _account, _opts ->
        send(self(), {:deleted, object_keys})
        :ok
      end)

      job =
        insert_job(DeleteExpiredPreviewArtifactsWorker, %{
          "account_id" => account.id,
          "batch_size" => 1,
          "retention_days" => 60
        })

      assert {:snooze, 0} = DeleteExpiredPreviewArtifactsWorker.perform(job)

      assert_received {:deleted, first_keys}
      assert older_key in first_keys
      refute newer_key in first_keys

      assert [continuation_job] = all_enqueued(worker: DeleteExpiredPreviewArtifactsWorker)

      assert continuation_job.args == %{
               "account_id" => account.id,
               "batch_size" => 1,
               "after_id" => older.id,
               "after_inserted_at" => DateTime.to_iso8601(Repo.get(AppBuild, older.id).inserted_at),
               "retention_days" => 60
             }

      cursor_inserted_at = Repo.get(AppBuild, older.id).inserted_at

      assert continuation_job.args["after_inserted_at"] == DateTime.to_iso8601(cursor_inserted_at)
      assert {:snooze, 0} = DeleteExpiredPreviewArtifactsWorker.perform(continuation_job)

      assert_received {:deleted, second_keys}
      assert newer_key in second_keys
      refute older_key in second_keys
    end

    test "a stale worker page does not move the persisted cursor backwards" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      older =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -63, :day)
        )

      newer =
        app_build_fixture(
          preview: preview_fixture(project: project),
          inserted_at: DateTime.add(DateTime.utc_now(), -62, :day)
        )

      older_inserted_at = Repo.get(AppBuild, older.id).inserted_at
      newer_inserted_at = Repo.get(AppBuild, newer.id).inserted_at

      %ArtifactRetentionCursor{}
      |> ArtifactRetentionCursor.changeset(%{
        account_id: account.id,
        artifact_type: :preview_app_build,
        after_inserted_at: newer_inserted_at,
        after_id: newer.id
      })
      |> Repo.insert!()

      stub(Storage, :delete_objects, fn object_keys, _account, _opts ->
        send(self(), {:deleted, object_keys})
        :ok
      end)

      job =
        insert_job(DeleteExpiredPreviewArtifactsWorker, %{
          "account_id" => account.id,
          "batch_size" => 1,
          "after_inserted_at" => older_inserted_at |> DateTime.add(-1, :second) |> DateTime.to_iso8601(),
          "after_id" => "00000000-0000-0000-0000-000000000000"
        })

      assert {:snooze, 0} = DeleteExpiredPreviewArtifactsWorker.perform(job)

      assert_received {:deleted, _object_keys}

      assert %ArtifactRetentionCursor{
               after_id: after_id,
               after_inserted_at: after_inserted_at
             } = Repo.get_by(ArtifactRetentionCursor, account_id: account.id, artifact_type: :preview_app_build)

      assert after_id == newer.id
      assert DateTime.compare(after_inserted_at, newer_inserted_at) == :eq
    end

    test "the build archive worker deletes expired build archives according to the account plan" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      {:ok, expired_build} =
        build_fixture(
          project_id: project.id,
          account_id: account.id,
          inserted_at: DateTime.add(DateTime.utc_now(), -31, :day)
        )

      {:ok, _recent_build} =
        build_fixture(
          project_id: project.id,
          account_id: account.id,
          inserted_at: DateTime.add(DateTime.utc_now(), -29, :day)
        )

      expired_build_key = Builds.build_storage_key(account.name, project.name, expired_build.id)

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, _opts ->
        assert account_id == account.id
        send(self(), {:deleted, object_keys})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredBuildArchivesWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, object_keys}
      assert expired_build_key in object_keys
    end

    test "the build archive worker uses persisted progress for ClickHouse rows" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      {:ok, expired_build} =
        build_fixture(
          project_id: project.id,
          inserted_at: DateTime.add(DateTime.utc_now(), -31, :day)
        )

      expired_build_key = Builds.build_storage_key(account.name, project.name, expired_build.id)
      expired_build_id = expired_build.id

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, _opts ->
        assert account_id == account.id
        send(self(), {:deleted, object_keys})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredBuildArchivesWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, first_keys}
      assert expired_build_key in first_keys

      assert %ArtifactRetentionCursor{
               artifact_type: :build_archive,
               after_id: ^expired_build_id
             } = Repo.get_by(ArtifactRetentionCursor, account_id: account.id, artifact_type: :build_archive)

      assert :ok =
               perform_job(DeleteExpiredBuildArchivesWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, second_keys}
      assert second_keys == []
    end

    test "the run session worker deletes every expired run artifact by prefix according to the account plan" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      expired_run =
        command_event_fixture(
          project_id: project.id,
          ran_at: DateTime.add(DateTime.utc_now(), -8, :day)
        )

      recent_run =
        command_event_fixture(
          project_id: project.id,
          ran_at: DateTime.add(DateTime.utc_now(), -6, :day)
        )

      project = %{project | account: account}
      expired_run_artifact_prefix = "#{CommandEvents.get_command_event_artifact_base_path_key(expired_run.id, project)}/"
      recent_run_artifact_prefix = "#{CommandEvents.get_command_event_artifact_base_path_key(recent_run.id, project)}/"

      stub(Storage, :delete_all_objects, fn prefix, %{id: account_id} ->
        assert account_id == account.id
        send(self(), {:deleted, prefix})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredRunSessionsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, ^expired_run_artifact_prefix}
      refute_received {:deleted, ^recent_run_artifact_prefix}
    end

    test "failed run prefix deletion is retried without advancing either cursor" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      runs =
        for days <- [10, 9] do
          command_event_fixture(project_id: project.id, ran_at: DateTime.add(DateTime.utc_now(), -days, :day))
        end

      prefixes = Enum.map(runs, &"#{CommandEvents.get_command_event_artifact_base_path_key(&1.id, project)}/")
      [first_prefix, failed_prefix] = prefixes
      job = insert_job(DeleteExpiredRunSessionsWorker, %{"account_id" => account.id, "batch_size" => 2})

      stub(Storage, :delete_all_objects, fn
        ^first_prefix, _ -> :ok
        ^failed_prefix, _ -> {:error, :unavailable}
      end)

      assert {:error, :unavailable} = DeleteExpiredRunSessionsWorker.perform(job)
      assert Repo.reload!(job).args == job.args
      refute Repo.get_by(ArtifactRetentionCursor, account_id: account.id, artifact_type: :run_session)

      stub(Storage, :delete_all_objects, fn prefix, _ ->
        send(self(), {:retried_prefix, prefix})
        :ok
      end)

      assert {:snooze, 0} = DeleteExpiredRunSessionsWorker.perform(job)
      assert_received {:retried_prefix, ^first_prefix}
      assert_received {:retried_prefix, ^failed_prefix}

      assert Repo.get_by!(ArtifactRetentionCursor, account_id: account.id, artifact_type: :run_session).after_id ==
               List.last(runs).id
    end

    test "the run session worker paginates by command event run time" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      older_run =
        command_event_fixture(
          project_id: project.id,
          ran_at: DateTime.add(DateTime.utc_now(), -33, :day)
        )

      newer_run =
        command_event_fixture(
          project_id: project.id,
          ran_at: DateTime.add(DateTime.utc_now(), -32, :day)
        )

      project = %{project | account: account}
      older_run_artifact_prefix = "#{CommandEvents.get_command_event_artifact_base_path_key(older_run.id, project)}/"
      newer_run_artifact_prefix = "#{CommandEvents.get_command_event_artifact_base_path_key(newer_run.id, project)}/"

      stub(Storage, :delete_all_objects, fn prefix, _account ->
        send(self(), {:deleted, prefix})
        :ok
      end)

      job = insert_job(DeleteExpiredRunSessionsWorker, %{"account_id" => account.id, "batch_size" => 1})

      assert {:snooze, 0} = DeleteExpiredRunSessionsWorker.perform(job)

      assert_received {:deleted, ^older_run_artifact_prefix}
      refute_received {:deleted, ^newer_run_artifact_prefix}

      assert [continuation_job] = all_enqueued(worker: DeleteExpiredRunSessionsWorker)

      assert continuation_job.args == %{
               "account_id" => account.id,
               "batch_size" => 1,
               "after_inserted_at" => NaiveDateTime.to_iso8601(older_run.ran_at),
               "after_id" => older_run.id
             }

      assert {:snooze, 0} = DeleteExpiredRunSessionsWorker.perform(continuation_job)

      assert_received {:deleted, ^newer_run_artifact_prefix}
    end

    test "the test attachment worker deletes expired test attachments according to the account plan" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      test_run_id = UUIDv7.generate()

      {:ok, expired_test} =
        test_fixture(
          id: test_run_id,
          project_id: project.id,
          account_id: account.id,
          ran_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      expired_test_case_run = List.first(expired_test.test_case_runs)

      expired_attachment =
        test_case_run_attachment_fixture(
          test_case_run_id: expired_test_case_run.id,
          test_run_id: test_run_id,
          file_name: "failure.log",
          inserted_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      retained_attachment =
        test_case_run_attachment_fixture(
          test_case_run_id: expired_test_case_run.id,
          test_run_id: test_run_id,
          file_name: "recent.log",
          inserted_at: DateTime.utc_now() |> DateTime.add(-29, :day) |> DateTime.to_naive()
        )

      legacy_attachment =
        test_case_run_attachment_fixture(
          test_case_run_id: expired_test_case_run.id,
          test_run_id: nil,
          file_name: "legacy.log",
          inserted_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      other_project = project_fixture()

      {:ok, other_expired_test} =
        test_fixture(
          project_id: other_project.id,
          account_id: other_project.account.id,
          ran_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      other_test_case_run = List.first(other_expired_test.test_case_runs)

      other_attachment =
        test_case_run_attachment_fixture(
          test_case_run_id: other_test_case_run.id,
          test_run_id: other_expired_test.id,
          file_name: "other.log",
          inserted_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      test_fixture(
        project_id: project.id,
        account_id: account.id,
        ran_at: DateTime.utc_now() |> DateTime.add(-29, :day) |> DateTime.to_naive()
      )

      expired_attachment_key =
        Tests.attachment_storage_key(%{
          account_handle: account.name,
          project_handle: project.name,
          attachment_id: expired_attachment.id,
          test_case_run_id: expired_test_case_run.id,
          test_run_id: test_run_id,
          file_name: expired_attachment.file_name
        })

      retained_attachment_key =
        Tests.attachment_storage_key(%{
          account_handle: account.name,
          project_handle: project.name,
          attachment_id: retained_attachment.id,
          test_case_run_id: expired_test_case_run.id,
          test_run_id: test_run_id,
          file_name: retained_attachment.file_name
        })

      legacy_attachment_key =
        Tests.attachment_storage_key(%{
          account_handle: account.name,
          project_handle: project.name,
          attachment_id: legacy_attachment.id,
          test_case_run_id: expired_test_case_run.id,
          test_run_id: nil,
          file_name: legacy_attachment.file_name
        })

      other_attachment_key =
        Tests.attachment_storage_key(%{
          account_handle: other_project.account.name,
          project_handle: other_project.name,
          attachment_id: other_attachment.id,
          test_case_run_id: other_test_case_run.id,
          test_run_id: other_expired_test.id,
          file_name: other_attachment.file_name
        })

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, opts ->
        assert account_id == account.id
        # A batch that stalls has to time out and be retried within its task.
        assert opts[:task_timeout] >= 2 * opts[:receive_timeout]
        assert opts[:receive_timeout] >= 30_000
        send(self(), {:deleted, object_keys})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredTestAttachmentsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, object_keys}
      assert expired_attachment_key in object_keys
      refute retained_attachment_key in object_keys
      refute legacy_attachment_key in object_keys
      refute other_attachment_key in object_keys
    end

    test "the test attachment worker preserves legacy attachments without test run ids" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      expired_test_case_run =
        test_case_run_fixture(
          project_id: project.id,
          account_id: account.id,
          inserted_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
        )

      test_case_run_attachment_fixture(
        test_case_run_id: expired_test_case_run.id,
        test_run_id: nil,
        file_name: "failure.log",
        inserted_at: DateTime.utc_now() |> DateTime.add(-31, :day) |> DateTime.to_naive()
      )

      stub(Storage, :delete_objects, fn object_keys, %{id: account_id}, _opts ->
        assert account_id == account.id
        assert object_keys == []
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredTestAttachmentsWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })
    end

    test "the shard bundle worker deletes every artifact of expired shard plans according to the account plan" do
      project = project_fixture()
      account = project.account
      subscription_fixture(account_id: account.id, plan: :air)

      expired_shard_plan =
        shard_plan_fixture(
          project_id: project.id,
          inserted_at: DateTime.utc_now() |> DateTime.add(-8, :day) |> DateTime.to_naive()
        )

      shard_plan_fixture(
        project_id: project.id,
        inserted_at: DateTime.utc_now() |> DateTime.add(-6, :day) |> DateTime.to_naive()
      )

      expired_shard_prefix = Shards.plan_object_prefix(account, project, expired_shard_plan.id)

      stub(Storage, :delete_all_objects, fn prefix, %{id: account_id} ->
        assert account_id == account.id
        send(self(), {:deleted, prefix})
        :ok
      end)

      assert :ok =
               perform_job(DeleteExpiredShardBundlesWorker, %{
                 "account_id" => account.id,
                 "batch_size" => 20
               })

      assert_received {:deleted, ^expired_shard_prefix}
      refute_received {:deleted, _prefix}
    end
  end

  defp insert_job(worker, args) do
    assert {:ok, job} = args |> worker.new() |> Oban.insert()
    job
  end
end
