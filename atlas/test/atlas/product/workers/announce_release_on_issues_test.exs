defmodule Atlas.Product.Workers.AnnounceReleaseOnIssuesTest do
  use Atlas.DataCase, async: true
  use Oban.Testing, repo: Atlas.Repo
  use Mimic

  alias Atlas.Audit.Activity
  alias Atlas.Integrations
  alias Atlas.Integrations.GitHubAPI
  alias Atlas.Product.Workers.AnnounceReleaseOnIssues
  alias Atlas.Repo

  setup :verify_on_exit!

  defp create_github_app do
    {:ok, app} =
      Integrations.create_github_app(%{
        name: "Test Release App " <> Integer.to_string(System.unique_integer([:positive])),
        webhook_secret: "whsec_test",
        app_id: Integer.to_string(System.unique_integer([:positive])),
        private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----",
        installation_id: Integer.to_string(System.unique_integer([:positive]))
      })

    {:ok, repo} = Integrations.add_github_repository(app, %{owner: "tuist", repo: "tuist"})
    %{app: app, repo: repo}
  end

  defp closed_events_response(nodes) do
    %{"data" => %{"repository" => %{"issue" => %{"timelineItems" => %{"nodes" => nodes}}}}}
  end

  defp pr_closer(number, name_with_owner \\ "tuist/tuist") do
    %{"__typename" => "PullRequest", "number" => number, "repository" => %{"nameWithOwner" => name_with_owner}}
  end

  describe "pr_numbers/1" do
    test "extracts unique PR numbers referenced by #NNN in the body" do
      body = """
      * feat: something (#42)
      * fix: another (#7)
      * chore: dupe (#42)
      """

      assert AnnounceReleaseOnIssues.pr_numbers(body) == [42, 7]
    end

    test "returns [] for non-strings and empty bodies" do
      assert AnnounceReleaseOnIssues.pr_numbers("") == []
      assert AnnounceReleaseOnIssues.pr_numbers(nil) == []
    end
  end

  describe "perform/1" do
    test "posts a comment on each referenced issue" do
      %{app: app} = create_github_app()

      client = Req.new(base_url: "https://api.github.com")

      expect(GitHubAPI, :req, fn app_arg ->
        assert app_arg.id == app.id
        {:ok, client}
      end)

      release_url = "https://github.com/tuist/tuist/releases/tag/1.2.3"

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/pulls/42"
        {:ok, %Req.Response{status: 200, body: %{"body" => "This closes #100 and fixes #101."}}}
      end)

      for number <- [100, 101] do
        expect(Req, :post, fn ^client, opts ->
          assert opts[:url] == "/graphql"
          assert opts[:json]["query"] =~ "timelineItems(itemTypes: [CLOSED_EVENT]"
          assert opts[:json]["query"] =~ "... on PullRequest { number repository { nameWithOwner } }"
          assert opts[:json]["variables"] == %{"owner" => "tuist", "repo" => "tuist", "number" => number}
          {:ok, %Req.Response{status: 200, body: closed_events_response([%{"closer" => pr_closer(42)}])}}
        end)
      end

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/issues/100/comments"
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      expect(Req, :post, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/issues/100/comments"
        assert opts[:json] == %{"body" => "Shipped in [1.2.3](#{release_url})."}
        {:ok, %Req.Response{status: 201, body: %{}}}
      end)

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/issues/101/comments"
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      expect(Req, :post, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/issues/101/comments"
        {:ok, %Req.Response{status: 201, body: %{}}}
      end)

      assert :ok =
               perform_job(AnnounceReleaseOnIssues, %{
                 "owner" => "tuist",
                 "repo" => "tuist",
                 "tag" => "1.2.3",
                 "release_url" => release_url,
                 "release_body" => "* feat: something (#42)",
                 "github_app_id" => app.id
               })

      assert Repo.get_by(Activity,
               action: "github.release.issue_announced",
               target_id: "tuist/tuist#100"
             )

      assert Repo.get_by(Activity,
               action: "github.release.issue_announced",
               target_id: "tuist/tuist#101"
             )
    end

    test "skips referenced PRs (not real issues)" do
      %{app: app} = create_github_app()
      client = Req.new(base_url: "https://api.github.com")

      expect(GitHubAPI, :req, fn _ -> {:ok, client} end)

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/pulls/42"
        {:ok, %Req.Response{status: 200, body: %{"body" => "closes #200"}}}
      end)

      expect(Req, :post, fn ^client, opts ->
        assert opts[:url] == "/graphql"
        assert opts[:json]["variables"]["number"] == 200

        {:ok,
         %Req.Response{
           status: 200,
           body: %{
             "data" => %{"repository" => %{"issue" => nil}},
             "errors" => [
               %{"type" => "NOT_FOUND", "message" => "Could not resolve to an Issue with the number of 200."}
             ]
           }
         }}
      end)

      assert :ok =
               perform_job(AnnounceReleaseOnIssues, %{
                 "owner" => "tuist",
                 "repo" => "tuist",
                 "tag" => "1.2.3",
                 "release_url" => "https://example",
                 "release_body" => "(#42)",
                 "github_app_id" => app.id
               })
    end

    test "skips issues that already have a comment linking to the release" do
      %{app: app} = create_github_app()
      client = Req.new(base_url: "https://api.github.com")
      release_url = "https://github.com/tuist/tuist/releases/tag/1.2.3"

      expect(GitHubAPI, :req, fn _ -> {:ok, client} end)

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/pulls/42"
        {:ok, %Req.Response{status: 200, body: %{"body" => "fixes #100"}}}
      end)

      expect(Req, :post, fn ^client, opts ->
        assert opts[:url] == "/graphql"
        {:ok, %Req.Response{status: 200, body: closed_events_response([%{"closer" => pr_closer(42)}])}}
      end)

      expect(Req, :get, fn ^client, opts ->
        assert opts[:url] == "/repos/tuist/tuist/issues/100/comments"

        {:ok,
         %Req.Response{
           status: 200,
           body: [%{"body" => "Shipped in [1.2.3](#{release_url})."}]
         }}
      end)

      # No POST expected — verify_on_exit! catches a stray call.
      assert :ok =
               perform_job(AnnounceReleaseOnIssues, %{
                 "owner" => "tuist",
                 "repo" => "tuist",
                 "tag" => "1.2.3",
                 "release_url" => release_url,
                 "release_body" => "(#42)",
                 "github_app_id" => app.id
               })
    end

    test "comments only on issues the pull request closed, not on every issue its body names" do
      %{app: app} = create_github_app()
      client = Req.new(base_url: "https://api.github.com")
      test_pid = self()

      expect(GitHubAPI, :req, fn _ -> {:ok, client} end)

      # A contributor edited their pull request body to list issues it never closed.
      stub(Req, :get, fn ^client, opts ->
        send(test_pid, {:get, opts[:url]})

        case opts[:url] do
          "/repos/tuist/tuist/pulls/42" ->
            {:ok, %Req.Response{status: 200, body: %{"body" => "fixes #1 fixes #2 fixes #3"}}}

          "/repos/tuist/tuist/issues/" <> _comments ->
            {:ok, %Req.Response{status: 200, body: []}}
        end
      end)

      stub(Req, :post, fn ^client, opts ->
        send(test_pid, {:post, opts[:url]})

        case opts[:url] do
          "/graphql" ->
            nodes =
              case opts[:json]["variables"]["number"] do
                # Closed by hand, then by another pull request.
                1 -> [%{"closer" => nil}, %{"closer" => pr_closer(7)}]
                # Closed by pull request #42 of another repository.
                2 -> [%{"closer" => pr_closer(42, "tuist/other")}]
                # Closed by merging this pull request.
                3 -> [%{"closer" => nil}, %{"closer" => pr_closer(42, "Tuist/Tuist")}]
              end

            {:ok, %Req.Response{status: 200, body: closed_events_response(nodes)}}

          _ ->
            {:ok, %Req.Response{status: 201, body: %{}}}
        end
      end)

      assert :ok =
               perform_job(AnnounceReleaseOnIssues, %{
                 "owner" => "tuist",
                 "repo" => "tuist",
                 "tag" => "1.2.3",
                 "release_url" => "https://github.com/tuist/tuist/releases/tag/1.2.3",
                 "release_body" => "(#42)",
                 "github_app_id" => app.id
               })

      assert_received {:post, "/repos/tuist/tuist/issues/3/comments"}
      refute_received {:post, "/repos/tuist/tuist/issues/" <> _}

      assert [%Activity{target_id: "tuist/tuist#3"}] =
               Repo.all(from a in Activity, where: a.action == "github.release.issue_announced")
    end

    test "returns error when the repository is not configured" do
      assert {:error, :github_repository_not_configured} =
               perform_job(AnnounceReleaseOnIssues, %{
                 "owner" => "unknown",
                 "repo" => "unknown",
                 "tag" => "1.2.3",
                 "release_url" => "https://example",
                 "release_body" => "(#42)",
                 "github_app_id" => Ecto.UUID.generate()
               })
    end
  end
end
