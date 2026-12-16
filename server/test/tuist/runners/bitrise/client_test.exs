defmodule Tuist.Runners.Bitrise.ClientTest do
  use ExUnit.Case, async: true

  import Mimic

  alias Tuist.Runners.Bitrise.Client
  alias Tuist.Runners.Bitrise.Connection

  setup :verify_on_exit!

  test "lists the workspaces a token sees" do
    expect(Req, :request, fn opts ->
      assert opts[:url] == "https://api.bitrise.io/v0.1/organizations"
      assert {"authorization", "bitwat_token"} in opts[:headers]

      {:ok,
       %{
         status: 200,
         body: %{"data" => [%{"name" => "Acme", "slug" => "6f7fab30975d4c3a", "owners" => []}]}
       }}
    end)

    assert {:ok, [%{slug: "6f7fab30975d4c3a", name: "Acme"}]} = Client.list_workspaces("bitwat_token")
  end

  test "lists only self-hosted pools among the workspace's stacks, by pool name" do
    expect(Req, :request, fn opts ->
      assert opts[:url] == "https://api.bitrise.io/v0.1/organizations/6f7fab30975d4c3a/available-stacks"

      {:ok,
       %{
         status: 200,
         body: %{
           "osx-xcode-26.4.x" => %{"id" => "osx-xcode-26.4.x", "title" => "Xcode 26.4.1"},
           "agent-pool-b" => %{"id" => "agent-pool-b", "title" => "Self-Hosted Runner: tuist-macos"},
           "agent-pool-a" => %{"id" => "agent-pool-a", "title" => "Self-Hosted Runner: tuist-linux"}
         }
       }}
    end)

    connection = %Connection{workspace_slug: "6f7fab30975d4c3a", api_token: "bitwat_token"}

    assert {:ok,
            [
              %{stack_identifier: "agent-pool-a", name: "tuist-linux"},
              %{stack_identifier: "agent-pool-b", name: "tuist-macos"}
            ]} = Client.list_self_hosted_pools(connection)
  end

  test "reads a build's slugs, stack and timestamps from the unfinished listing" do
    expect(Req, :request, fn opts ->
      assert opts[:url] == "https://api.bitrise.io/v0.1/builds"
      assert opts[:params][:owner_slug] == "6f7fab30975d4c3a"
      assert opts[:params][:status] == 0

      {:ok,
       %{
         status: 200,
         body: %{
           "data" => [
             %{
               "slug" => "3da87d70-71cd-48c0-8780-157e8c1c5801",
               "status" => 0,
               "stack_identifier" => "agent-pool-a",
               "machine_type_id" => "g2.mac.large",
               "triggered_at" => "2026-10-29T14:26:28Z",
               "started_on_worker_at" => nil,
               "is_on_hold" => false,
               "build_number" => 2,
               "branch" => "master",
               "commit_hash" => nil,
               "triggered_workflow" => "primary",
               "repository" => %{"slug" => "5782983d-2bc1-4627-a9b7-af2f2f390ed3", "title" => "Hello-World"}
             }
           ],
           "paging" => %{"total_item_count" => 0, "page_item_limit" => 50}
         }
       }}
    end)

    connection = %Connection{workspace_slug: "6f7fab30975d4c3a", api_token: "bitwat_token"}

    assert {:ok, [build]} = Client.list_unfinished_builds(connection)
    assert build.build_slug == "3da87d70-71cd-48c0-8780-157e8c1c5801"
    assert build.app_slug == "5782983d-2bc1-4627-a9b7-af2f2f390ed3"
    assert build.app_title == "Hello-World"
    assert build.stack_identifier == "agent-pool-a"
    assert build.commit_hash == ""
    assert build.started_on_worker_at == nil
    assert build.triggered_at == ~U[2026-10-29 14:26:28.000000Z]
  end

  test "reads a build's tag and pull request, which Bitrise sends as null and 0 when absent" do
    builds = %{
      "branch-build" => %{"slug" => "branch-build", "branch" => "main", "tag" => nil, "pull_request_id" => 0},
      "tag-build" => %{"slug" => "tag-build", "branch" => "", "tag" => "1.0.0", "pull_request_id" => 0},
      "pr-build" => %{"slug" => "pr-build", "branch" => "feature", "tag" => nil, "pull_request_id" => 12},
      "bare-build" => %{"slug" => "bare-build"}
    }

    stub(Req, :request, fn opts ->
      "https://api.bitrise.io/v0.1/apps/app-ios/builds/" <> slug = opts[:url]
      {:ok, %{status: 200, body: %{"data" => Map.fetch!(builds, slug)}}}
    end)

    connection = %Connection{api_token: "bitwat_token"}

    assert {:ok, %{branch: "main", tag: "", pull_request_id: 0, app_slug: "app-ios"}} =
             Client.get_build(connection, "app-ios", "branch-build")

    assert {:ok, %{tag: "1.0.0", pull_request_id: 0}} = Client.get_build(connection, "app-ios", "tag-build")
    assert {:ok, %{tag: "", pull_request_id: 12}} = Client.get_build(connection, "app-ios", "pr-build")
    assert {:ok, %{branch: "", tag: "", pull_request_id: 0}} = Client.get_build(connection, "app-ios", "bare-build")
  end

  test "reads a build's steps across its workflows, in order, from the step summary" do
    expect(Req, :request, fn opts ->
      assert opts[:url] == "https://api.bitrise.io/v0.1/apps/app-ios/builds/build-1/log/summary"

      {:ok,
       %{
         status: 200,
         body: %{
           "execution" => %{
             "workflows" => [
               %{
                 "workflow_id" => "_setup",
                 "steps" => [
                   %{
                     "title" => "Git Clone Repository",
                     "step_id" => "git-clone",
                     "status" => "success",
                     "started_at" => "2026-12-15T10:00:05.123Z",
                     "finished_at" => "2026-12-15T10:00:17Z"
                   }
                 ]
               },
               %{
                 "workflow_id" => "test",
                 "steps" => [
                   %{"title" => "", "step_id" => "xcode-test", "status" => "skipped_with_run_if"}
                 ]
               }
             ]
           }
         }
       }}
    end)

    connection = %Connection{workspace_slug: "6f7fab30975d4c3a", api_token: "bitwat_token"}

    assert {:ok, [clone, test]} = Client.get_build_steps(connection, "app-ios", "build-1")
    assert clone.name == "Git Clone Repository"
    assert clone.started_at == ~U[2026-12-15 10:00:05.123000Z]
    assert clone.finished_at == ~U[2026-12-15 10:00:17.000000Z]
    assert %{name: "xcode-test", status: "skipped_with_run_if", started_at: nil} = test
  end
end
