defmodule Tuist.Tests.Workers.IngestTestReportWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.RunInputs
  alias Tuist.Tests.Workers.IngestTestReportWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @sha "5f2c1e9a7b3d4c6e8f0a1b2c3d4e5f6a7b8c9d0e"

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])

    project =
      [account_id: user.account.id, build_system: :mix]
      |> ProjectsFixtures.project_fixture()
      |> Tuist.Repo.preload(:account)

    {:ok, objects} = Agent.start_link(fn -> %{} end)

    stub(Storage, :put_object, fn key, content, _actor -> Agent.update(objects, &Map.put(&1, key, content)) end)

    stub(Storage, :get_object, fn key, _actor ->
      case Agent.get(objects, &Map.get(&1, key)) do
        nil -> {:error, :not_found}
        content -> {:ok, content}
      end
    end)

    stub(Storage, :delete_object, fn key, _actor -> Agent.update(objects, &Map.delete(&1, key)) end)

    %{project: project, user: user, objects: objects}
  end

  defp attrs(project, user, overrides \\ %{}) do
    Map.merge(
      %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: user.account.id,
        duration: 1_000,
        status: "success",
        is_ci: true,
        build_system: "mix",
        git_commit_sha: @sha,
        ran_at: NaiveDateTime.utc_now(),
        test_modules: [
          %{
            name: "GreeterTest",
            status: "success",
            duration: 1_000,
            test_suites: [],
            test_cases: [%{name: "greets", status: "success", duration: 1_000}]
          }
        ]
      },
      overrides
    )
  end

  defp job_args(test_run_id) do
    [job] = all_enqueued(worker: IngestTestReportWorker)
    assert job.args["test_run_id"] == test_run_id
    job.args
  end

  test "writes the stored report and leaves nothing behind", %{project: project, user: user, objects: objects} do
    attrs = attrs(project, user)

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    assert {:error, :not_found} = Tests.get_test(attrs.id)

    assert :ok = perform_job(IngestTestReportWorker, job_args(attrs.id))

    assert {:ok, test} = Tests.get_test(attrs.id, preload: [:test_case_runs])
    assert [%{name: "greets", module_name: "GreeterTest"}] = test.test_case_runs
    assert Agent.get(objects, & &1) == %{}
  end

  test "a report carrying coverage holds its commit's completion until the run is written", %{
    project: project,
    user: user
  } do
    attrs = attrs(project, user, %{coverage: %{tool: "cover", files: []}})

    assert :ok = IngestTestReportWorker.accept(project, attrs)

    # Declared, not written: the completion signal can't fold the commit yet.
    assert %{git_commit_sha: @sha, written_at: nil} = receipt(project, attrs.id)
    assert RunInputs.status(project.id, @sha) == :wait
    assert is_nil(Commits.signal_complete(project, @sha, wait_ms: 0))

    assert :ok = perform_job(IngestTestReportWorker, job_args(attrs.id))

    # The run declared its own rows while it was written, so the report's hold is released.
    assert %{written_at: %DateTime{}} = receipt(project, attrs.id)
    assert {:ok, _test} = Tests.get_test(attrs.id)
  end

  test "a report without coverage holds nothing", %{project: project, user: user} do
    attrs = attrs(project, user)

    assert :ok = IngestTestReportWorker.accept(project, attrs)

    refute receipt(project, attrs.id)
    assert RunInputs.status(project.id, @sha) == :ready
  end

  test "retries while the shard plan isn't visible, and gives up on the last attempt", %{
    project: project,
    user: user,
    objects: objects
  } do
    attrs = attrs(project, user, %{shard_plan_id: UUIDv7.generate(), shard_index: 0})

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    args = job_args(attrs.id)

    assert {:error, :shard_plan_not_visible} = perform_job(IngestTestReportWorker, args)
    assert map_size(Agent.get(objects, & &1)) == 1

    assert {:error, :shard_plan_not_visible} = perform_job(IngestTestReportWorker, args, attempt: 10)
    assert Agent.get(objects, & &1) == %{}
  end

  test "a retry after the run was written doesn't write it again", %{project: project, user: user, objects: objects} do
    attrs = attrs(project, user)
    assert :ok = IngestTestReportWorker.accept(project, attrs)
    args = job_args(attrs.id)
    assert :ok = perform_job(IngestTestReportWorker, args)

    # As a crash right after the write leaves it: the report is still stored.
    Agent.update(objects, &Map.put(&1, args["storage_key"], :erlang.term_to_binary(attrs)))
    reject(&Tests.create_test/1)

    assert :ok = perform_job(IngestTestReportWorker, args, attempt: 2)
    assert Agent.get(objects, & &1) == %{}
  end

  test "a retry writes the report when only another project's run has its id", %{project: project, user: user} do
    attrs = attrs(project, user)
    other_project = ProjectsFixtures.project_fixture()
    {:ok, _other} = Tests.create_test(%{attrs | project_id: other_project.id})

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    assert :ok = perform_job(IngestTestReportWorker, job_args(attrs.id), attempt: 2)

    assert {:ok, %{project_id: project_id}} = Tests.get_test(attrs.id, project_id: project.id)
    assert project_id == project.id
  end

  test "a retry writes a processed run whose processing row is all that's stored", %{project: project, user: user} do
    attrs = attrs(project, user, %{build_system: "xcode"})
    {:ok, _placeholder} = Tests.create_test(%{attrs | status: "processing", test_modules: []})

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    assert :ok = perform_job(IngestTestReportWorker, job_args(attrs.id), attempt: 2)

    assert {:ok, %{status: "success"}} = Tests.get_test(attrs.id)
  end

  test "a decoded report that fails validation is not retried", %{project: project, user: user, objects: objects} do
    attrs = attrs(project, user, %{status: "invalid"})
    assert :ok = IngestTestReportWorker.accept(project, attrs)
    assert {:cancel, :invalid_report} = perform_job(IngestTestReportWorker, job_args(attrs.id))
    assert Agent.get(objects, & &1) == %{}
    assert {:error, :not_found} = Tests.get_test(attrs.id)
  end

  test "cleanup failure on the last attempt does not fail a written run", %{project: project, user: user} do
    attrs = attrs(project, user, %{coverage: %{tool: "cover", files: []}})
    processing = %{"test_run_id" => attrs.id, "project_id" => project.id, "account_id" => user.account.id}
    assert :ok = IngestTestReportWorker.accept(project, attrs, failed_processing: processing)
    assert %{written_at: nil} = receipt(project, attrs.id)
    [job] = all_enqueued(worker: IngestTestReportWorker)
    expect(Storage, :delete_object, fn _, _ -> raise "cleanup failed" end)

    assert_raise RuntimeError, "cleanup failed", fn ->
      perform_job(IngestTestReportWorker, job.args, meta: job.meta, attempt: 10, max_attempts: 10)
    end

    assert {:ok, %{status: "success", duration: 1000}} = Tests.get_test(attrs.id)
    assert %{written_at: %DateTime{}} = receipt(project, attrs.id)
  end

  test "a processed run whose report can't be written is marked failed_processing", %{
    project: project,
    user: user,
    objects: objects
  } do
    attrs = attrs(project, user, %{build_system: "xcode"})
    {:ok, _placeholder} = Tests.create_test(%{attrs | status: "processing", test_modules: []})

    processing_args = %{
      "test_run_id" => attrs.id,
      "project_id" => project.id,
      "account_id" => user.account.id,
      "git_commit_sha" => @sha
    }

    assert :ok = IngestTestReportWorker.accept(project, attrs, failed_processing: processing_args)
    [job] = all_enqueued(worker: IngestTestReportWorker)
    refute Map.has_key?(job.args, "failed_processing")
    Agent.update(objects, &Map.put(&1, job.args["storage_key"], "not a term"))

    assert {:cancel, :invalid_report} = perform_job(IngestTestReportWorker, job.args, meta: job.meta)
    assert {:ok, %{status: "failed_processing"}} = Tests.get_test(attrs.id)
  end

  test "cancels a report that can't be read", %{project: project, user: user, objects: objects} do
    attrs = attrs(project, user)
    assert :ok = IngestTestReportWorker.accept(project, attrs)
    args = job_args(attrs.id)
    Agent.update(objects, &Map.put(&1, args["storage_key"], "not a term"))

    assert {:cancel, :invalid_report} = perform_job(IngestTestReportWorker, args)
    assert Agent.get(objects, & &1) == %{}
    assert {:error, :not_found} = Tests.get_test(attrs.id)
  end

  test "refuses a stored report rewritten to name another account's project", %{
    project: project,
    user: user,
    objects: objects
  } do
    victim = AccountsFixtures.user_fixture(preload: [:account])
    victim_project = ProjectsFixtures.project_fixture(account_id: victim.account.id, build_system: :mix)
    attrs = attrs(project, user)

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    args = job_args(attrs.id)

    # What the owner of an account's own bucket can do before the job reads it.
    forged =
      Map.merge(attrs, %{
        project_id: victim_project.id,
        account_id: victim.account.id,
        actor_account_id: victim.account.id,
        submission_auth: "token"
      })

    Agent.update(objects, &Map.put(&1, args["storage_key"], :erlang.term_to_binary(forged, compressed: 6)))

    assert {:cancel, :invalid_report} = perform_job(IngestTestReportWorker, args)
    assert {:error, :not_found} = Tests.get_test(attrs.id)
    assert Agent.get(objects, & &1) == %{}
  end

  test "a job enqueued without the report's digest is written only from storage the server owns", %{
    project: project,
    user: user
  } do
    attrs = attrs(project, user)
    assert :ok = IngestTestReportWorker.accept(project, attrs)
    args = Map.delete(job_args(attrs.id), "report_digest")

    custom_storage_project =
      Map.update!(
        project,
        :account,
        &%{&1 | s3_bucket_name: "own", s3_access_key_id: "key", s3_secret_access_key: "secret"}
      )

    stub(Tuist.Projects, :get_project_by_id, fn _id -> custom_storage_project end)
    assert {:cancel, :invalid_report} = perform_job(IngestTestReportWorker, args)
    assert {:error, :not_found} = Tests.get_test(attrs.id)

    assert :ok = IngestTestReportWorker.accept(project, attrs)
    stub(Tuist.Projects, :get_project_by_id, fn _id -> project end)
    assert :ok = perform_job(IngestTestReportWorker, args)
    assert {:ok, _test} = Tests.get_test(attrs.id)
  end

  test "stores nothing when the job can't be enqueued", %{project: project, user: user, objects: objects} do
    attrs = attrs(project, user, %{coverage: %{tool: "cover", files: []}})
    stub(Oban, :insert, fn _changeset -> {:error, :unavailable} end)

    assert {:error, :unavailable} = IngestTestReportWorker.accept(project, attrs)
    assert Agent.get(objects, & &1) == %{}
    assert %{written_at: %DateTime{}} = receipt(project, attrs.id)
  end

  defp receipt(project, report_id),
    do: Tuist.Repo.get_by(Tuist.Tests.CoverageReceipt, project_id: project.id, key: to_string(report_id))
end
