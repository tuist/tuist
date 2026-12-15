defmodule Tuist.Snapshots.Workers.CommitChangedWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build
  alias Tuist.Snapshots.Image
  alias Tuist.Snapshots.Workers.CommitChangedWorker
  alias Tuist.Webhooks.Workers.DeliveryWorker
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @thread "T-019b2a3c-4d5e-7f60-8a9b-0c1d2e3f4a5b"

  setup do
    stub(Environment, :github_app_configured?, fn -> true end)

    project =
      ProjectsFixtures.project_fixture(
        vcs_connection: [repository_full_handle: "org/repo", provider: :github],
        preload: [:account]
      )

    build =
      Repo.insert!(%Build{
        project_id: project.id,
        set_name: "phone",
        git_commit_sha: "abc123",
        git_branch: project.default_branch,
        state: "processed"
      })

    Repo.insert!(%Image{
      build_id: build.id,
      name: "button.png",
      status: "changed",
      content_hash: "new",
      baseline_content_hash: "old"
    })

    Repo.insert!(%Image{build_id: build.id, name: "same.png", status: "unchanged", content_hash: "same"})
    Snapshots.refresh_commit(project, "abc123")
    %{project: project, args: %{project_id: project.id, git_commit_sha: "abc123"}}
  end

  defp subscribe(project, event_type) do
    {:ok, endpoint, _secret} =
      Tuist.Webhooks.create_endpoint(project.account_id, %{
        "name" => "Agent router",
        "url" => "https://example.com/hook",
        "event_types" => [event_type]
      })

    endpoint
  end

  defp stub_message(message), do: stub(Client, :get_git_commit, fn _ -> {:ok, %{"message" => message}} end)

  test "sends what the commit changed to subscribed endpoints, with its Amp thread", %{project: project, args: args} do
    %{id: endpoint_id} = subscribe(project, "snapshot.changed")
    subscribe(project, "preview.created")
    stub_message("Restyle the button\n\nAmp-Thread-ID: https://ampcode.com/threads/#{@thread}\n")

    assert :ok = perform_job(CommitChangedWorker, args)

    assert [
             %{
               args: %{"webhook_endpoint_id" => ^endpoint_id, "event_type" => "snapshot.changed"},
               meta: %{"payload" => payload}
             }
           ] =
             all_enqueued(worker: DeliveryWorker)

    assert %{
             "git_commit_sha" => "abc123",
             "amp_thread_url" => "https://ampcode.com/threads/" <> @thread,
             "changed_count" => 1,
             "removed_count" => 0,
             "images" => [
               %{
                 "name" => "button.png",
                 "set_name" => "phone",
                 "content_hash" => "new",
                 "previous_content_hash" => "old"
               }
             ]
           } = payload["object"]

    assert payload["object"]["account_handle"] == project.account.name
    assert payload["object"]["project_handle"] == project.name
  end

  test "sends the event without a thread when the commit can't be read", %{project: project, args: args} do
    subscribe(project, "snapshot.changed")
    stub(Client, :get_git_commit, fn _ -> {:error, "Unexpected status code: 404"} end)

    assert :ok = perform_job(CommitChangedWorker, args)

    [%{meta: %{"payload" => %{"object" => object}}}] = all_enqueued(worker: DeliveryWorker)
    assert object["amp_thread_url"] == nil
  end

  test "ignores an Amp-Thread-ID that isn't a trailer line", %{project: project, args: args} do
    subscribe(project, "snapshot.changed")
    stub_message("Mentions Amp-Thread-ID: #{@thread} inline")

    assert :ok = perform_job(CommitChangedWorker, args)

    [%{meta: %{"payload" => %{"object" => object}}}] = all_enqueued(worker: DeliveryWorker)
    assert object["amp_thread_id"] == nil
  end

  test "asks GitHub for nothing when no endpoint subscribes", %{project: project, args: args} do
    subscribe(project, "preview.created")
    reject(&Client.get_git_commit/1)

    assert :ok = perform_job(CommitChangedWorker, args)
    assert all_enqueued(worker: DeliveryWorker) == []
  end
end
