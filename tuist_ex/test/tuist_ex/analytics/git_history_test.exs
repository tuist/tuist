defmodule TuistEx.Analytics.GitHistoryTest do
  use ExUnit.Case, async: false
  use Mimic

  alias TuistEx.Analytics.GitHistory
  alias TuistEx.Analytics.HTTP

  setup do
    repo = Path.join(System.tmp_dir!(), "tuist-ex-history-#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(repo) end)
    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    File.write!(Path.join(repo, "a.ex"), "a\n")
    base = commit!(repo, "base")
    git!(repo, ["checkout", "--quiet", "-b", "feature"])
    File.write!(Path.join(repo, "a.ex"), "a\nb\n")
    head = commit!(repo, "change")
    %{repo: repo, base: base, head: head}
  end

  defp git!(dir, args) do
    env = [
      {"GIT_AUTHOR_NAME", "Test"},
      {"GIT_AUTHOR_EMAIL", "test@tuist.dev"},
      {"GIT_COMMITTER_NAME", "Test"},
      {"GIT_COMMITTER_EMAIL", "test@tuist.dev"},
      {"GIT_CONFIG_GLOBAL", "/dev/null"}
    ]

    {output, 0} =
      System.cmd("git", ["-C", dir, "-c", "commit.gpgsign=false" | args],
        env: env,
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  defp commit!(dir, message) do
    git!(dir, ["add", "-A"])
    git!(dir, ["commit", "--quiet", "-m", message])
    git!(dir, ["rev-parse", "HEAD"])
  end

  defp environment(head, extra \\ %{}) do
    variables =
      Map.merge(
        %{
          "GIT_COMMIT" => head,
          "GIT_BRANCH" => "feature",
          "GIT_REMOTE_URL" => "https://github.com/tuist/app",
          "GITHUB_BASE_REF" => "main",
          "GITHUB_REF" => "refs/pull/7/merge"
        },
        extra
      )

    &Map.get(variables, &1)
  end

  defp push_environment(head, extra \\ %{}) do
    environment(head, Map.merge(%{"GITHUB_BASE_REF" => nil, "GITHUB_REF" => nil}, extra))
  end

  defp stub_settings do
    stub(HTTP, :project_request, fn :get, "/tests/git-history/settings", nil, _options ->
      {:ok,
       %{
         "window_days" => 30,
         "window_commits" => 100,
         "deepen_budget_seconds" => 5,
         "upload_batch_size" => 1,
         "commit_file_limit" => 10
       }}
    end)
  end

  test "reports the merge base, the changed files and the pull request", %{
    repo: repo,
    base: base,
    head: head
  } do
    stub_settings()

    collected = GitHistory.collect(repo, [], environment(head))

    assert %{
             base_branch: "main",
             merge_base_sha: ^base,
             is_pull_request: true,
             pull_request_number: 7,
             git_object_format: "sha1",
             history_source: "client",
             git_dirty: false
           } = GitHistory.payload(collected)

    assert collected.settings.upload_batch_size == 1
  end

  test "reports a checkout it cannot read as having no history", %{head: head} do
    outside =
      Path.join(System.tmp_dir!(), "tuist-ex-not-git-#{System.unique_integer([:positive])}")

    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)

    payload = outside |> GitHistory.collect([], environment(head)) |> GitHistory.payload()

    assert payload.history_source == "none"
    assert payload.history_fallback_reason == "the working directory is not a Git repository"
    assert payload.pull_request_number == 7
  end

  test "publishes the missing commits oldest first with the branch heads, then uploads the listing",
       %{
         repo: repo,
         base: base,
         head: head
       } do
    stub_settings()
    collected = GitHistory.collect(repo, [], environment(head), true)
    test_pid = self()

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/commits/missing", %{shas: shas}, _ ->
        assert Enum.sort(shas) == Enum.sort([base, head])
        {:ok, %{"missing" => [base, head]}}

      :post, "/tests/git-history/commits", body, _ ->
        send(test_pid, {:commits, body})
        {:ok, %{}}

      # A server that predates commit file uploads.
      :post, "/tests/git-history/files/missing", _, _ ->
        {:error, {:http, 404, %{}}}

      :post, "/tests/git-history/listings/missing", %{shas: [^head]}, _ ->
        {:ok, %{"missing" => [head]}}

      :post, "/tests/git-history/listings", body, _ ->
        send(test_pid, {:listing, body})
        {:ok, %{}}
    end)

    assert GitHistory.publish(collected, []) == []
    refute_received {:listing, _}

    assert_received {:commits, %{commits: [%{sha: ^base, parents: []}], branch_heads: []}}

    assert_received {:commits,
                     %{
                       repository_url: "https://github.com/tuist/app",
                       object_format: "sha1",
                       commits: [%{sha: ^head, parents: [^base]}],
                       branch_heads: [
                         %{branch: "feature", sha: ^head},
                         %{branch: "main", sha: ^base}
                       ]
                     }}

    assert GitHistory.upload_listing(collected, []) == []
    refute_received {:commits, _}

    assert_received {:listing,
                     %{
                       sha: ^head,
                       files: [%{path: "a.ex"}],
                       complete: true,
                       truncated: false,
                       files_count: 1
                     }}
  end

  test "never uploads the listing of a dirty checkout to a server without commit file uploads", %{
    repo: repo,
    head: head
  } do
    stub_settings()
    File.write!(Path.join(repo, "untracked.ex"), "u\n")
    refute GitHistory.payload(GitHistory.collect(repo, [], environment(head), true)).git_dirty

    File.write!(Path.join(repo, "a.ex"), "dirty\n")
    collected = GitHistory.collect(repo, [], environment(head), true)
    assert GitHistory.payload(collected).git_dirty

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/commits/missing", _, _ ->
        {:ok, %{"missing" => []}}

      :post, "/tests/git-history/commits", _, _ ->
        {:ok, %{}}

      :post, "/tests/git-history/files/missing", _, _ ->
        {:error, {:http, 404, %{}}}

      :post, "/tests/git-history/listings" <> _, _, _ ->
        flunk("a dirty checkout's listing was uploaded")
    end)

    assert GitHistory.publish(collected, []) == []
    assert GitHistory.upload_listing(collected, []) == []
  end

  describe "sync/2" do
    test "sends the missing commits and the commit's files in one missing request and one upload",
         %{repo: repo, base: base, head: head} do
      stub_settings()
      collected = GitHistory.collect(repo, [], environment(head), true)
      test_pid = self()

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/missing", body, options ->
          send(test_pid, {:missing, body, options[:deflate]})

          {:ok,
           %{
             "missing_commits" => [base, head],
             "missing_files" => [
               %{
                 "sha" => head,
                 "bases" => [base],
                 "storage_key" => "k",
                 "upload_url" => "https://storage.test/k"
               }
             ]
           }}

        :post, "/tests/git-history", body, options ->
          send(test_pid, {:upload, Map.put(body, :deflated, options[:deflate])})
          {:ok, %{"files_status" => "written"}}

        :post, path, _, _ ->
          flunk("requested #{path}")
      end)

      stub(TuistEx.HTTP, :put_binary, fn "https://storage.test/k", compressed ->
        send(test_pid, {:put, :zlib.unzip(compressed)})
        {:ok, "etag"}
      end)

      assert GitHistory.sync(collected, []) == {[], head}
      assert_received {:missing, %{files_sha: ^head, parent_shas: [^base], shas: shas}, true}
      assert head in shas

      # Every missing commit in the one upload, whatever `upload_batch_size` says.
      assert_received {:upload,
                       %{
                         commits: [%{sha: ^base}, %{sha: ^head}],
                         branch_heads: [_ | _],
                         files: %{sha: ^head, storage_key: "k", base_sha: ^base},
                         deflated: true
                       }}

      assert_received {:put, diff}
      assert diff =~ "a.ex"

      # The report then asks nothing about the files.
      assert GitHistory.upload_listing(Map.put(collected, :files_stored, head), []) == []
    end

    test "sends nothing when the settings can't be read", %{repo: repo, head: head} do
      stub(HTTP, :project_request, fn
        :get, "/tests/git-history/settings", nil, _ -> {:error, :timeout}
        :post, path, _, _ -> flunk("requested #{path}")
      end)

      collected = GitHistory.collect(repo, [], environment(head), true)
      assert {[problem], nil} = GitHistory.sync(collected, [])
      assert problem =~ "settings"
    end

    test "neither sends nor relies on files the server is still writing", %{
      repo: repo,
      head: head
    } do
      stub_settings()
      collected = GitHistory.collect(repo, [], environment(head), true)
      test_pid = self()

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/missing", _, _ ->
          {:ok, %{"missing_commits" => [], "missing_files" => [], "pending_files" => [head]}}

        :post, "/tests/git-history", body, _ ->
          send(test_pid, {:upload, body})
          {:ok, %{}}

        :post, "/tests/git-history/files/missing", _, _ ->
          {:ok, %{"missing" => [], "pending" => [head]}}
      end)

      assert GitHistory.sync(collected, []) == {[], nil}
      assert_received {:upload, upload}
      refute Map.has_key?(upload, :files)

      assert GitHistory.upload_files(repo, head, "https://github.com/tuist/app", []) == :queued
    end

    test "sends no files the server has", %{repo: repo, head: head} do
      stub_settings()
      collected = GitHistory.collect(repo, [], environment(head), true)
      test_pid = self()

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/missing", _, _ ->
          {:ok, %{"missing_commits" => [], "missing_files" => []}}

        :post, "/tests/git-history", body, _ ->
          send(test_pid, {:upload, body})
          {:ok, %{}}
      end)

      assert GitHistory.sync(collected, []) == {[], head}
      assert_received {:upload, upload}
      refute Map.has_key?(upload, :files)
    end

    test "publishes as before against a server without the combined endpoints", %{
      repo: repo,
      head: head
    } do
      stub_settings()
      collected = GitHistory.collect(repo, [], environment(head), true)
      test_pid = self()

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/missing", _, _ ->
          {:error, {:http, 404, %{}}}

        :post, "/tests/git-history/commits/missing", _, _ ->
          {:ok, %{"missing" => [head]}}

        :post, "/tests/git-history/commits", body, _ ->
          send(test_pid, {:commits, body})
          {:ok, %{}}
      end)

      assert GitHistory.sync(collected, []) == {[], nil}
      assert_received {:commits, %{commits: [%{sha: ^head}]}}
    end

    test "only publishes the commits without coverage", %{repo: repo, head: head} do
      stub_settings()
      collected = GitHistory.collect(repo, [], environment(head), false)

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/commits/missing", _, _ -> {:ok, %{"missing" => []}}
        :post, "/tests/git-history/commits", _, _ -> {:ok, %{}}
        :post, path, _, _ -> flunk("requested #{path}")
      end)

      assert GitHistory.sync(collected, []) == {[], nil}
    end
  end

  test "asks nothing about the files selection already stored for the commit", %{
    repo: repo,
    head: head
  } do
    stub_settings()

    collected =
      repo |> GitHistory.collect([], environment(head), true) |> Map.put(:files_stored, head)

    stub(HTTP, :project_request, fn :post, path, _, _ -> flunk("requested #{path}") end)

    assert GitHistory.upload_listing(collected, []) == []
  end

  test "uploads the commit's files once, as a diff from the base the server offers, dirty checkout or not",
       %{repo: repo, base: base, head: head} do
    stub_settings()
    File.write!(Path.join(repo, "a.ex"), "dirty\n")
    collected = GitHistory.collect(repo, [], environment(head), true)
    test_pid = self()

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/files/missing", %{shas: [^head]}, _ ->
        {:ok,
         %{
           "missing" => [
             %{
               "sha" => head,
               "bases" => [String.duplicate("f", 40), base],
               "storage_key" => "k",
               "upload_url" => "https://storage.test/k"
             }
           ]
         }}

      :post, "/tests/git-history/files", body, _ ->
        send(test_pid, {:files, body})
        {:ok, %{"status" => "written"}}

      :post, "/tests/git-history/listings" <> _, _, _ ->
        flunk("the listing was uploaded")
    end)

    stub(TuistEx.HTTP, :put_binary, fn "https://storage.test/k", compressed ->
      send(test_pid, {:put, :zlib.unzip(compressed)})
      {:ok, "etag"}
    end)

    assert GitHistory.upload_listing(collected, []) == []
    assert_received {:files, %{sha: ^head, storage_key: "k", base_sha: ^base}}
    assert_received {:put, diff}
    assert [":100644 100644 " <> _, "a.ex"] = String.split(diff, <<0>>, trim: true)
  end

  test "uploads the tree when the server finds the diff no longer applies", %{
    repo: repo,
    base: base,
    head: head
  } do
    stub_settings()
    collected = GitHistory.collect(repo, [], environment(head), true)
    test_pid = self()

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/files/missing", _, _ ->
        {:ok,
         %{
           "missing" => [
             %{"sha" => head, "bases" => [base], "storage_key" => "k", "upload_url" => "u"}
           ]
         }}

      :post, "/tests/git-history/files", %{base_sha: _}, _ ->
        {:ok, %{"status" => "rejected"}}

      :post, "/tests/git-history/files", body, _ ->
        send(test_pid, {:tree, body})
        {:ok, %{"status" => "written"}}
    end)

    stub(TuistEx.HTTP, :put_binary, fn _url, compressed ->
      send(test_pid, {:put, :zlib.unzip(compressed)})
      {:ok, "etag"}
    end)

    assert GitHistory.upload_listing(collected, []) == []
    assert_received {:tree, %{sha: ^head}}
    assert_received {:put, _diff}
    assert_received {:put, tree}
    assert [entry] = String.split(tree, <<0>>, trim: true)
    assert entry =~ ~r/^100644 blob [0-9a-f]{40}\ta\.ex$/
  end

  test "uploads no listing without coverage", %{repo: repo, base: base, head: head} do
    stub_settings()
    collected = GitHistory.collect(repo, [], environment(head))
    test_pid = self()

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/commits/missing", _, _ ->
        {:ok, %{"missing" => [base, head]}}

      :post, "/tests/git-history/commits", body, _ ->
        send(test_pid, {:commits, body})
        {:ok, %{}}

      :post, "/tests/git-history/listings" <> _, _, _ ->
        flunk("a listing was uploaded without coverage")
    end)

    assert GitHistory.publish(collected, []) == []
    assert GitHistory.upload_listing(collected, []) == []
    assert_received {:commits, %{commits: [%{sha: ^head}], branch_heads: [_, _]}}
  end

  test "reports the base branch's head only when the run is on another branch", %{
    repo: repo,
    head: head
  } do
    stub_settings()
    collected = GitHistory.collect(repo, [], environment(head, %{"GITHUB_BASE_REF" => "feature"}))
    test_pid = self()

    stub(HTTP, :project_request, fn
      :post, "/tests/git-history/commits/missing", _, _ ->
        {:ok, %{"missing" => []}}

      :post, "/tests/git-history/commits", body, _ ->
        send(test_pid, {:commits, body})
        {:ok, %{}}
    end)

    assert GitHistory.publish(collected, []) == []

    assert_received {:commits, %{commits: [], branch_heads: [%{branch: "feature", sha: ^head}]}}
  end

  test "collects on CI, or with coverage, unless the upload is turned off" do
    ci = fn
      "CI" -> "true"
      _ -> nil
    end

    off = fn
      "CI" -> "true"
      "TUIST_GIT_UPLOAD_ENABLED" -> "false"
      _ -> nil
    end

    local = fn _ -> nil end

    assert GitHistory.enabled?(false, ci)
    assert GitHistory.enabled?(true, local)
    refute GitHistory.enabled?(false, local)
    refute GitHistory.enabled?(false, off)
    refute GitHistory.enabled?(true, off)
  end

  describe "a shallow clone without the base branch" do
    setup %{repo: repo} do
      clone = repo <> "-clone"
      on_exit(fn -> File.rm_rf!(clone) end)

      git!(Path.dirname(repo), [
        "clone",
        "--quiet",
        "--depth=1",
        "--branch=feature",
        "--single-branch",
        "file://" <> repo,
        clone
      ])

      %{clone: clone}
    end

    test "asks the remote only for the base branch's head, and reports it unlisted", %{
      clone: clone,
      base: base,
      head: head
    } do
      stub_settings()
      collected = GitHistory.collect(clone, [], environment(head))

      assert %{merge_base_sha: nil, base_head_sha: ^base, commits: [%{sha: ^head}]} =
               collected.history

      assert GitHistory.payload(collected).history_fallback_reason ==
               "the base branch main is not in the checkout"

      refute git!(clone, ["branch", "--remotes"]) =~ "origin/main"
      test_pid = self()

      stub(HTTP, :project_request, fn
        :post, "/tests/git-history/commits/missing", _, _ ->
          {:ok, %{"missing" => [head]}}

        :post, "/tests/git-history/commits", body, _ ->
          send(test_pid, {:commits, body})
          {:ok, %{}}
      end)

      assert GitHistory.publish(collected, []) == []

      assert_received {:commits,
                       %{
                         commits: [%{sha: ^head, parents: [^base]}],
                         branch_heads: [
                           %{branch: "feature", sha: ^head},
                           %{branch: "main", sha: ^base}
                         ]
                       }}
    end

    test "fetches history for the merge base with coverage", %{
      clone: clone,
      base: base,
      head: head
    } do
      stub_settings()

      assert %{merge_base_sha: ^base, base_head_sha: ^base} =
               GitHistory.collect(clone, [], environment(head), true).history
    end

    test "with coverage, uploads the parents the server lacks with a pushed commit", %{
      clone: clone,
      base: base,
      head: head
    } do
      test_pid = self()

      stub(HTTP, :project_request, fn
        :get, "/tests/git-history/settings", nil, _ ->
          {:ok, %{"upload_batch_size" => 1}}

        :post, "/tests/git-history/commits/missing", %{shas: shas}, _ ->
          send(test_pid, {:asked, shas})
          {:ok, %{"missing" => shas}}

        :post, "/tests/git-history/commits", body, _ ->
          send(test_pid, {:commits, body})
          {:ok, %{}}
      end)

      collected = GitHistory.collect(clone, [], push_environment(head, %{"CI" => "true"}), true)

      assert_received {:asked, [^base]}
      assert Enum.map(collected.history.commits, & &1.sha) == [head, base]
      assert GitHistory.publish(collected, []) == []

      assert_received {:commits, %{commits: [%{sha: ^base, parents: []}], branch_heads: []}}

      assert_received {:commits,
                       %{
                         commits: [%{sha: ^head, parents: [^base]}],
                         branch_heads: [%{branch: "feature", sha: ^head}]
                       }}
    end

    test "leaves the history as collected when the server cannot be asked", %{
      clone: clone,
      base: base,
      head: head
    } do
      stub(HTTP, :project_request, fn
        :get, "/tests/git-history/settings", nil, _ -> {:ok, %{}}
        :post, "/tests/git-history/commits/missing", _, _ -> {:error, :timeout}
      end)

      push = push_environment(head, %{"CI" => "true"})

      assert [%{sha: ^head, parents: [^base]}] =
               GitHistory.collect(clone, [], push, true).history.commits

      assert git!(clone, ["rev-list", "--count", "HEAD"]) == "1"
    end

    test "fetches nothing for a pushed commit outside CI", %{
      clone: clone,
      base: base,
      head: head
    } do
      stub(HTTP, :project_request, fn
        :get, "/tests/git-history/settings", nil, _ ->
          {:ok, %{}}

        :post, "/tests/git-history/commits/missing", _, _ ->
          flunk("a run outside CI asked which commits the server lacks")
      end)

      assert [%{sha: ^head, parents: [^base]}] =
               GitHistory.collect(clone, [], push_environment(head), true).history.commits

      assert git!(clone, ["rev-list", "--count", "HEAD"]) == "1"
      refute git!(clone, ["config", "--list"]) =~ "promisor"
    end

    test "contacts no remote when unshallowing is turned off", %{clone: clone, head: head} do
      stub_settings()

      environment = environment(head, %{"TUIST_GIT_UNSHALLOW_ENABLED" => "false"})

      for coverage? <- [false, true] do
        collected = GitHistory.collect(clone, [], environment, coverage?)
        assert %{merge_base_sha: nil, base_head_sha: nil} = collected.history

        assert GitHistory.payload(collected).history_fallback_reason ==
                 "the base branch main is not in the checkout"
      end
    end
  end

  test "reports an upload failure instead of raising", %{repo: repo, head: head} do
    stub_settings()
    collected = GitHistory.collect(repo, [], environment(head), true)
    stub(HTTP, :project_request, fn :post, _, _, _ -> {:error, {:http, 404, %{}}} end)

    assert [commits] = GitHistory.publish(collected, [])
    assert [listing] = GitHistory.upload_listing(collected, [])
    assert commits =~ "the run's Git history could not be uploaded"
    assert listing =~ "the commit's file listing could not be uploaded"
  end
end
