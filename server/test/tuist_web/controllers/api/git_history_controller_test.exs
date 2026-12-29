defmodule TuistWeb.API.GitHistoryControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.GitHistory
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.FileChanges
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.Tests.Workers.PublishCoverageWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  @remote "https://x-access-token:secret@github.com/Acme/App.git"
  @a String.duplicate("a", 40)
  @b String.duplicate("b", 40)
  @c String.duplicate("c", 40)
  @z String.duplicate("f", 40)

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    %{conn: conn, user: user, project: project}
  end

  defp git_history_url(user, project, suffix),
    do: "/api/projects/#{user.account.name}/#{project.name}/tests/git-history#{suffix}"

  test "settings reflect the project's overrides over the defaults", %{conn: conn, user: user, project: project} do
    {:ok, project} = Projects.update_project(project, %{git_history_window_days: 30})

    response = conn |> get(git_history_url(user, project, "/settings")) |> json_response(:ok)

    assert response == %{
             "window_days" => 30,
             "window_commits" => 5000,
             "deepen_budget_seconds" => 60,
             "upload_batch_size" => 500,
             "commit_file_limit" => 200_000
           }
  end

  test "uploads commits once into the remote's repository and reports what is still missing", %{
    conn: conn,
    user: user,
    project: project
  } do
    body = %{
      repository_url: @remote,
      object_format: "sha1",
      commits: [
        %{sha: @a, parents: [], committed_at: "2026-09-01T00:00:00Z"},
        %{sha: @b, parents: [@a], committed_at: "2026-09-01T00:01:00Z"}
      ],
      branch_heads: [%{branch: "main", sha: @b}]
    }

    assert conn |> post(git_history_url(user, project, "/commits"), body) |> response(:no_content)
    assert conn |> post(git_history_url(user, project, "/commits"), body) |> response(:no_content)

    assert conn
           |> post(git_history_url(user, project, "/commits/missing"), %{repository_url: @remote, shas: [@b, @c]})
           |> json_response(:ok) ==
             %{"missing" => [@c]}

    repository = GitHistory.repository_id(user.account.id, "git@github.com:acme/app.git")
    assert GitHistory.ancestors(repository, @b) == [{@b, 0}, {@a, 1}]
    assert CoverageFixtures.branch_head(repository, "main") == @b

    # Another project of the account on the same remote shares the graph.
    other = ProjectsFixtures.project_fixture(account_id: user.account.id)

    assert conn
           |> post(git_history_url(user, other, "/commits/missing"), %{repository_url: @remote, shas: [@b, @z]})
           |> json_response(:ok) == %{"missing" => [@z]}
  end

  test "uploads a commit's file listing in parts and reports which listings are missing", %{
    conn: conn,
    user: user,
    project: project
  } do
    assert conn
           |> post(git_history_url(user, project, "/listings/missing"), %{repository_url: @remote, shas: [@a]})
           |> json_response(:ok) == %{"missing" => [@a]}

    first = %{
      repository_url: @remote,
      sha: @a,
      files: [%{path: "Sources/A.swift", git_blob_id: "a1", mode: 33_188}],
      complete: false
    }

    assert conn |> post(git_history_url(user, project, "/listings"), first) |> response(:no_content)

    assert conn
           |> post(git_history_url(user, project, "/listings/missing"), %{repository_url: @remote, shas: [@a]})
           |> json_response(:ok) == %{"missing" => [@a]}

    last = %{
      repository_url: @remote,
      sha: @a,
      files: [%{path: "Package.resolved", git_blob_id: "p1"}],
      complete: true,
      truncated: false,
      files_count: 2
    }

    assert conn |> post(git_history_url(user, project, "/listings"), last) |> response(:no_content)

    assert conn
           |> post(git_history_url(user, project, "/listings/missing"), %{repository_url: @remote, shas: [@a]})
           |> json_response(:ok) == %{"missing" => []}

    repository = GitHistory.repository_id(user.account.id, @remote)
    assert %{files_count: 2, truncated: false} = CoverageFixtures.listing(repository, @a)

    # Read once the graph places the commit and its file changes are written.
    GitHistory.record_commits(repository, "sha1", [CoverageFixtures.commit(@a, [], 0)])
    CoverageFixtures.write_file_changes(repository, @a)
    assert Enum.map(GitHistory.commit_files(repository, @a), & &1.path) == ["Package.resolved", "Sources/A.swift"]
  end

  test "doesn't ask for the listing of a commit whose selection diff gives its files", %{
    conn: conn,
    user: user,
    project: project
  } do
    commits = %{
      repository_url: @remote,
      object_format: "sha1",
      commits: [
        %{sha: @a, parents: [], committed_at: "2026-09-01T00:00:00Z"},
        %{sha: @b, parents: [@a], committed_at: "2026-09-01T00:01:00Z"}
      ],
      branch_heads: [%{branch: "main", sha: @a}]
    }

    listing = %{
      repository_url: @remote,
      sha: @a,
      files: [%{path: "Sources/A.swift", git_blob_id: "a1", mode: 33_188}],
      complete: true,
      files_count: 1
    }

    assert conn |> post(git_history_url(user, project, "/commits"), commits) |> response(:no_content)
    assert conn |> post(git_history_url(user, project, "/listings"), listing) |> response(:no_content)
    Oban.drain_queue(queue: :coverage_deltas, with_recursion: true, with_safety: false)

    # What the runs request stored for the checked-out commit `b`, a clean
    # checkout of it against the baseline `a`.
    Storage.put_diff(%{
      project_id: project.id,
      commit_sha: @b,
      baseline_sha: @a,
      changed_files: [%{path: "Sources/A.swift", status: "M", blob: "a2", affected_modules: []}]
    })

    assert conn
           |> post(git_history_url(user, project, "/listings/missing"), %{repository_url: @remote, shas: [@b, @c]})
           |> json_response(:ok) == %{"missing" => [@c]}

    repository = GitHistory.repository_id(user.account.id, @remote)
    assert GitHistory.commit_files(repository, @b) == [%{path: "Sources/A.swift", git_blob_id: "a2"}]
  end

  test "takes a commit's files as a tree, then the next commit's as a diff from a base it offers", %{
    conn: conn,
    user: user,
    project: project
  } do
    commits = %{
      repository_url: @remote,
      object_format: "sha1",
      commits: [
        %{sha: @a, parents: [], committed_at: "2026-09-01T00:00:00Z"},
        %{sha: @b, parents: [@a], committed_at: "2026-09-01T00:01:00Z"}
      ],
      branch_heads: [%{branch: "main", sha: @b}]
    }

    assert conn |> post(git_history_url(user, project, "/commits"), commits) |> response(:no_content)

    # What the client PUTs, by key: Git's output, raw-DEFLATE compressed.
    uploads = %{
      a: deflate("100644 blob a1\tSources/A.swift\0" <> "100644 blob r1\tREADME.md\0"),
      b: deflate(":100644 100644 a1 a2 M\0Sources/A.swift\0:000000 100755 #{String.duplicate("0", 40)} s1 A\0run.sh\0")
    }

    stub(Tuist.Storage, :generate_upload_url, fn key, _account -> "https://storage.test/" <> key end)
    # A written commit's uploads are kept, so it can be written again once it moves.
    reject(&Tuist.Storage.delete_object/2)

    missing = fn shas ->
      conn
      |> post(git_history_url(user, project, "/files/missing"), %{repository_url: @remote, shas: shas})
      |> json_response(:ok)
      |> Map.fetch!("missing")
    end

    upload = fn sha, which, base ->
      [%{"storage_key" => key, "upload_url" => url}] = missing.([sha])
      assert url == "https://storage.test/" <> key

      stub(PublishCoverageWorker, :download, fn ^key, path, _account, _limit ->
        File.write!(path, uploads[which])
      end)

      body = %{repository_url: @remote, sha: sha, storage_key: key}
      body = if base, do: Map.put(body, :base_sha, base), else: body
      conn |> post(git_history_url(user, project, "/files"), body) |> json_response(:ok)
    end

    assert [%{"sha" => @a, "bases" => []}] = missing.([@a])
    assert upload.(@a, :a, nil) == %{"status" => "written"}

    assert [%{"sha" => @b, "bases" => [@a]}] = missing.([@b])
    assert upload.(@b, :b, @a) == %{"status" => "written"}
    assert [@a, @b, @c] |> missing.() |> Enum.map(& &1["sha"]) == [@c]

    repository = GitHistory.repository_id(user.account.id, @remote)

    assert GitHistory.commit_files(repository, @b) == [
             %{path: "README.md", git_blob_id: "r1"},
             %{path: "Sources/A.swift", git_blob_id: "a2"},
             %{path: "run.sh", git_blob_id: "s1"}
           ]

    # Its rows gone, as when it moves up its own ref, it is written again from its upload.
    stub(PublishCoverageWorker, :download, fn _key, path, _account, _limit -> File.write!(path, uploads.b) end)

    Repo.update_all(from(l in CommitListing, where: l.repository_id == ^repository and l.sha == @b),
      set: [changes_ref_id: nil, changes_position: nil, changes_expires_at: nil]
    )

    assert FileChanges.write(repository, @b) == :written
    assert repository |> GitHistory.commit_files(@b) |> Enum.map(& &1.git_blob_id) == ["r1", "a2", "s1"]

    # A released client asking for the listing finds it known.
    assert conn
           |> post(git_history_url(user, project, "/listings/missing"), %{repository_url: @remote, shas: [@b]})
           |> json_response(:ok) == %{"missing" => []}
  end

  describe "the combined endpoints" do
    setup do
      stub(Tuist.Storage, :generate_upload_url, fn key, _account -> "https://storage.test/" <> key end)
      stub(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)
      :ok
    end

    defp commit(sha, parents, minute), do: %{sha: sha, parents: parents, committed_at: "2026-09-01T00:0#{minute}:00Z"}

    defp stub_upload(key, data) do
      stub(PublishCoverageWorker, :download, fn ^key, path, _account, _limit ->
        File.write!(path, deflate(data))
      end)
    end

    test "take a new branch's commits and its head's files as a diff from a commit only the client's history reaches",
         %{conn: conn, user: user, project: project} do
      missing = fn body -> conn |> post(git_history_url(user, project, "/missing"), body) |> json_response(:ok) end
      upload = fn body -> conn |> post(git_history_url(user, project, ""), body) |> json_response(:ok) end

      assert %{"missing_commits" => [@a], "missing_files" => [%{"sha" => @a, "bases" => [], "storage_key" => key}]} =
               missing.(%{repository_url: @remote, shas: [@a], files_sha: @a})

      stub_upload(key, "100644 blob a1\tSources/A.swift\0" <> "100644 blob r1\tREADME.md\0")

      assert upload.(%{
               repository_url: @remote,
               object_format: "sha1",
               commits: [commit(@a, [], 0)],
               branch_heads: [%{branch: "main", sha: @a}],
               files: %{sha: @a, storage_key: key}
             }) == %{"files_status" => "written"}

      # @c and @b are new: the graph can't place @b through its parent, but
      # the history the client listed reaches @a.
      # A root commit is always reported missing: it has no parent edges.
      assert %{"missing_commits" => [@b, @c, @a], "missing_files" => [%{"bases" => [@a], "storage_key" => key}]} =
               missing.(%{repository_url: @remote, shas: [@b, @c, @a], files_sha: @b, parent_shas: [@c]})

      stub_upload(key, ":100644 100644 a1 a2 M\0Sources/A.swift\0")

      assert upload.(%{
               repository_url: @remote,
               object_format: "sha1",
               commits: [commit(@c, [@a], 1), commit(@b, [@c], 2)],
               branch_heads: [%{branch: "feature", sha: @b}],
               files: %{sha: @b, storage_key: key, base_sha: @a}
             }) == %{"files_status" => "written"}

      repository = GitHistory.repository_id(user.account.id, @remote)
      assert GitHistory.parents(repository, @b) == [@c]

      assert GitHistory.commit_files(repository, @b) == [
               %{path: "README.md", git_blob_id: "r1"},
               %{path: "Sources/A.swift", git_blob_id: "a2"}
             ]

      assert missing.(%{repository_url: @remote, shas: [@b, @c, @a], files_sha: @b}) == %{
               "missing_commits" => [@a],
               "missing_files" => [],
               "pending_files" => []
             }
    end

    test "store the commits but say nothing of files for a project that doesn't measure coverage", %{
      conn: conn,
      user: user
    } do
      project = ProjectsFixtures.project_fixture(account_id: user.account.id, build_system: :bazel)

      assert conn
             |> post(git_history_url(user, project, "/missing"), %{repository_url: @remote, shas: [@a], files_sha: @a})
             |> json_response(:ok) == %{"missing_commits" => [@a], "missing_files" => [], "pending_files" => []}

      body = %{
        repository_url: @remote,
        object_format: "sha1",
        commits: [commit(@a, [], 0)],
        files: %{sha: @a, storage_key: "#{user.account.name}/#{project.name}/runs/x/commit-files.deflate"}
      }

      assert conn |> post(git_history_url(user, project, ""), body) |> json_response(:ok) == %{}
      assert GitHistory.known?(GitHistory.repository_id(user.account.id, @remote), @a)
    end

    test "read a deflated body, as new clients send it", %{conn: conn, user: user, project: project} do
      body = deflate(JSON.encode!(%{repository_url: @remote, shas: [@a]}))

      assert conn
             |> put_req_header("content-encoding", "deflate")
             |> post(git_history_url(user, project, "/missing"), body)
             |> json_response(:ok) == %{"missing_commits" => [@a], "missing_files" => [], "pending_files" => []}
    end

    test "inflate a body past 1MB only for a request whose credential authenticates", %{user: user, project: project} do
      # Whitespace keeps the JSON valid while the body inflates past 1MB.
      body = deflate(JSON.encode!(%{repository_url: @remote, shas: [@a]}) <> String.duplicate(" ", 1_000_000))
      url = git_history_url(user, project, "/missing")
      {:ok, token, _} = Tuist.Guardian.encode_and_sign(user, %{}, token_type: "access_token")

      deflated_conn = fn authorization ->
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("content-encoding", "deflate")
        |> put_req_header("authorization", authorization)
      end

      assert "Bearer #{token}"
             |> deflated_conn.()
             |> post(url, body)
             |> json_response(:ok) == %{"missing_commits" => [@a], "missing_files" => [], "pending_files" => []}

      assert_error_sent(413, fn -> "Bearer not-a-credential" |> deflated_conn.() |> post(url, body) end)

      # An unclaimed anonymous agent registration can be minted without logging
      # in, so it must not earn the large-inflation privilege a real credential
      # does: the body is refused at the pre-authentication limit (TUIST-X1-05).
      {:ok, %{credential: anonymous_key}} =
        Tuist.Accounts.create_agent_registration(%{registration_type: :anonymous, requested_credential_type: :api_key})

      assert_error_sent(413, fn -> "Bearer #{anonymous_key}" |> deflated_conn.() |> post(url, body) end)
    end

    test "take at most the project's window of commits, in one request", %{conn: conn, user: user, project: project} do
      {:ok, project} = Projects.update_project(project, %{git_history_window_commits: 1})
      shas = [@a, @b]

      assert conn
             |> post(git_history_url(user, project, "/missing"), %{repository_url: @remote, shas: shas})
             |> json_response(:unprocessable_entity)

      body = %{repository_url: @remote, object_format: "sha1", commits: [commit(@a, [], 0), commit(@b, [@a], 1)]}
      assert conn |> post(git_history_url(user, project, ""), body) |> json_response(:unprocessable_entity)
      refute GitHistory.known?(GitHistory.repository_id(user.account.id, @remote), @a)

      assert conn
             |> post(git_history_url(user, project, "/missing"), %{repository_url: @remote, shas: [@a]})
             |> json_response(:ok)
    end

    test "store the commits even when the files' key isn't the project's", %{conn: conn, user: user, project: project} do
      body = %{
        repository_url: @remote,
        object_format: "sha1",
        commits: [commit(@a, [], 0)],
        files: %{sha: @a, storage_key: "other/project/runs/x/commit-files.deflate"}
      }

      assert %{"files_status" => "invalid"} =
               conn |> post(git_history_url(user, project, ""), body) |> json_response(:ok)

      assert GitHistory.known?(GitHistory.repository_id(user.account.id, @remote), @a)
    end
  end

  test "reports a diff whose write is queued as pending, neither missing nor known, and writes it on the next upload",
       %{conn: conn, user: user, project: project} do
    commits = fn commits, head ->
      body = %{
        repository_url: @remote,
        object_format: "sha1",
        commits: commits,
        branch_heads: [%{branch: "main", sha: head}]
      }

      assert conn |> post(git_history_url(user, project, "/commits"), body) |> response(:no_content)
    end

    commits.([%{sha: @a, parents: [], committed_at: "2026-09-01T00:00:00Z"}], @a)
    stub(Tuist.Storage, :generate_upload_url, fn key, _account -> "https://storage.test/" <> key end)
    stub(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)

    files_missing = fn shas ->
      conn
      |> post(git_history_url(user, project, "/files/missing"), %{repository_url: @remote, shas: shas})
      |> json_response(:ok)
    end

    upload = fn sha, data, base ->
      %{"missing" => [%{"storage_key" => key}]} = files_missing.([sha])

      stub(PublishCoverageWorker, :download, fn ^key, path, _account, _limit ->
        File.write!(path, deflate(data))
      end)

      body = Map.reject(%{repository_url: @remote, sha: sha, storage_key: key, base_sha: base}, &is_nil(elem(&1, 1)))
      conn |> post(git_history_url(user, project, "/files"), body) |> json_response(:ok)
    end

    assert upload.(@a, "100644 blob a1\tSources/A.swift\0", nil) == %{"status" => "written"}

    # The graph doesn't place the commit yet.
    assert upload.(@b, ":100644 100644 a1 a2 M\0Sources/A.swift\0", @a) == %{"status" => "queued"}
    assert files_missing.([@b]) == %{"missing" => [], "pending" => [@b]}

    # The job, or an upload once it is placed, writes it.
    commits.([%{sha: @b, parents: [@a], committed_at: "2026-09-01T00:01:00Z"}], @b)

    stub(PublishCoverageWorker, :download, fn _key, path, _account, _limit ->
      File.write!(path, deflate(""))
    end)

    key = "#{user.account.name}/#{project.name}/runs/#{UUIDv7.generate()}/commit-files.deflate"
    body = %{repository_url: @remote, sha: @b, storage_key: key, base_sha: @a}
    assert conn |> post(git_history_url(user, project, "/files"), body) |> json_response(:ok) == %{"status" => "written"}
    assert files_missing.([@b]) == %{"missing" => [], "pending" => []}
  end

  test "refuses an upload under a key it didn't give", %{conn: conn, user: user, project: project} do
    body = %{repository_url: @remote, sha: @a, storage_key: "other/project/runs/x/commit-files.deflate"}
    assert conn |> post(git_history_url(user, project, "/files"), body) |> json_response(:unprocessable_entity)
  end

  defp deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    compressed = IO.iodata_to_binary(:zlib.deflate(z, data, :finish))
    :zlib.close(z)
    compressed
  end

  test "rejects a SHA that is not a full commit id", %{conn: conn, user: user, project: project} do
    body = %{
      repository_url: @remote,
      object_format: "sha1",
      commits: [%{sha: String.duplicate("a", 300), parents: [], committed_at: "2026-09-01T00:00:00Z"}]
    }

    assert conn |> post(git_history_url(user, project, "/commits"), body) |> json_response(:bad_request)

    assert conn
           |> post(git_history_url(user, project, "/commits/missing"), %{repository_url: @remote, shas: ["abc123"]})
           |> json_response(:bad_request)
  end

  test "accepts SHA-256 commit ids", %{conn: conn, user: user, project: project} do
    sha = String.duplicate("d", 64)

    assert conn
           |> post(git_history_url(user, project, "/commits/missing"), %{repository_url: @remote, shas: [sha]})
           |> json_response(:ok) == %{"missing" => [sha]}
  end

  test "moves a branch only on a head seen no earlier than the one it holds", %{
    conn: conn,
    user: user,
    project: project
  } do
    commits = [
      %{sha: @a, parents: [], committed_at: "2026-09-01T00:00:00Z"},
      %{sha: @b, parents: [@a], committed_at: "2026-09-01T00:01:00Z"},
      %{sha: @c, parents: [@a], committed_at: "2026-09-01T00:02:00Z"}
    ]

    upload = fn sha, observed_at ->
      post(conn, git_history_url(user, project, "/commits"), %{
        repository_url: @remote,
        object_format: "sha1",
        commits: commits,
        branch_heads: [%{branch: "feature", sha: sha, observed_at: observed_at}]
      })
    end

    assert @b |> upload.("2026-09-01T10:00:00Z") |> response(:no_content)
    assert @c |> upload.("2026-09-01T11:00:00Z") |> response(:no_content)
    # b was force-pushed away; a late upload of what a job saw before is ignored.
    assert @b |> upload.("2026-09-01T10:00:00Z") |> response(:no_content)

    repository = GitHistory.repository_id(user.account.id, "git@github.com:acme/app.git")
    assert GitHistory.ref(repository, "feature").head_sha == @c
  end

  test "rejects more parents or branch heads than a commit upload may carry", %{
    conn: conn,
    user: user,
    project: project
  } do
    parents = for index <- 1..129, do: index |> Integer.to_string(16) |> String.pad_leading(40, "0")

    assert conn
           |> post(git_history_url(user, project, "/commits"), %{
             repository_url: @remote,
             object_format: "sha1",
             commits: [%{sha: @a, parents: parents, committed_at: "2026-09-01T00:00:00Z"}]
           })
           |> json_response(:bad_request)

    assert conn
           |> post(git_history_url(user, project, "/commits"), %{
             repository_url: @remote,
             object_format: "sha1",
             commits: [],
             branch_heads: for(index <- 1..101, do: %{branch: "branch-#{index}", sha: @a})
           })
           |> json_response(:bad_request)
  end

  test "rejects a remote that names no repository", %{conn: conn, user: user, project: project} do
    assert conn
           |> post(git_history_url(user, project, "/commits/missing"), %{repository_url: "not a remote", shas: [@a]})
           |> json_response(:bad_request)
  end

  test "refuses a user without access to the project", %{conn: conn, user: user} do
    other = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: other.account.id)

    conn = get(conn, "/api/projects/#{other.account.name}/#{project.name}/tests/git-history/settings")
    assert conn.status in [403, 404]
    refute user.account.id == other.account.id
  end
end
