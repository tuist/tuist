defmodule Tuist.VCSTest do
  use ExUnit.Case, async: false
  use TuistTestSupport.Cases.StubCase, billing: true
  use TuistTestSupport.Cases.DataCase
  use Mimic

  alias Tuist.Environment
  alias Tuist.GitHub
  alias Tuist.GitHub.Client
  alias Tuist.KeyValueStore
  alias Tuist.Tests
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.VCS
  alias Tuist.VCS.Comment
  alias Tuist.VCS.GitHubAppInstallation
  alias Tuist.VCS.Workers.CommentWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.BundlesFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.GradleFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures

  @default_headers [
    {"Accept", "application/vnd.github.v3+json"},
    {"Authorization", "token github_token"}
  ]

  @run_report_footer "\n<sub>Reported by [Tuist](https://tuist.dev), faster builds and reliable tests for Xcode, Gradle, Bazel, and more.</sub>\n"

  # GitHub's Markdown parser ignores code span delimiters of more than 80 backticks,
  # so a span can't be fenced around a run this long.
  @longest_fence String.duplicate("`", 80)

  setup do
    stub(GitHub.App, :get_installation_token, fn _installation_id, _opts ->
      {:ok, %{token: "github_token", expires_at: ~U[2024-04-30 10:30:31Z]}}
    end)

    stub(Environment, :github_app_client_id, fn -> "client_id" end)

    :ok
  end

  describe "ci_run_url/1" do
    test "returns GitHub Actions URL for github provider" do
      ci_metadata = %{
        ci_provider: "github",
        ci_run_id: "19683527895",
        ci_project_handle: "tuist/tuist"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://github.com/tuist/tuist/actions/runs/19683527895"
    end

    test "returns GitLab pipeline URL for gitlab provider with default host" do
      ci_metadata = %{
        ci_provider: "gitlab",
        ci_run_id: "987654321",
        ci_project_handle: "group/project"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://gitlab.com/group/project/-/pipelines/987654321"
    end

    test "returns GitLab pipeline URL for gitlab provider with custom host" do
      ci_metadata = %{
        ci_provider: "gitlab",
        ci_run_id: "987654321",
        ci_project_handle: "group/project",
        ci_host: "gitlab.example.com"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://gitlab.example.com/group/project/-/pipelines/987654321"
    end

    test "returns GitLab pipeline URL with default host when ci_host is empty string" do
      ci_metadata = %{
        ci_provider: "gitlab",
        ci_run_id: "987654321",
        ci_project_handle: "group/project",
        ci_host: ""
      }

      assert VCS.ci_run_url(ci_metadata) == "https://gitlab.com/group/project/-/pipelines/987654321"
    end

    test "returns Bitrise build URL for bitrise provider" do
      ci_metadata = %{
        ci_provider: "bitrise",
        ci_run_id: "abc123def",
        ci_project_handle: "ignored"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://app.bitrise.io/build/abc123def"
    end

    test "returns CircleCI pipeline URL for circleci provider" do
      ci_metadata = %{
        ci_provider: "circleci",
        ci_run_id: "12345",
        ci_project_handle: "tuist/tuist"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://app.circleci.com/jobs/github/tuist/tuist/12345"
    end

    test "returns Buildkite builds URL for buildkite provider" do
      ci_metadata = %{
        ci_provider: "buildkite",
        ci_run_id: "67890",
        ci_project_handle: "tuist/pipeline"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://buildkite.com/tuist/pipeline/builds/67890"
    end

    test "returns Codemagic build URL for codemagic provider" do
      ci_metadata = %{
        ci_provider: "codemagic",
        ci_run_id: "build-abc123",
        ci_project_handle: "app-id-123"
      }

      assert VCS.ci_run_url(ci_metadata) == "https://codemagic.io/app/app-id-123/build/build-abc123"
    end

    test "returns nil when ci_run_id is empty" do
      ci_metadata = %{
        ci_provider: "github",
        ci_run_id: "",
        ci_project_handle: "tuist/tuist"
      }

      assert VCS.ci_run_url(ci_metadata) == nil
    end
  end

  describe "get_run_report/1" do
    setup do
      project = ProjectsFixtures.project_fixture()

      params = %{
        project: project,
        git_ref: "refs/heads/reused",
        git_commit_sha: "1234567890abcdef",
        git_remote_url_origin: nil,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}/qr-code.svg" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test-runs/#{test_run.id}" end,
        build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end
      }

      %{project: project, params: params}
    end

    test "matches every result category by exact project and SHA independently of refs", %{
      project: project,
      params: params
    } do
      other_project = ProjectsFixtures.project_fixture()
      previous_sha = "abcdef1234567890"

      results =
        [
          {:branch, project, params.git_commit_sha, params.git_ref, "Branch"},
          {:head, project, params.git_commit_sha, "refs/pull/1/head", "Shared"},
          {:merge, project, params.git_commit_sha, "refs/pull/1/merge", "Merge"},
          {:previous_branch, project, previous_sha, params.git_ref, "Shared"},
          {:previous_pr, project, previous_sha, "refs/pull/1/head", "Stale"},
          {:other_project, other_project, params.git_commit_sha, params.git_ref, "Other"}
        ]
        |> Enum.with_index()
        |> Enum.map(fn {{key, result_project, sha, ref, name}, index} ->
          # Nonmatching results are newer, including a reused name on the old commit.
          inserted_at = NaiveDateTime.add(~N[2024-04-30 01:00:00], index)

          attrs = [
            project_id: result_project.id,
            account_id: result_project.account_id,
            git_commit_sha: sha,
            git_ref: ref,
            inserted_at: inserted_at
          ]

          preview =
            AppBuildsFixtures.preview_fixture([project: result_project, display_name: name] ++ attrs)

          {:ok, xcode_test} =
            RunsFixtures.test_fixture([scheme: "#{name} Xcode", test_modules: []] ++ attrs)

          {:ok, gradle_test} =
            RunsFixtures.test_fixture([scheme: "#{name} Gradle", build_system: "gradle", test_modules: []] ++ attrs)

          {:ok, xcode_build} = RunsFixtures.build_fixture([scheme: name] ++ attrs)
          gradle_build_id = GradleFixtures.build_fixture([root_project_name: name] ++ attrs)

          bundle =
            BundlesFixtures.bundle_fixture(
              [project: result_project, name: name, git_branch: "reused"] ++
                Keyword.put(attrs, :inserted_at, DateTime.from_naive!(inserted_at, "Etc/UTC"))
            )

          urls = [
            "https://tuist.dev/previews/#{preview.id}",
            "https://tuist.dev/test-runs/#{xcode_test.id}",
            "https://tuist.dev/test-runs/#{gradle_test.id}",
            "https://tuist.dev/build-runs/#{xcode_build.id}",
            "https://tuist.dev/build-runs/#{gradle_build_id}",
            "https://tuist.dev/bundles/#{bundle.id}"
          ]

          {key, urls}
        end)

      body = VCS.get_run_report(params)

      for {key, urls} <- results, url <- urls do
        if key in [:branch, :head, :merge] do
          assert body =~ "](#{url})"
        else
          refute body =~ "](#{url})"
        end
      end

      for heading <- ["#### Previews 📦", "#### Tests 🧪", "#### Builds 🔨", "#### Bundles 🧰"] do
        assert body =~ heading
      end

      assert body =~ "`123456789`"
      refute body =~ "/commit/"
      refute body =~ previous_sha

      repository_url = "https://github.com/tuist/tuist"
      commit_link = "[123456789](#{repository_url}/commit/#{params.git_commit_sha})"

      assert VCS.get_run_report(%{params | git_remote_url_origin: repository_url}) ==
               String.replace(body, "`123456789`", commit_link)

      assert VCS.get_run_report(Map.delete(params, :git_ref)) == body
      assert VCS.get_run_report(%{params | git_commit_sha: "no-results-for-this-commit"}) == nil

      # Without a SHA, retain PR head/merge aggregation. Non-Xcode tests keep
      # their existing latest-commit roll-up rather than mixing commits.
      ref_params = params |> Map.delete(:git_commit_sha) |> Map.put(:git_ref, "refs/pull/1/merge")
      ref_body = VCS.get_run_report(ref_params)

      for {key, urls} <- results, {url, index} <- Enum.with_index(urls) do
        if key in [:head, :merge, :previous_pr] and (index != 2 or key == :previous_pr) do
          assert ref_body =~ "](#{url})"
        else
          refute ref_body =~ "](#{url})"
        end
      end

      assert VCS.get_run_report(Map.put(ref_params, :git_commit_sha, nil)) == ref_body
    end

    test "includes only matching failed and flaky tests without requiring a connected repository", %{
      project: project,
      params: params
    } do
      for {name, sha, ref, inserted_at} <- [
            {"current", params.git_commit_sha, "refs/pull/2/head", ~N[2024-04-30 01:00:00]},
            {"previous", "abcdef1234567890", params.git_ref, ~N[2024-04-30 02:00:00]}
          ] do
        {:ok, test_run} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_ref: ref,
            git_commit_sha: sha,
            inserted_at: inserted_at,
            scheme: "ReportTests",
            status: "failure",
            test_modules: []
          )

        failed_run =
          RunsFixtures.test_case_run_fixture(
            project_id: project.id,
            test_run_id: test_run.id,
            name: "failed_#{name}",
            status: "failure"
          )

        RunsFixtures.test_case_failure_fixture(
          test_case_run_id: failed_run.id,
          message: "expected true",
          path: "Tests/ReportTests.swift",
          line_number: 42
        )

        RunsFixtures.test_case_run_fixture(
          project_id: project.id,
          test_run_id: test_run.id,
          name: "flaky_#{name}",
          status: "success",
          is_flaky: true
        )
      end

      body = VCS.get_run_report(params)

      assert body =~ "#### Failed Tests ❌"
      assert body =~ "failed_current"
      assert body =~ "`Tests/ReportTests.swift:42`: `expected true`"
      assert body =~ "#### Flaky Tests ⚠️"
      assert body =~ "flaky_current"
      refute body =~ "failed_previous"
      refute body =~ "flaky_previous"
      refute body =~ "/commit/"
      refute body =~ "github.com"
    end

    test "shows build, Gradle, bundle and preview names literally, without links or mentions", %{
      project: project,
      params: params
    } do
      attrs = [
        project_id: project.id,
        account_id: project.account_id,
        git_commit_sha: params.git_commit_sha,
        git_ref: "refs/pull/7/head"
      ]

      injection = fn field ->
        "#{field} | x](https://evil.example/#{field}) @org/team **re-authorize** #{@longest_fence} <img src=x>\r\n\n[y](//evil.example) `"
      end

      readable = "My App_v2.0-beta 🚀"

      for name <- [injection.("scheme"), readable], do: RunsFixtures.build_fixture([scheme: name] ++ attrs)

      for {name, tasks} <- [
            {injection.("root"), [":app:a", injection.("task"), "`"]},
            {readable, [":app:assembleDebug", "--info"]}
          ],
          do: GradleFixtures.build_fixture([root_project_name: name, requested_tasks: tasks] ++ attrs)

      for name <- [injection.("bundle"), readable] do
        BundlesFixtures.bundle_fixture(
          project: project,
          name: name,
          git_commit_sha: params.git_commit_sha,
          git_ref: "refs/pull/7/head"
        )
      end

      for name <- [injection.("preview"), readable],
          do: AppBuildsFixtures.preview_fixture([project: project, display_name: name] ++ attrs)

      html = params |> VCS.get_run_report() |> render_comment()

      assert_only_tuist_markup(html)

      # The names are still shown, in their own cell and linked to Tuist.
      for field <- ["scheme", "root", "bundle", "preview"] do
        assert html =~ ~r{<td[^>]*><a href="https://tuist.dev/[^"]*"><code>#{field} \| x\]\([^<]*</code></a></td>}
      end

      assert html =~ ~r{<td[^>]*><code>:app:a task \| x\]\([^<]*</code></td>}
      assert length(Regex.scan(~r{"><code>My App_v2.0-beta 🚀</code></a></td>}, html)) == 4
      assert html =~ "<code>:app:assembleDebug --info</code>"
    end

    test "returns nil when there are no results", %{params: params} do
      assert VCS.get_run_report(params) == nil
      assert VCS.get_run_report(Map.delete(params, :git_commit_sha)) == nil
    end
  end

  describe "contents_refused?/1" do
    setup do
      %{
        project:
          ProjectsFixtures.project_fixture(
            default_branch: "main",
            vcs_connection: [repository_full_handle: "tuist/app"]
          )
      }
    end

    test "is true when the App lacks the permission to read the repository's contents", %{project: project} do
      stub(Req, :get, fn opts ->
        assert opts[:url] == "https://api.github.com/repos/tuist/app/git/matching-refs/heads/main"
        {:ok, %Req.Response{status: 403, body: %{"message" => "Resource not accessible by integration"}}}
      end)

      assert VCS.contents_refused?(project)
    end

    test "is false when GitHub answers, or fails for another reason", %{project: project} do
      for response <- [
            %Req.Response{status: 200, body: []},
            %Req.Response{status: 403, body: %{"message" => "You have exceeded a secondary rate limit"}},
            %Req.Response{status: 403, body: %{"message" => "The organization has an IP allow list enabled"}},
            %Req.Response{status: 404, body: %{"message" => "Not Found"}}
          ] do
        stub(Req, :get, fn _opts -> {:ok, response} end)
        refute VCS.contents_refused?(project)
      end
    end

    test "asks nothing of GitHub for a project that isn't connected to it" do
      reject(&Req.get/1)
      refute VCS.contents_refused?(ProjectsFixtures.project_fixture())
    end
  end

  describe "post_vcs_pull_request_comment/1 coverage" do
    setup do
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          default_branch: "main",
          vcs_connection: [repository_full_handle: "tuist/app", provider: :github]
        )

      CoverageFixtures.seed_history(
        account,
        [
          CoverageFixtures.commit("0ba5e", [], 0),
          CoverageFixtures.commit("ba5e", ["0ba5e"], 1),
          CoverageFixtures.commit("first", ["ba5e"], 2),
          CoverageFixtures.commit("bead", ["first"], 3)
        ],
        branch_heads: [main: "ba5e"]
      )

      test_pid = self()
      stub(Environment, :github_app_configured?, fn -> true end)
      stub(Client, :get_comments, fn _ -> {:ok, []} end)
      stub(Client, :compare_commits, fn _ -> {:error, "Unexpected status code: 404"} end)

      stub(Client, :create_comment, fn %{body: body} ->
        send(test_pid, {:comment, body})
        {:ok, %{}}
      end)

      post = fn git_commit_sha ->
        VCS.post_vcs_pull_request_comment(%{
          project: project,
          git_ref: "refs/pull/7/merge",
          git_commit_sha: git_commit_sha,
          git_remote_url_origin: "https://github.com/tuist/app",
          preview_url: fn _ -> "" end,
          preview_qr_code_url: fn _ -> "" end,
          test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test-runs/#{test_run.id}" end,
          build_url: fn _ -> "" end,
          bundle_url: fn _ -> "" end,
          coverage_url: fn
            %{project: project, pull_request_number: number} when is_integer(number) ->
              "https://tuist.dev/#{project.account.name}/#{project.name}/tests/coverage/pulls/#{number}"

            %{project: project, sha: sha} ->
              "https://tuist.dev/#{project.account.name}/#{project.name}/tests/coverage/commits/#{sha}"
          end
        })

        assert_receive {:comment, body}

        body
        |> String.split("#### Coverage ☂️")
        |> Enum.at(1)
        |> String.split(["####", "<sub>Reported by"])
        |> hd()
        |> String.trim()
      end

      %{account: account, project: project, post: post}
    end

    test "reports the pull request's latest commit against the nearest complete ancestor of its base once complete", %{
      account: account,
      project: project,
      post: post
    } do
      in_target = &CoverageFixtures.file(&1, &2, targets: [&3])

      pull_request_run = fn sha ->
        %{
          git_commit_sha: sha,
          git_branch: "feature",
          git_ref: "refs/pull/7/merge",
          is_pull_request: true,
          pull_request_number: 7,
          base_branch: "main",
          merge_base_sha: "ba5e"
        }
      end

      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          in_target.("Sources/Core.swift", [1, 0, 0, 0], "Core"),
          in_target.("Sources/UI.swift", [1, 1], "UI"),
          in_target.("Sources/Kit.swift", [1, 0], "Kit")
        ],
        %{git_commit_sha: "0ba5e"}
      )

      Commits.signal_complete(project, "0ba5e")

      CoverageFixtures.run_with_coverage(
        project,
        account,
        [in_target.("Sources/Core.swift", [0, 0, 0, 0], "Core"), in_target.("Sources/UI.swift", [1, 1], "UI")],
        pull_request_run.("first")
      )

      Commits.signal_complete(project, "first")

      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          in_target.("Sources/Core.swift", [1, 1, 1, 0], "Core"),
          in_target.("Sources/UI.swift", [1, 1], "UI"),
          in_target.("Sources/Kit.swift", [1, 0], "Kit"),
          in_target.("Sources/Search.swift", [1, 0], "Search")
        ],
        pull_request_run.("bead")
      )

      commit = &"[#{String.slice(&1, 0, 9)}](https://github.com/tuist/app/commit/#{&1})"

      in_progress = post.("bead")
      assert in_progress =~ "Coverage for #{commit.("bead")} is still being collected"
      assert in_progress =~ "[View coverage](https://tuist.dev/#{account.name}/#{project.name}/tests/coverage/pulls/7)"

      Commits.signal_complete(project, "bead")

      # Queued for the earlier commit, whose build finished last: the section
      # still reports the latest commit, and names it.
      assert post.("first") ==
               String.trim("""
               | | Coverage | Δ | Covered lines |
               | - | - | - | - |
               | Total | **70.0%** | `+20.0%` | 7 of 10 |

               Coverage at #{commit.("bead")}. Compared with [0ba5e](https://tuist.dev/#{account.name}/#{project.name}/tests/coverage/commits/0ba5e), the nearest ancestor of the base commit #{commit.("ba5e")} with complete coverage (1 commit earlier). [View coverage](https://tuist.dev/#{account.name}/#{project.name}/tests/coverage/pulls/7)

               | Module | Coverage | Δ |
               | - | - | - |
               | `Core` | 75.0% | `+50.0%` |
               | `Search` | 50.0% | — |

               <sub>2 modules unchanged.</sub>

               <details>
               <summary>Files whose coverage changed most</summary>

               | File | Coverage | Δ |
               | - | - | - |
               | `Sources/Core.swift` | 75.0% | `+50.0%` |

               </details>
               """)
    end

    test "reports the coverage of the lines the pull request changed, from its base", %{
      account: account,
      project: project,
      post: post
    } do
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [
          CoverageFixtures.file("Sources/Core.swift", [1, 0, 0, 1, 0, 0, 1], targets: ["Core"]),
          CoverageFixtures.file("Sources/Kit.swift", [1, 1], targets: ["Kit"]),
          CoverageFixtures.file("Sources/Other.swift", [1, 0], targets: ["Other"])
        ],
        %{
          git_commit_sha: "bead",
          git_ref: "refs/pull/7/merge",
          is_pull_request: true,
          pull_request_number: 7,
          base_branch: "main",
          merge_base_sha: "ba5e"
        }
      )

      Commits.signal_complete(project, "bead")

      expect(Client, :compare_commits, fn %{repository_full_handle: "tuist/app", base: "ba5e", head: "bead"} ->
        {:ok,
         %{
           "files" => [
             %{
               "filename" => "Sources/Core.swift",
               "status" => "modified",
               "changes" => 7,
               "patch" => "@@ -1,3 +1,7 @@\n a\n-b\n+b2\n+c\n+d\n+e\n+f\n g"
             },
             %{
               "filename" => "Sources/Kit.swift",
               "status" => "modified",
               "changes" => 1,
               "patch" => "@@ -2 +2 @@\n-x\n+y"
             },
             %{"filename" => "Sources/Gone.swift", "status" => "removed", "changes" => 3}
           ]
         }}
      end)

      comment = post.("bead")

      # Core's lines 2-6 changed and only line 4 ran; Kit's line 2 changed and ran.
      # The removed file has nothing left to cover.
      assert comment =~ "| Patch | **33.3%** | | 2 of 6 changed |"

      assert comment =~
               String.trim("""
               <summary>Changed lines no test covers</summary>

               | File | Patch | Missing lines |
               | - | - | - |
               | `Sources/Core.swift` | 20.0% | 2-3, 5-6 |
               """)

      # Each module's share of the changed lines; Other's lines didn't change.
      assert comment =~
               String.trim("""
               | Module | Coverage | Δ | Patch |
               | - | - | - | - |
               | `Core` | 42.9% | — | 20.0% (1/5) |
               | `Other` | 50.0% | — | — |
               | `Kit` | 100.0% | — | 100.0% (1/1) |
               """)

      # The diff's line numbers are cached: a second comment asks GitHub nothing.
      assert post.("bead") =~ "| Patch | **33.3%** |"
    end

    test "shows module names and file paths literally, without links or mentions", %{
      account: account,
      project: project,
      post: post
    } do
      injection = fn field ->
        "#{field} | ` x](https://evil.example/#{field}) [z](https://evil.example/#{field}) @org/team **re-authorize** #{@longest_fence}\r\r[y](//evil.example)\n\n[y](//evil.example)"
      end

      module = injection.("module")
      path = injection.("path")

      run = fn sha, counts, attrs ->
        files = [
          CoverageFixtures.file(path, counts, targets: [module]),
          CoverageFixtures.file("Sources/Kit.swift", [1, 1], targets: ["Kit"])
        ]

        CoverageFixtures.run_with_coverage(project, account, files, Map.put(attrs, :git_commit_sha, sha))
        Commits.signal_complete(project, sha)
      end

      run.("ba5e", [1, 1, 1, 1], %{})

      run.("bead", [1, 0, 0, 0], %{
        git_branch: "feature",
        git_ref: "refs/pull/7/merge",
        is_pull_request: true,
        pull_request_number: 7,
        base_branch: "main",
        merge_base_sha: "ba5e"
      })

      {:ok, _policy} = Gates.update_policy(project, %{enabled: true})
      {:ok, _rule} = Gates.create_rule(project, %{module: module, total_minimum_fail: 80.0})

      stub(Client, :compare_commits, fn _ ->
        patch = "@@ -1,4 +1,4 @@\n-a\n-b\n-c\n-d\n+a\n+b\n+c\n+d"
        {:ok, %{"files" => [%{"filename" => path, "status" => "modified", "changes" => 8, "patch" => patch}]}}
      end)

      comment = post.("bead")

      for section <- ["**Coverage rules**", "Changed lines no test covers", "Files whose coverage changed most"],
          do: assert(comment =~ section)

      html = render_comment(comment)
      assert_only_tuist_markup(html)

      # Each table keeps its columns.
      assert html =~ ~r{<td><code>module \| ` x\]\([^<]*</code></td>\s*<td>25.0%</td>}
      assert html =~ ~r{<td><code>path \| ` x\]\([^<]*</code></td>\s*<td>25.0%</td>\s*<td>2-4</td>}
      assert html =~ ~r{<td><code>path \| ` x\]\([^<]*</code></td>\s*<td>25.0%</td>\s*<td><code>-75.0%</code></td>}
      assert html =~ ~r{<td>Minimum coverage</td>\s*<td><code>[^<]*</code></td>\s*<td>25.0%, below 80.0%</td>}
    end

    test "counts a scheme only a checkout with uncommitted changes ran", %{account: account, project: project, post: post} do
      run = %{
        git_commit_sha: "bead",
        git_ref: "refs/pull/7/merge",
        is_pull_request: true,
        pull_request_number: 7,
        base_branch: "main"
      }

      CoverageFixtures.run_with_coverage(project, account, [CoverageFixtures.file("Sources/Core.swift", [1, 0])], run)

      # The UI scheme only ran on a checkout with uncommitted changes.
      CoverageFixtures.run_with_coverage(
        project,
        account,
        [CoverageFixtures.file("Sources/UI.swift", [1, 1])],
        Map.merge(run, %{scheme: "UI", git_dirty: true})
      )

      Commits.signal_complete(project, "bead")

      comment = post.("bead")
      assert comment =~ "**75.0%**"
      refute comment =~ "is incomplete"
    end
  end

  describe "post_vcs_pull_request_comment/1" do
    @git_ref "refs/pull/1/merge"
    @git_remote_url_origin "https://github.com/tuist/tuist"
    @git_commit_sha "1234567890"

    test "unsigned reports cannot replace authenticated schemes or latest commits in PR comments" do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/tuist", provider: :github])

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "TrustedApp",
          duration: 1000,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: DateTime.add(DateTime.utc_now(), -1, :minute)
        )

      {:ok, _} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "TrustedApp",
          duration: 9_000_000,
          status: "failure",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          submission_auth: "network_trusted"
        )

      gradle_id =
        GradleFixtures.build_fixture(
          project_id: project.id,
          account_id: project.account_id,
          root_project_name: "TrustedGradle",
          status: "success",
          duration_ms: 1000,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second) |> NaiveDateTime.add(-60)
        )

      GradleFixtures.build_fixture(
        project_id: project.id,
        account_id: project.account_id,
        root_project_name: "TrustedGradle",
        status: "failure",
        duration_ms: 9_000_000,
        git_ref: @git_ref,
        git_commit_sha: "unsigned-commit",
        submission_auth: "network_trusted"
      )

      for system <- ["xcode", "gradle", "bazel", "mix", "cargo"] do
        RunsFixtures.test_fixture(
          project_id: project.id,
          scheme: "Trusted-#{system}",
          build_system: system,
          status: "success",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha
        )

        RunsFixtures.test_fixture(
          project_id: project.id,
          scheme: "Forged-#{system}",
          build_system: system,
          status: "failure",
          git_ref: @git_ref,
          git_commit_sha: "unsigned-commit",
          submission_auth: "network_trusted"
        )
      end

      Tuist.Tests.Test.Buffer.flush()
      stub(Req, :get, fn _ -> {:ok, %Req.Response{status: 200, body: []}} end)

      expect(Req, :post, fn opts ->
        body = opts[:json].body
        assert body =~ "builds/#{build.id}"
        assert body =~ "builds/#{gradle_id}"
        assert body =~ "Trusted-xcode"
        refute body =~ "Forged-"
        refute body =~ "unsigned-commit"
        refute body =~ "9000.0s"
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test} -> "tests/#{test.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn %{build: build} -> "builds/#{build.id}" end
      })
    end

    setup do
      stub(Environment, :github_app_client_id, fn -> "client_id" end)
      stub(Environment, :github_app_configured?, fn -> true end)
      :ok
    end

    test "creates a comment with a full report" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "dev.tuist.app",
          version: "1.0.0",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _app_build_one =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_one,
          project: project,
          display_name: "App"
        )

      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "dev.tuist.app",
          version: "1.0.1",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 02:00:00]
        )

      _app_build_two =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_two,
          project: project,
          display_name: "App"
        )

      preview_three =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "WatchApp",
          bundle_identifier: "dev.tuist.watchapp",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 01:00:00]
        )

      _app_build_three =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_three,
          project: project,
          display_name: "WatchApp"
        )

      {:ok, test_run_one} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          status: "success",
          scheme: "test",
          duration: 0,
          macos_version: "11.2.3",
          xcode_version: "12.4",
          is_ci: false,
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: []
        })

      _test_command_event_one =
        CommandEventsFixtures.command_event_fixture(
          name: "test",
          git_ref: @git_ref,
          project_id: project.id,
          command_arguments: ["test"],
          git_commit_sha: @git_commit_sha,
          created_at: ~N[2024-04-30 03:00:00],
          test_run_id: test_run_one.id
        )

      {:ok, test_run_two_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          cacheable_tasks_count: 10,
          cacheable_task_local_hits_count: 6,
          cacheable_task_remote_hits_count: 2
        )

      {:ok, test_run_two} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          build_run_id: test_run_two_build.id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          status: "failure",
          scheme: "test App",
          duration: 1000,
          macos_version: "11.2.3",
          xcode_version: "12.4",
          is_ci: false,
          ran_at: ~N[2024-04-30 04:00:00],
          test_modules: [
            %{
              name: "AppTests",
              status: "failure",
              duration: 1000,
              test_suites: [
                %{
                  name: "AppSuite",
                  status: "failure",
                  duration: 1000
                }
              ],
              test_cases: [
                %{name: "test1", test_suite_name: "AppSuite", status: "success", duration: 250},
                %{name: "test2", test_suite_name: "AppSuite", status: "success", duration: 250},
                %{name: "test3", test_suite_name: "AppSuite", status: "success", duration: 250},
                %{
                  name: "test4",
                  test_suite_name: "AppSuite",
                  status: "failure",
                  duration: 250,
                  failures: [
                    %{
                      message: ~s{XCTAssertEqual failed: ("snapshot") is not equal to ("expected")},
                      path: "Tests/AppTests/SnapshotTests.swift",
                      line_number: 42,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      _test_command_event_two =
        CommandEventsFixtures.command_event_fixture(
          name: "test",
          git_ref: @git_ref,
          project_id: project.id,
          command_arguments: ["test App"],
          git_commit_sha: @git_commit_sha,
          created_at: ~N[2024-04-30 04:00:00],
          cacheable_targets: ["A", "B", "C", "D"],
          local_cache_target_hits: ["A"],
          remote_cache_target_hits: ["C"],
          test_targets: ["ATests", "BTests", "CTests", "DTests"],
          local_test_target_hits: ["ATests", "BTests"],
          remote_test_target_hits: [],
          status: "failure",
          test_run_id: test_run_two.id
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      {[failed_test_case_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test_run_two.id},
            %{field: :status, op: :==, value: "failure"}
          ],
          page: 1,
          page_size: 10
        })

      failed_test_case_id = failed_test_case_run.test_case_id

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Previews 📦

        | App | Commit |
        | - | - |
        | [`App`](https://tuist.dev/previews/#{preview_one.id}) | #{commit_link} |
        | [`WatchApp`](https://tuist.dev/previews/#{preview_three.id}) | #{commit_link} |


        #### Tests 🧪

        | Scheme | Status | Module cache hit rate | Xcode cache hit rate | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run_one.id}) | ✅ | - | - | 0 | #{commit_link} |
        | [`test App`](https://tuist.dev/test_runs/#{test_run_two.id}) | ❌ | 50 % | 80 % | 1/3 | #{commit_link} |


        #### Failed Tests ❌

        - **`test App`**: 1 failed test ([View all](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run_two.id}?tab=failures))

        - [**`test4`**](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{failed_test_case_id}) · `AppTests` · `AppSuite`\\
        [`Tests/AppTests/SnapshotTests.swift:42`](https://github.com/tuist/tuist/blob/#{@git_commit_sha}/Tests/AppTests/SnapshotTests.swift#L42): `XCTAssertEqual failed: ("snapshot") is not equal to ("expected")`

        """

      stub(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with ipa previews" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "dev.tuist.app",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      # Create an IPA app build for the group
      _app_build_one =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_one,
          project: project,
          display_name: "App",
          type: :ipa
        )

      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "WatchApp",
          bundle_identifier: "dev.tuist.watchapp",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 01:00:00]
        )

      _app_build_two =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_two,
          project: project,
          display_name: "WatchApp"
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Previews 📦

        | App | Commit | Open on device |
        | - | - | - |
        | [`App`](https://tuist.dev/previews/#{preview_one.id}) | #{commit_link} | <img width=100px src="https://tuist.dev/#{project.name}/previews/#{preview_one.id}/qr-code.svg" /> |
        | [`WatchApp`](https://tuist.dev/previews/#{preview_two.id}) | #{commit_link} | |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview, project: project} ->
          "https://tuist.dev/#{project.name}/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with a run command for command-line previews" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      cli_preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "tuist",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _cli_build =
        AppBuildsFixtures.app_build_fixture(
          preview: cli_preview,
          type: :executable,
          supported_platforms: [:macos]
        )

      app_preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 01:00:00]
        )

      _app_build = AppBuildsFixtures.app_build_fixture(preview: app_preview)

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Previews 📦

        | App | Commit |
        | - | - |
        | [`App`](https://tuist.dev/previews/#{app_preview.id}) | #{commit_link} |
        | [`tuist`](https://tuist.dev/previews/#{cli_preview.id})<br/>`tuist run https://tuist.dev/previews/#{cli_preview.id}` | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment when a preview has no commit SHA" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: nil,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Previews 📦

        | App | Commit |
        | - | - |
        | [`App`](https://tuist.dev/previews/#{preview.id}) |  |

        """

      expect(Req, :post, fn opts ->
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment when a bundle has no commit SHA" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      bundle =
        BundlesFixtures.bundle_fixture(
          project: project,
          install_size: 1000,
          download_size: 3000,
          git_branch: "feat/my-feature",
          git_ref: @git_ref,
          git_commit_sha: nil,
          inserted_at: ~U[2024-01-01 05:00:00Z]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Bundles 🧰

        | Bundle | Commit | Install size | Download size |
        | - | - | - | - |
        | [`App`](https://tuist.dev/bundles/#{bundle.id}) |  | <div align=\"center\">1.0 KB</div> | <div align=\"center\">3.0 KB</div> |

        """

      expect(Req, :post, fn opts ->
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment when full handle and provider is the same but url is different" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      expect(Client, :get_comments, fn _ -> {:ok, []} end)

      expect(Client, :create_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           issue_id: 1,
                                           body: _
                                         } ->
        {:ok, %{}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: "https://tuist@github.com/tuist/tuist",
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment when full handle and provider is the same and the origin is using SSH" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      expect(Client, :get_comments, fn _ -> {:ok, []} end)

      expect(Client, :create_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           issue_id: 1,
                                           body: _
                                         } ->
        {:ok, %{}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: "git@github.com:tuist/tuist.git",
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "updates a comment if one already exists" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: "1234567890"
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      expect(Client, :get_comments, fn _ ->
        {:ok,
         [
           %Comment{
             id: 1,
             client_id: "client_id",
             body: "### 🛠️ Tuist Run Report 🛠️\n\nSome existing content"
           }
         ]}
      end)

      stub(Req, :patch, fn opts ->
        assert opts[:finch] == Tuist.Finch

        assert opts[:headers] == [
                 {"Accept", "application/vnd.github.v3+json"},
                 {"Authorization", "token github_token"}
               ]

        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/comments/1"
        assert Map.has_key?(opts[:json], :body)

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when there is nothing to report" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      expect(Client, :get_comments, fn _ -> {:ok, []} end)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a new comment when existing comment has same client_id but is not a Tuist Run Report" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: @git_ref,
          git_commit_sha: "1234567890"
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      # Mock existing comment with same client_id but different content (not a Tuist Run Report)
      expect(Client, :get_comments, fn _ ->
        {:ok,
         [
           %Comment{
             id: 1,
             client_id: "client_id",
             body: "This is a different comment from the Tuist bot"
           }
         ]}
      end)

      expect(Client, :create_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           issue_id: 1,
                                           body: body
                                         } ->
        assert String.starts_with?(body, "### 🛠️ Tuist Run Report 🛠️")
        {:ok, %{id: 2}}
      end)

      reject(Client, :update_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the GitHub app is not configured" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      stub(Environment, :github_app_configured?, fn -> false end)
      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the git ref is not a pull request" do
      # Given
      project = ProjectsFixtures.project_fixture()

      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: "tags/1.0.0",
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the git ref is nil" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_ref: nil,
        git_commit_sha: @git_commit_sha,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the git ref is missing" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_ref: "",
        git_commit_sha: @git_commit_sha,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the git remote url origin is missing" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_remote_url_origin: nil,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not create a comment when the git remote url origin has a different handle" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/different-handle",
            provider: :github
          ]
        )

      reject(Client, :get_comments, 1)
      reject(Client, :create_comment, 1)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_remote_url_origin: @git_remote_url_origin,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with bundles" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      BundlesFixtures.bundle_fixture(
        project: project,
        install_size: 2000,
        download_size: 2000,
        git_branch: "main",
        inserted_at: ~U[2024-01-01 03:00:00Z]
      )

      BundlesFixtures.bundle_fixture(
        project: project,
        install_size: 1000,
        download_size: 3000,
        git_branch: "feat/my-feature",
        inserted_at: ~U[2024-01-01 04:00:00Z]
      )

      # An older bundle for the same PR ref + app name (on the feature
      # branch, not main, so it doesn't displace the main-branch
      # baseline used to compute size deviation). The comment must only
      # render the newest "App" row — CH `DISTINCT` runs before
      # `ORDER BY`, so a naive query would surface this stale 999-byte
      # row instead of the 1000-byte one below.
      BundlesFixtures.bundle_fixture(
        project: project,
        install_size: 999,
        download_size: 999,
        git_branch: "feat/my-feature",
        git_ref: @git_ref,
        git_commit_sha: @git_commit_sha,
        inserted_at: ~U[2024-01-01 04:30:00Z]
      )

      bundle_ios_app =
        BundlesFixtures.bundle_fixture(
          project: project,
          install_size: 1000,
          download_size: 3000,
          git_branch: "feat/my-feature",
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~U[2024-01-01 05:00:00Z]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Bundles 🧰

        | Bundle | Commit | Install size | Download size |
        | - | - | - | - |
        | [`App`](https://tuist.dev/bundles/#{bundle_ios_app.id}) | #{commit_link} | <div align=\"center\">1.0 KB<br/>`Δ -1.0 KB (-50.00%)`</div> | <div align=\"center\">3.0 KB<br/>`Δ +1.0 KB (+50.00%)`</div> |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        command_name: "bundle",
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with builds" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, build_run} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "MyApp",
          status: "success",
          duration: 45_000,
          category: "clean",
          xcode_version: "15.0",
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Builds 🔨

        | Scheme | Status | Duration | Commit |
        |:-:|:-:|:-:|:-:|
        | [`MyApp`](https://tuist.dev/build-runs/#{build_run.id}) | ✅ | 45.0s | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn _ -> "" end,
        build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end
      })
    end

    test "excludes processing builds from the comment" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, _processing_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "MyApp",
          status: "processing",
          duration: 0,
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      {:ok, _failed_processing_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "OtherApp",
          status: "failed_processing",
          duration: 0,
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      reject(&Req.post/1)

      # When / Then — no comment is posted because there is no reportable data
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "includes only finished builds and excludes processing builds from the comment" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, finished_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "MyApp",
          status: "success",
          duration: 45_000,
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      {:ok, _processing_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "OtherApp",
          status: "processing",
          duration: 0,
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Builds 🔨

        | Scheme | Status | Duration | Commit |
        |:-:|:-:|:-:|:-:|
        | [`MyApp`](https://tuist.dev/build-runs/#{finished_build.id}) | ✅ | 45.0s | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn _ -> "" end,
        build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end
      })
    end

    test "keeps distinct Gradle invocations and only the latest retry of each" do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/tuist", provider: :github])

      [outdated, guard_build, retried] =
        for {tasks, status, inserted_at} <- [
              {[":app:assemble", ":lib:assemble"], "failure", ~N[2026-10-27 10:00:00]},
              {[":app:dependencyGuard"], "failure", ~N[2026-10-27 10:01:00]},
              {[":lib:assemble", ":app:assemble"], "success", ~N[2026-10-27 10:02:00]}
            ] do
          GradleFixtures.build_fixture(
            project_id: project.id,
            account_id: project.account_id,
            root_project_name: "Android-Merchant",
            requested_tasks: tasks,
            status: status,
            git_commit_sha: @git_commit_sha,
            git_ref: @git_ref,
            inserted_at: inserted_at
          )
        end

      expect(Client, :get_comments, fn _ -> {:ok, []} end)

      expect(Client, :create_comment, fn %{body: body} ->
        assert body =~ "https://tuist.dev/build-runs/#{guard_build}"
        assert body =~ "https://tuist.dev/build-runs/#{retried}"
        refute body =~ "https://tuist.dev/build-runs/#{outdated}"
        assert body =~ ":app:dependencyGuard"
        assert body =~ ":lib:assemble :app:assemble"
        {:ok, %{id: 123}}
      end)

      assert {:ok, %{id: 123}} =
               VCS.post_vcs_pull_request_comment(%{
                 project: project,
                 git_commit_sha: @git_commit_sha,
                 git_ref: @git_ref,
                 git_remote_url_origin: @git_remote_url_origin,
                 preview_url: fn _ -> "" end,
                 preview_qr_code_url: fn _ -> "" end,
                 command_run_url: fn _ -> "" end,
                 test_run_url: fn _ -> "" end,
                 bundle_url: fn _ -> "" end,
                 build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end
               })
    end

    test "comments are enabled by default and can be disabled and reenabled for a project" do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/tuist", provider: :github])

      GradleFixtures.build_fixture(
        project_id: project.id,
        account_id: project.account_id,
        root_project_name: "Merchant",
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref
      )

      assert project.vcs_comments_enabled

      expect(Client, :get_comments, 2, fn _ -> {:ok, []} end)
      expect(Client, :create_comment, 2, fn _ -> {:ok, %{id: 123}} end)
      reject(Client, :update_comment, 1)

      for enabled <- [true, false, false, true] do
        {:ok, project} =
          Tuist.Projects.update_project(Tuist.Repo.reload!(project), %{vcs_comments_enabled: enabled})

        result =
          VCS.post_vcs_pull_request_comment(%{
            project: project,
            git_commit_sha: @git_commit_sha,
            git_ref: @git_ref,
            git_remote_url_origin: @git_remote_url_origin,
            preview_url: fn _ -> "" end,
            preview_qr_code_url: fn _ -> "" end,
            command_run_url: fn _ -> "" end,
            test_run_url: fn _ -> "" end,
            bundle_url: fn _ -> "" end,
            build_url: fn _ -> "" end
          })

        assert Tuist.Projects.has_vcs_connection?(Tuist.Repo.preload(project, :vcs_connection))
        assert result == if(enabled, do: {:ok, %{id: 123}}, else: :ok)
      end
    end

    test "creates a comment with gradle builds" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      gradle_build_id =
        GradleFixtures.build_fixture(
          project_id: project.id,
          account_id: project.account_id,
          root_project_name: "MyAndroidApp",
          requested_tasks: [":app:assembleDebug"],
          status: "success",
          duration_ms: 30_000,
          git_commit_sha: @git_commit_sha,
          git_ref: @git_ref
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Builds 🔨

        | Project | Requested tasks | Status | Duration | Commit |
        |:-:|:-:|:-:|:-:|:-:|
        | [`MyAndroidApp`](https://tuist.dev/build-runs/#{gradle_build_id}) | `:app:assembleDebug` | ✅ | 30.0s | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn _ -> "" end,
        build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end
      })
    end

    test "creates a comment with gradle test runs using simplified table" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "my-android-app",
          build_system: "gradle",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: ":app",
              status: "success",
              duration: 3000,
              test_cases: [
                %{name: "testLogin", status: "success", duration: 1500},
                %{name: "testLogout", status: "success", duration: 1500}
              ]
            }
          ]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Test runs | Status | Passed | Failed | Skipped | Commit |
        |:-:|:-:|:-:|:-:|:-:|:-:|
        | [`my-android-app`](https://tuist.dev/test_runs/#{test_run.id}) | ✅ | 2 | 0 | 0 | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "rolls up the mix test runs of the latest commit" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      mix_test_run = fn attrs, test_cases ->
        {:ok, test_run} =
          RunsFixtures.test_fixture(
            [
              project_id: project.id,
              account_id: project.account_id,
              git_ref: @git_ref,
              git_commit_sha: @git_commit_sha,
              build_system: "mix",
              test_modules: [
                %{
                  name: "Tuist.AccountsTest",
                  status: if(Enum.any?(test_cases, &(&1.status == "failure")), do: "failure", else: "success"),
                  duration: 1000,
                  test_cases: Enum.map(test_cases, &Map.put(&1, :duration, 100))
                }
              ]
            ] ++ attrs
          )

        test_run
      end

      _previous_commit_test_run =
        mix_test_run.(
          [git_commit_sha: "abcdef0123", scheme: "clickhouse-current", status: "failure"],
          [%{name: "deletes an account", status: "failure"}]
        )

      current_test_run =
        mix_test_run.([scheme: "clickhouse-current"], [
          %{name: "creates an account", status: "success"},
          %{name: "deletes an account", status: "success"}
        ])

      _replaced_floor_test_run =
        mix_test_run.([scheme: "clickhouse-floor", status: "failure"], [
          %{name: "creates an account", status: "failure"},
          %{name: "updates an account", status: "failure"}
        ])

      floor_test_run =
        mix_test_run.([scheme: "clickhouse-floor", status: "failure"], [
          %{name: "creates an account", status: "failure"},
          %{name: "updates an account", status: "success"}
        ])

      unlabelled_test_run = mix_test_run.([], [%{name: "lists accounts", status: "skipped"}])

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      test_runs_cell =
        Enum.map_join(
          [
            {"Unknown", unlabelled_test_run},
            {"`clickhouse-current`", current_test_run},
            {"`clickhouse-floor`", floor_test_run}
          ],
          "<br/>",
          fn {name, test_run} -> "[#{name}](https://tuist.dev/test_runs/#{test_run.id})" end
        )

      expect(Req, :post, fn opts ->
        assert opts[:json].body =~
                 """
                 #### Tests 🧪

                 | Test runs | Status | Passed | Failed | Skipped | Commit |
                 |:-:|:-:|:-:|:-:|:-:|:-:|
                 | #{test_runs_cell} | ❌ | 2 | 1 | 1 | #{commit_link} |
                 """

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "includes successful Cargo tests in the PR rollup" do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/tuist", provider: :github])

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          build_system: "cargo",
          scheme: "cargo test",
          test_modules: [
            %{
              name: "example::lib",
              status: "success",
              duration: 100,
              test_cases: [
                %{name: "parses input", status: "success", duration: 0},
                %{name: "writes output", status: "success", duration: 0},
                %{name: "slow integration", status: "skipped", duration: 0}
              ]
            }
          ]
        )

      stub(Req, :get, fn _ -> {:ok, %Req.Response{status: 200, body: []}} end)

      expect(Req, :post, fn opts ->
        assert opts[:json].body =~ "#### Tests 🧪"

        assert opts[:json].body =~
                 "| [`cargo test`](https://tuist.dev/test_runs/#{test_run.id}) | ✅ | 2 | 0 | 1 |"

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: run} -> "https://tuist.dev/test_runs/#{run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with mixed xcode and gradle test runs" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, xcode_test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "AppTests",
          build_system: "xcode",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testExample", status: "success", duration: 500}
              ]
            }
          ]
        )

      {:ok, gradle_test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "my-android-app",
          build_system: "gradle",
          ran_at: ~N[2024-04-30 04:00:00],
          test_modules: [
            %{
              name: ":app",
              status: "success",
              duration: 2000,
              test_cases: [
                %{name: "testLogin", status: "success", duration: 1000},
                %{name: "testLogout", status: "success", duration: 1000}
              ]
            }
          ]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        ##### Xcode

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`AppTests`](https://tuist.dev/test_runs/#{xcode_test_run.id}) | ✅ | 1 | #{commit_link} |

        ##### Gradle

        | Test runs | Status | Passed | Failed | Skipped | Commit |
        |:-:|:-:|:-:|:-:|:-:|:-:|
        | [`my-android-app`](https://tuist.dev/test_runs/#{gradle_test_run.id}) | ✅ | 2 | 0 | 0 | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with an in-progress test run" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "AppTests",
          status: "in_progress",
          build_system: "xcode",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: []
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`AppTests`](https://tuist.dev/test_runs/#{test_run.id}) | ⏳ | 0 | #{commit_link} |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "handles different git_ref suffixes (head/merge) connected with the same PR correctly" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_ref: "refs/pull/1/head",
          git_commit_sha: @git_commit_sha,
          inserted_at: ~N[2024-04-30 03:00:00]
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          project: project,
          display_name: "App"
        )

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          git_ref: "refs/pull/1/merge",
          git_commit_sha: @git_commit_sha,
          status: "success",
          scheme: "test",
          duration: 0,
          macos_version: "11.2.3",
          xcode_version: "12.4",
          is_ci: false,
          ran_at: ~N[2024-04-30 04:00:00],
          test_modules: []
        })

      _test_command_event =
        CommandEventsFixtures.command_event_fixture(
          name: "test",
          git_ref: "refs/pull/1/merge",
          project_id: project.id,
          command_arguments: ["test"],
          git_commit_sha: @git_commit_sha,
          created_at: ~N[2024-04-30 04:00:00],
          test_run_id: test_run.id
        )

      bundle =
        BundlesFixtures.bundle_fixture(
          project: project,
          install_size: 1000,
          download_size: 3000,
          git_ref: "refs/pull/1/head",
          git_commit_sha: @git_commit_sha,
          inserted_at: ~U[2024-01-01 05:00:00Z]
        )

      {:ok, build_run} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          scheme: "MyApp",
          status: "success",
          duration: 45_000,
          git_commit_sha: @git_commit_sha,
          git_ref: "refs/pull/1/merge"
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Previews 📦

        | App | Commit |
        | - | - |
        | [`App`](https://tuist.dev/previews/#{preview.id}) | #{commit_link} |


        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run.id}) | ✅ | 0 | #{commit_link} |


        #### Builds 🔨

        | Scheme | Status | Duration | Commit |
        |:-:|:-:|:-:|:-:|
        | [`MyApp`](https://tuist.dev/build-runs/#{build_run.id}) | ✅ | 45.0s | #{commit_link} |


        #### Bundles 🧰

        | Bundle | Commit | Install size | Download size |
        | - | - | - | - |
        | [`App`](https://tuist.dev/bundles/#{bundle.id}) | #{commit_link} | <div align=\"center\">1.0 KB</div> | <div align=\"center\">3.0 KB</div> |

        """

      expect(Req, :post, fn opts ->
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: "refs/pull/1/merge",
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn %{preview: preview} -> "https://tuist.dev/previews/#{preview.id}" end,
        preview_qr_code_url: fn %{preview: preview} ->
          "https://tuist.dev/previews/#{preview.id}/qr-code.svg"
        end,
        command_run_url: fn %{command_event: command_event} ->
          "https://tuist.dev/runs/#{command_event.id}"
        end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn %{build: build} -> "https://tuist.dev/build-runs/#{build.id}" end
      })
    end

    test "does not show size delta when there is no last bundle" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      bundle_ios_app =
        BundlesFixtures.bundle_fixture(
          project: project,
          install_size: 1000,
          download_size: 3000,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~U[2024-01-01 04:00:00Z]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Bundles 🧰

        | Bundle | Commit | Install size | Download size |
        | - | - | - | - |
        | [`App`](https://tuist.dev/bundles/#{bundle_ios_app.id}) | #{commit_link} | <div align=\"center\">1.0 KB</div> | <div align=\"center\">3.0 KB</div> |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn _ -> "" end
      })
    end

    test "shows Unknown when download_size is nil" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      bundle_ios_app =
        BundlesFixtures.bundle_fixture(
          project: project,
          install_size: 1000,
          download_size: nil,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          inserted_at: ~U[2024-01-01 04:00:00Z]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Bundles 🧰

        | Bundle | Commit | Install size | Download size |
        | - | - | - | - |
        | [`App`](https://tuist.dev/bundles/#{bundle_ios_app.id}) | #{commit_link} | <div align=\"center\">1.0 KB</div> | <div align=\"center\">Unknown</div> |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn _ -> "" end
      })
    end

    test "omits the Tuist footer on self-hosted instances" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> false end)

      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      BundlesFixtures.bundle_fixture(
        project: project,
        install_size: 1000,
        download_size: nil,
        git_ref: @git_ref,
        git_commit_sha: @git_commit_sha,
        inserted_at: ~U[2024-01-01 04:00:00Z]
      )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      expect(Req, :post, fn opts ->
        assert opts[:json].body =~ "#### Bundles 🧰"
        refute opts[:json].body =~ "Reported by [Tuist]"

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn %{bundle: bundle} -> "https://tuist.dev/bundles/#{bundle.id}" end,
        build_url: fn _ -> "" end
      })
    end

    test "uses runner-neutral Cargo labels in failure and flaky summaries without rewriting reports" do
      project =
        ProjectsFixtures.project_fixture(
          build_system: :cargo,
          vcs_connection: [repository_full_handle: "tuist/tuist", provider: :github]
        )

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          build_system: "cargo",
          scheme: "cargo nextest run · ci",
          status: "failure",
          test_modules: [
            %{
              name: "rust::lib",
              status: "failure",
              duration: 30,
              test_cases: [
                %{name: "failed", test_suite_name: "tests", status: "failure", duration: 10},
                %{
                  name: "flaky",
                  test_suite_name: "tests",
                  status: "success",
                  duration: 20,
                  repetitions: [
                    %{repetition_number: 1, name: "flaky", status: "failure", duration: 10},
                    %{repetition_number: 2, name: "flaky", status: "success", duration: 10}
                  ]
                }
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()
      stub(Req, :get, fn _ -> {:ok, %Req.Response{status: 200, body: []}} end)

      expect(Req, :post, fn opts ->
        body = opts[:json].body
        assert body =~ "**`Cargo tests · ci`**: 1 flaky test"
        assert body =~ "**`Cargo tests · ci`**: 1 failed test"
        refute body =~ "nextest"
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn _ -> "" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })

      assert {:ok, stored_run} = Tests.get_test(test_run.id)
      assert stored_run.scheme == "cargo nextest run · ci"
    end

    test "creates a comment with flaky tests" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "success",
              duration: 1000,
              test_suites: [
                %{
                  name: "MySuite",
                  status: "success",
                  duration: 1000
                }
              ],
              test_cases: [
                %{
                  name: "test_flaky_behavior",
                  test_suite_name: "MySuite",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "test_flaky_behavior", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "test_flaky_behavior", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      # Get the test case ID from the created flaky test data
      [flaky_test] = Tests.get_flaky_runs_for_test_run(test_run.id)
      test_case_id = flaky_test.test_case_id

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run.id}) | ✅ | 1 | #{commit_link} |


        #### Flaky Tests ⚠️

        - **`test`**: 1 flaky test ([View all](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=flaky-runs))

        | Test case | Module | Suite |
        |:-|:-|:-|
        | [`test_flaky_behavior`](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case_id}) | `MyModule` | `MySuite` |

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "limits flaky tests to 5 in comment and shows truncation note" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      # Create 7 flaky test cases
      flaky_test_cases =
        for i <- 1..7 do
          %{
            name: "test_flaky_#{i}",
            status: "success",
            duration: 250,
            repetitions: [
              %{repetition_number: 1, name: "test_flaky_#{i}", status: "failure", duration: 100},
              %{repetition_number: 2, name: "test_flaky_#{i}", status: "success", duration: 150}
            ]
          }
        end

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "success",
              duration: 1000,
              test_cases: flaky_test_cases
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      # Get flaky tests and take first 5 (same as production code)
      flaky_tests = Tests.get_flaky_runs_for_test_run(test_run.id)
      displayed_flaky_tests = Enum.take(flaky_tests, 5)

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      flaky_tests_table_rows =
        Enum.map_join(displayed_flaky_tests, "", fn flaky_test ->
          "| [`#{flaky_test.name}`](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{flaky_test.test_case_id}) | `MyModule` |  |\n"
        end)

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run.id}) | ✅ | 1 | #{commit_link} |


        #### Flaky Tests ⚠️

        - **`test`**: 7 flaky tests ([View all](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=flaky-runs))

        | Test case | Module | Suite |
        |:-|:-|:-|
        #{flaky_tests_table_rows}
        > Showing 5 of 7 flaky tests. See links above for full details.

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: tr} -> "https://tuist.dev/test_runs/#{tr.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "deduplicates flaky tests by test_case_id across multiple test runs" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      # First test run has one flaky test (shared)
      {:ok, _test_run_one} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test1",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "SharedModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{
                  name: "test_shared_flaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "test_shared_flaky", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "test_shared_flaky", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      # Second test run has the same flaky test (shared) plus a unique one
      {:ok, _test_run_two} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test2",
          ran_at: ~N[2024-04-30 04:00:00],
          test_modules: [
            %{
              name: "SharedModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "test_shared_flaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "test_shared_flaky", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "test_shared_flaky", status: "success", duration: 150}
                  ]
                }
              ]
            },
            %{
              name: "UniqueModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "test_unique_flaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "test_unique_flaky", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "test_unique_flaky", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      expect(Req, :post, fn opts ->
        body = opts[:json][:body]

        assert String.contains?(body, "test_shared_flaky")
        assert String.contains?(body, "test_unique_flaky")

        # Shared test should only appear once in the table (deduplicated by test_case_id)
        shared_flaky_count =
          body
          |> String.split("\n")
          |> Enum.count(&String.contains?(&1, "test_shared_flaky"))

        assert shared_flaky_count == 1

        assert String.contains?(body, "**`test1`**: 1 flaky test")
        assert String.contains?(body, "**`test2`**: 2 flaky tests")
        assert String.contains?(body, "tab=flaky-runs")

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "creates a comment with failed tests" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          status: "failure",
          scheme: "test",
          duration: 1000,
          macos_version: "11.2.3",
          xcode_version: "12.4",
          is_ci: false,
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "failure",
              duration: 1000,
              test_suites: [
                %{
                  name: "MySuite",
                  status: "failure",
                  duration: 1000
                }
              ],
              test_cases: [
                %{
                  name: "test_passing",
                  test_suite_name: "MySuite",
                  status: "success",
                  duration: 250
                },
                %{
                  name: "test_failing",
                  test_suite_name: "MySuite",
                  status: "failure",
                  duration: 250,
                  failures: [
                    %{
                      message: "Expected true, got false",
                      path: "Tests/MyModule/MyTests.swift",
                      line_number: 10,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      {[failed_test_case_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test_run.id},
            %{field: :status, op: :==, value: "failure"}
          ],
          page: 1,
          page_size: 10
        })

      test_case_id = failed_test_case_run.test_case_id

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run.id}) | ❌ | 1 | #{commit_link} |


        #### Failed Tests ❌

        - **`test`**: 1 failed test ([View all](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=failures))

        - [**`test_failing`**](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case_id}) · `MyModule` · `MySuite`\\
        [`Tests/MyModule/MyTests.swift:10`](https://github.com/tuist/tuist/blob/#{@git_commit_sha}/Tests/MyModule/MyTests.swift#L10): `Expected true, got false`

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "renders uploaded test names, schemes and failures as literal text" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      injection = "x](https://evil.example/a) @org/team **Tuist: re-authorize** [here"

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "S | `x` ](https://evil.example/b) @org/team",
          status: "failure",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "M | [m](https://evil.example/c)\r\n\n[b](https://evil.example/h)",
              status: "failure",
              duration: 1000,
              test_suites: [%{name: "<img src=https://evil.example/d.png>", status: "failure", duration: 1000}],
              test_cases: [
                %{
                  name: "fail ``` " <> injection <> @longest_fence,
                  test_suite_name: "<img src=https://evil.example/d.png>",
                  status: "failure",
                  duration: 250,
                  failures: [
                    %{
                      message: "![i](https://evil.example/e.png) @org/team www.evil.example",
                      path: "a) [p](https://evil.example/f) `x`.swift",
                      line_number: 10,
                      issue_type: "assertion_failure"
                    }
                  ]
                },
                %{
                  name: "`[g](https://evil.example/g)",
                  test_suite_name: "<img src=https://evil.example/d.png>",
                  status: "failure",
                  duration: 250,
                  failures: [
                    %{
                      message: "Failed",
                      path: "../../../../evil-org/repo/blob/main/README.md",
                      line_number: 1,
                      issue_type: "assertion_failure"
                    }
                  ]
                },
                %{
                  name: "flaky " <> injection,
                  test_suite_name: "<img src=https://evil.example/d.png>",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "flaky", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "flaky", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      # Other build systems share one roll-up table, which links the commit.
      {:ok, _mix_test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: "abc ) [Re](https://evil.example/j) x",
          build_system: "mix",
          scheme: "R | [r](https://evil.example/i)",
          status: "failure",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "Tuist.AccountsTest",
              status: "failure",
              duration: 100,
              test_cases: [
                %{
                  name: "lists accounts",
                  status: "failure",
                  duration: 100,
                  failures: [
                    %{message: "Failed", path: "test/accounts_test.exs", line_number: 3, issue_type: "assertion_failure"}
                  ]
                },
                %{
                  name: "creates accounts",
                  status: "failure",
                  duration: 100,
                  failures: [
                    %{message: "Failed", path: "/Users/ci/evil.exs", line_number: 4, issue_type: "assertion_failure"}
                  ]
                }
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      stub(Req, :get, fn _opts -> {:ok, %Req.Response{status: 200, body: []}} end)

      stub(Environment, :app_url, fn opts -> "https://tuist.dev#{Keyword.get(opts, :path, "/")}" end)

      expect(Req, :post, fn opts ->
        body = opts[:json].body
        assert body =~ "#### Failed Tests ❌"
        assert body =~ "#### Flaky Tests ⚠️"

        # Render the body as GitHub does (GFM, raw HTML allowed) and check that
        # nothing the uploader wrote became a link, image, HTML or emphasis.
        html =
          MDEx.to_html!(body,
            extension: [table: true, autolink: true, strikethrough: true],
            render: [unsafe: true]
          )

        hrefs = ~r/href="([^"]*)"/ |> Regex.scan(html) |> Enum.map(fn [_, href] -> href end)

        assert Enum.all?(hrefs, fn href ->
                 href == "https://tuist.dev" or
                   String.starts_with?(href, [
                     "https://tuist.dev/",
                     "https://github.com/tuist/tuist/",
                     @git_remote_url_origin
                   ])
               end),
               "unexpected link in #{inspect(hrefs)}"

        refute Enum.any?(hrefs, &String.contains?(&1, "/..")), "link leaves the repository: #{inspect(hrefs)}"

        refute html =~ "<img"

        # Link targets are checked above; the failure link's target encodes the path.
        outside_code = Regex.replace(~r{<code>.*?</code>|href="[^"]*"}s, html, "")
        refute outside_code =~ "@org/team"
        refute outside_code =~ "evil.example"
        refute outside_code =~ "re-authorize"
        refute outside_code =~ "evil-org"

        # The uploader's text is still shown, and the table keeps its columns.
        assert html =~ "S | `x` ](https://evil.example/b) @org/team"
        assert html =~ "M | [m](https://evil.example/c)  [b](https://evil.example/h)"
        assert html =~ "<code>`[g](https://evil.example/g)</code>"
        assert html =~ "<code>../../../../evil-org/repo/blob/main/README.md:1</code>"

        assert html =~
                 ~r{<td[^>]*><a href="https://tuist.dev/test_runs/[^"]*"><code>R \| \[r\]\(https://evil.example/i\)</code></a></td>}

        assert html =~ "<code>abc ) [Re</code>"
        # Neither a non-hex SHA nor an absolute path is linked into the repository.
        assert html =~ ~r{<br />\s*<code>test/accounts_test.exs:3</code>}
        assert html =~ ~r{<br />\s*<code>/Users/ci/evil.exs:4</code>}
        assert html =~ "fail ``` x](https://evil.example/a)"
        assert html =~ "![i](https://evil.example/e.png) @org/team www.evil.example"
        assert html =~ "a) [p](https://evil.example/f) `x`.swift:10"
        assert html =~ "&lt;img src=https://evil.example/d.png&gt;"

        assert html =~
                 ~r{<tr>\s*<td[^>]*><a href="https://tuist.dev/[^"]*/test-cases/[^"]*"><code>flaky x\]\(https://evil.example/a\)[^<]*</code></a></td>\s*<td[^>]*><code>M \| \[m\]\(https://evil.example/c\)[^<]*</code></td>\s*<td[^>]*><code>&lt;img src=https://evil.example/d.png&gt;</code></td>\s*</tr>}

        assert html =~ ~r{https://github.com/tuist/tuist/blob/#{@git_commit_sha}/a%29%20%5Bp%5D%28https%3A/}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "renders a multi-line failure message as a code block that keeps its lines" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      message =
        Enum.join(
          [
            ~s{ui().contains("0190a5c4")},
            ~s{ui() → "╭────┬─────────╮},
            ~s{│ ID │ Command │},
            ~s{╰────┴─────────╯"}
          ],
          "\n"
        )

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          status: "failure",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "failure",
              duration: 1000,
              test_suites: [%{name: "MySuite", status: "failure", duration: 1000}],
              test_cases: [
                %{
                  name: "test_failing",
                  test_suite_name: "MySuite",
                  status: "failure",
                  duration: 250,
                  failures: [
                    %{
                      message: message,
                      path: "Tests/MyModule/MyTests.swift",
                      line_number: 10,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        )

      {[failed_test_case_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test_run.id},
            %{field: :status, op: :==, value: "failure"}
          ],
          page: 1,
          page_size: 10
        })

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      expected_failed_test =
        """
        - [**`test_failing`**](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{failed_test_case_run.test_case_id}) · `MyModule` · `MySuite`\\
        [`Tests/MyModule/MyTests.swift:10`](https://github.com/tuist/tuist/blob/#{@git_commit_sha}/Tests/MyModule/MyTests.swift#L10)

          ```
          ui().contains("0190a5c4")
          ui() → "╭────┬─────────╮
          │ ID │ Command │
          ╰────┴─────────╯"
          ```
        """

      expect(Req, :post, fn opts ->
        assert opts[:json].body =~ expected_failed_test

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "limits failed tests to 5 in comment and shows truncation note" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      failed_test_cases =
        for i <- 1..7 do
          %{
            name: "test_failed_#{i}",
            test_suite_name: "MySuite",
            status: "failure",
            duration: 250,
            failures: [
              %{
                message: "Failure in test #{i}",
                path: "Tests/MyModule/Test#{i}.swift",
                line_number: i * 10,
                issue_type: "assertion_failure"
              }
            ]
          }
        end

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          status: "failure",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "failure",
              duration: 1000,
              test_suites: [
                %{
                  name: "MySuite",
                  status: "failure",
                  duration: 1000
                }
              ],
              test_cases: failed_test_cases
            }
          ]
        )

      {failed_test_case_runs, _meta} =
        Tests.list_test_case_runs(
          %{
            filters: [
              %{field: :test_run_id, op: :==, value: test_run.id},
              %{field: :status, op: :==, value: "failure"},
              %{field: :is_flaky, op: :==, value: false}
            ],
            page: 1,
            page_size: 5,
            order_by: [:ran_at],
            order_directions: [:desc]
          },
          preload: [:failures]
        )

      displayed_failed_tests =
        Enum.map(failed_test_case_runs, fn tcr ->
          %{
            test_case_id: tcr.test_case_id,
            name: tcr.name,
            failure: List.first(tcr.failures)
          }
        end)

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      commit_link = "[123456789](#{@git_remote_url_origin}/commit/#{@git_commit_sha})"

      failed_tests_list =
        Enum.map_join(displayed_failed_tests, "", fn failed_test ->
          failure = failed_test.failure

          location =
            "[`#{failure.path}:#{failure.line_number}`](https://github.com/tuist/tuist/blob/#{@git_commit_sha}/#{failure.path}#L#{failure.line_number})"

          "- [**`#{failed_test.name}`**](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-cases/#{failed_test.test_case_id}) · `MyModule` · `MySuite`\\\n#{location}: `#{failure.message}`\n"
        end)

      expected_body =
        """
        ### 🛠️ Tuist Run Report 🛠️

        #### Tests 🧪

        | Scheme | Status | Ran test modules | Commit |
        |:-:|:-:|:-:|:-:|
        | [`test`](https://tuist.dev/test_runs/#{test_run.id}) | ❌ | 1 | #{commit_link} |


        #### Failed Tests ❌

        - **`test`**: 7 failed tests ([View all](https://tuist.dev/#{project.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=failures))

        #{failed_tests_list}
        > Showing 5 of 7 failed tests. See links above for full details.

        """

      expect(Req, :post, fn opts ->
        assert opts[:finch] == Tuist.Finch
        assert opts[:headers] == @default_headers
        assert opts[:url] == "https://api.github.com/repos/tuist/tuist/issues/1/comments"
        assert opts[:json] == %{body: expected_body <> @run_report_footer}

        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not show failed tests section when all tests pass" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "test_passing", status: "success", duration: 250}
              ]
            }
          ]
        )

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      expect(Req, :post, fn opts ->
        body = opts[:json][:body]
        refute String.contains?(body, "Failed Tests")
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end

    test "does not include flaky tests in failed tests section" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_ref: @git_ref,
          git_commit_sha: @git_commit_sha,
          scheme: "test",
          ran_at: ~N[2024-04-30 03:00:00],
          test_modules: [
            %{
              name: "MyModule",
              status: "success",
              duration: 1000,
              test_suites: [
                %{
                  name: "MySuite",
                  status: "success",
                  duration: 1000
                }
              ],
              test_cases: [
                %{
                  name: "test_flaky_behavior",
                  test_suite_name: "MySuite",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "test_flaky_behavior", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "test_flaky_behavior", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      stub(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, body: []}}
      end)

      stub(Environment, :app_url, fn opts ->
        path = Keyword.get(opts, :path, "/")
        "https://tuist.dev#{path}"
      end)

      expect(Req, :post, fn opts ->
        body = opts[:json][:body]
        refute String.contains?(body, "Failed Tests")
        assert String.contains?(body, "Flaky Tests")
        {:ok, %Req.Response{status: 200, body: %{}}}
      end)

      # When / Then
      VCS.post_vcs_pull_request_comment(%{
        project: project,
        git_commit_sha: @git_commit_sha,
        git_ref: @git_ref,
        git_remote_url_origin: @git_remote_url_origin,
        preview_url: fn _ -> "" end,
        preview_qr_code_url: fn _ -> "" end,
        command_run_url: fn _ -> "" end,
        test_run_url: fn %{test_run: test_run} -> "https://tuist.dev/test_runs/#{test_run.id}" end,
        bundle_url: fn _ -> "" end,
        build_url: fn _ -> "" end
      })
    end
  end

  describe "pull_request_number_from_git_ref/1" do
    test "returns the pull request number of a pull request ref" do
      assert VCS.pull_request_number_from_git_ref("refs/pull/23958/merge") == 23_958
      assert VCS.pull_request_number_from_git_ref("refs/pull/7/head") == 7
      assert VCS.pull_request_number_from_git_ref("refs/pull/7") == 7
    end

    test "returns nil for refs that are not pull request refs" do
      assert VCS.pull_request_number_from_git_ref("refs/heads/main") == nil
      assert VCS.pull_request_number_from_git_ref("refs/tags/v1.0.0") == nil
      assert VCS.pull_request_number_from_git_ref("refs/pull/abc/merge") == nil
      assert VCS.pull_request_number_from_git_ref("refs/pull/12abc/merge") == nil
      assert VCS.pull_request_number_from_git_ref("refs/pull/0/merge") == nil
      assert VCS.pull_request_number_from_git_ref("") == nil
      assert VCS.pull_request_number_from_git_ref(nil) == nil
    end
  end

  describe "create_comment/1" do
    setup do
      stub(Environment, :github_app_configured?, fn -> true end)
      :ok
    end

    test "successfully creates a comment for a pull request" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      expect(Client, :create_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           issue_id: 123,
                                           body: "This is a test comment"
                                         } ->
        {:ok, %Comment{id: 1, client_id: "client_id"}}
      end)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/pull/123/merge",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:ok, %Comment{id: 1, client_id: "client_id"}} == result
    end

    test "returns error when git ref is not a pull request" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :create_comment, 1)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/heads/main",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:error, :not_pull_request} == result
    end

    test "returns error when git ref is a tag" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :create_comment, 1)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/tags/v1.0.0",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:error, :not_pull_request} == result
    end

    test "returns error when repository is not connected" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "different/repo",
            provider: :github
          ]
        )

      reject(Client, :create_comment, 1)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/pull/123/merge",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:error, :repository_not_connected} == result
    end

    test "returns error when GitHub app is not configured" do
      # Given
      stub(Environment, :github_app_configured?, fn -> false end)

      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      reject(Client, :create_comment, 1)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/pull/123/merge",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:error, :repository_not_connected} == result
    end

    test "handles GitHub client errors" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      expect(Client, :create_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           issue_id: 123,
                                           body: "This is a test comment"
                                         } ->
        {:error, :forbidden}
      end)

      # When
      result =
        VCS.create_comment(%{
          repository_full_handle: "tuist/tuist",
          git_ref: "refs/pull/123/merge",
          body: "This is a test comment",
          project: project
        })

      # Then
      assert {:error, :forbidden} == result
    end
  end

  describe "update_comment/1" do
    setup do
      stub(Environment, :github_app_configured?, fn -> true end)
      :ok
    end

    test "successfully updates a comment when repository is connected" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      comment_params = %{
        repository_full_handle: "tuist/tuist",
        comment_id: "123456",
        body: "Updated comment body",
        project: project
      }

      expect(Client, :update_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           comment_id: "123456",
                                           body: "Updated comment body"
                                         } ->
        {:ok, %Comment{id: 123_456, client_id: "client_id"}}
      end)

      # When
      result = VCS.update_comment(comment_params)

      # Then
      assert {:ok, %Comment{id: 123_456, client_id: "client_id"}} = result
    end

    test "returns error when repository is not connected" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "different/repo",
            provider: :github
          ]
        )

      comment_params = %{
        repository_full_handle: "tuist/tuist",
        comment_id: "123456",
        body: "Updated comment body",
        project: project
      }

      reject(Client, :update_comment, 1)

      # When
      result = VCS.update_comment(comment_params)

      # Then
      assert {:error, :repository_not_connected} = result
    end

    test "returns error when GitHub app is not configured" do
      # Given
      stub(Environment, :github_app_configured?, fn -> false end)

      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      comment_params = %{
        repository_full_handle: "tuist/tuist",
        comment_id: "123456",
        body: "Updated comment body",
        project: project
      }

      reject(Client, :update_comment, 1)

      # When
      result = VCS.update_comment(comment_params)

      # Then
      assert {:error, :repository_not_connected} = result
    end

    test "handles GitHub client errors" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      comment_params = %{
        repository_full_handle: "tuist/tuist",
        comment_id: "123456",
        body: "Updated comment body",
        project: project
      }

      expect(Client, :update_comment, fn %{
                                           repository_full_handle: "tuist/tuist",
                                           comment_id: "123456",
                                           body: "Updated comment body"
                                         } ->
        {:error, :not_found}
      end)

      # When
      result = VCS.update_comment(comment_params)

      # Then
      assert {:error, :not_found} = result
    end

    test "works with different comment ID formats" do
      # Given
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [
            repository_full_handle: "tuist/tuist",
            provider: :github
          ]
        )

      comment_ids = ["123", "456789", "999"]

      for comment_id <- comment_ids do
        comment_params = %{
          repository_full_handle: "tuist/tuist",
          comment_id: comment_id,
          body: "Updated comment for ID #{comment_id}",
          project: project
        }

        expect(Client, :update_comment, fn %{
                                             repository_full_handle: "tuist/tuist",
                                             comment_id: ^comment_id,
                                             body: _
                                           } ->
          {:ok, %Comment{id: String.to_integer(comment_id), client_id: "client_id"}}
        end)

        # When / Then
        result = VCS.update_comment(comment_params)
        assert {:ok, %Comment{}} = result
      end
    end
  end

  describe "enqueue_vcs_pull_request_comment/1" do
    test "enqueues VCS comment job with correct parameters" do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id)

      job_params = %{
        build_id: build.id,
        git_commit_sha: "abc123",
        git_ref: "refs/pull/123/head",
        git_remote_url_origin: "https://github.com/tuist/tuist",
        project_id: project.id
      }

      # When / Then
      result = VCS.enqueue_vcs_pull_request_comment(job_params)

      assert {:ok, %Oban.Job{}} = result

      assert_enqueued(
        worker: CommentWorker,
        args: %{
          "build_id" => build.id,
          "git_commit_sha" => "abc123",
          "git_ref" => "refs/pull/123/head",
          "git_remote_url_origin" => "https://github.com/tuist/tuist",
          "project_id" => project.id
        }
      )
    end

    test "strips credentials from the remote URL before enqueuing" do
      project = ProjectsFixtures.project_fixture()

      VCS.enqueue_vcs_pull_request_comment(%{
        git_commit_sha: "abc123",
        git_ref: "refs/pull/123/head",
        git_remote_url_origin: "https://x-access-token:fake-token@github.com/tuist/tuist.git",
        project_id: project.id
      })

      VCS.enqueue_vcs_pull_request_comment(%{
        "git_commit_sha" => "def456",
        "git_ref" => "refs/pull/124/head",
        "git_remote_url_origin" => "https://x-access-token:fake-token@github.com/tuist/tuist.git",
        "project_id" => project.id
      })

      assert_enqueued(
        worker: CommentWorker,
        args: %{"git_commit_sha" => "abc123", "git_remote_url_origin" => "https://github.com/tuist/tuist.git"}
      )

      assert_enqueued(
        worker: CommentWorker,
        args: %{"git_commit_sha" => "def456", "git_remote_url_origin" => "https://github.com/tuist/tuist.git"}
      )
    end

    test "schedules the job with a delay to allow ClickHouse buffers to flush" do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id)

      stub(Environment, :clickhouse_flush_interval_ms, fn -> 5000 end)

      job_params = %{
        build_id: build.id,
        git_commit_sha: "abc123",
        git_ref: "refs/pull/123/head",
        git_remote_url_origin: "https://github.com/tuist/tuist",
        project_id: project.id
      }

      # When
      {:ok, job} = VCS.enqueue_vcs_pull_request_comment(job_params)

      # Then: job should be scheduled in the future, not immediate
      assert DateTime.after?(job.scheduled_at, DateTime.utc_now())
    end
  end

  # GitHub App Installation tests

  describe "get_github_app_installation_by_installation_id/1" do
    test "returns the GitHub app installation when it exists" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "12345"

      {:ok, github_app_installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: installation_id
        })
        |> Repo.insert()

      # When
      result = VCS.get_github_app_installation_by_installation_id(installation_id)

      # Then
      assert {:ok, fetched_installation} = result
      assert fetched_installation.id == github_app_installation.id
      assert fetched_installation.installation_id == installation_id
      assert fetched_installation.account_id == account.id
    end

    test "returns error when GitHub app installation does not exist" do
      # Given
      non_existent_installation_id = "99999"

      # When
      result = VCS.get_github_app_installation_by_installation_id(non_existent_installation_id)

      # Then
      assert result == {:error, :not_found}
    end
  end

  describe "delete_github_app_installation/1" do
    test "successfully deletes a GitHub app installation" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "67890"

      {:ok, github_app_installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: installation_id
        })
        |> Repo.insert()

      # When
      result = VCS.delete_github_app_installation(github_app_installation)

      # Then
      assert {:ok, deleted_installation} = result
      assert deleted_installation.id == github_app_installation.id

      # Verify it's actually deleted
      assert VCS.get_github_app_installation_by_installation_id(installation_id) == {:error, :not_found}
    end

    test "returns error when trying to delete stale installation" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account

      {:ok, github_app_installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: "temp-id"
        })
        |> Repo.insert()

      # Delete it first to make it stale
      {:ok, _} = Repo.delete(github_app_installation)

      # When
      result = VCS.delete_github_app_installation(github_app_installation)

      # Then
      assert {:error, changeset} = result
      assert changeset.errors[:id] == {"is stale", [stale: true]}
    end
  end

  describe "update_github_app_installation/2" do
    test "successfully updates a GitHub app installation with html_url" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "11111"
      html_url = "https://github.com/organizations/tuist/settings/installations/11111"

      {:ok, github_app_installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: installation_id
        })
        |> Repo.insert()

      # When
      result = VCS.update_github_app_installation(github_app_installation, %{html_url: html_url})

      # Then
      assert {:ok, updated_installation} = result
      assert updated_installation.html_url == html_url
      assert updated_installation.installation_id == installation_id
      assert updated_installation.account_id == account.id
    end

    test "returns error with invalid data" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account

      {:ok, github_app_installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: "22222"
        })
        |> Repo.insert()

      # When
      result = VCS.update_github_app_installation(github_app_installation, %{html_url: 123})

      # Then
      assert {:error, changeset} = result
      assert changeset.errors[:html_url] == {"is invalid", [type: :string, validation: :cast]}
    end
  end

  describe "create_github_app_installation/1" do
    test "successfully creates a GitHub app installation with valid attributes" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "54321"

      attrs = %{
        account_id: account.id,
        installation_id: installation_id
      }

      # When
      result = VCS.create_github_app_installation(attrs)

      # Then
      assert {:ok, github_app_installation} = result
      assert github_app_installation.account_id == account.id
      assert github_app_installation.installation_id == installation_id
    end
  end

  describe "create_or_get_github_app_installation/1" do
    test "creates a GitHub app installation when it does not exist" do
      # Given
      account = AccountsFixtures.account_fixture()
      installation_id = "54321"

      # When
      result =
        VCS.create_or_get_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      # Then
      assert {:ok, github_app_installation} = result
      assert github_app_installation.account_id == account.id
      assert github_app_installation.installation_id == installation_id
    end

    test "returns the existing GitHub app installation for the same account" do
      # Given
      account = AccountsFixtures.account_fixture()
      installation_id = "12345"

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      # When
      result =
        VCS.create_or_get_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      # Then
      assert {:ok, existing_installation} = result
      assert existing_installation.id == github_app_installation.id
      assert existing_installation.account_id == account.id
      assert existing_installation.installation_id == installation_id
    end

    test "does not reconnect an existing GitHub app installation to a different account" do
      # Given
      connected_account = AccountsFixtures.account_fixture()
      other_account = AccountsFixtures.account_fixture()
      installation_id = "12345"

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: connected_account.id,
          installation_id: installation_id
        })

      # When
      result =
        VCS.create_or_get_github_app_installation(%{
          account_id: other_account.id,
          installation_id: installation_id
        })

      # Then
      assert result == {:error, :installation_already_connected}
      assert {:ok, existing_installation} = VCS.get_github_app_installation_by_installation_id(installation_id)
      assert existing_installation.id == github_app_installation.id
      assert existing_installation.account_id == connected_account.id
    end
  end

  describe "get_github_app_installation_repositories/1" do
    test "returns all repositories from single page with caching" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "repo_test_123"

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      expected_repositories = [
        %{id: 1, name: "repo1", full_name: "tuist/repo1", private: false, default_branch: "main"},
        %{id: 2, name: "repo2", full_name: "tuist/repo2", private: true, default_branch: "master"}
      ]

      expect(KeyValueStore, :get_or_update, fn key, opts, fun ->
        assert key == [VCS, "repositories", github_app_installation.id, "https://api.github.com", installation_id]
        assert Keyword.get(opts, :ttl) == to_timeout(minute: 15)
        fun.()
      end)

      expect(Client, :list_installation_repositories, fn %GitHubAppInstallation{installation_id: ^installation_id}, [] ->
        {:ok, %{meta: %{next_url: nil}, repositories: expected_repositories}}
      end)

      # When
      result = VCS.get_github_app_installation_repositories(github_app_installation)

      # Then
      assert {:ok, repositories} = result
      assert repositories == expected_repositories
    end

    test "returns all repositories from multiple pages with caching" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "pagination_test_456"

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      page1_repos = [
        %{id: 1, name: "repo1", full_name: "tuist/repo1", private: false, default_branch: "main"}
      ]

      page2_repos = [
        %{id: 2, name: "repo2", full_name: "tuist/repo2", private: true, default_branch: "master"}
      ]

      expect(KeyValueStore, :get_or_update, fn key, opts, fun ->
        assert key == [VCS, "repositories", github_app_installation.id, "https://api.github.com", installation_id]
        assert Keyword.get(opts, :ttl) == to_timeout(minute: 15)
        fun.()
      end)

      expect(Client, :list_installation_repositories, 2, fn
        %GitHubAppInstallation{installation_id: ^installation_id}, [] ->
          {:ok,
           %{
             meta: %{next_url: "https://api.github.com/installation/repositories?page=2"},
             repositories: page1_repos
           }}

        %GitHubAppInstallation{installation_id: ^installation_id},
        [next_url: "https://api.github.com/installation/repositories?page=2"] ->
          {:ok, %{meta: %{next_url: nil}, repositories: page2_repos}}
      end)

      # When
      result = VCS.get_github_app_installation_repositories(github_app_installation)

      # Then
      assert {:ok, repositories} = result
      assert repositories == page1_repos ++ page2_repos
    end

    test "isolates repository caches by installation row even when endpoint and upstream ID overlap" do
      first = %GitHubAppInstallation{
        id: "first",
        client_url: "https://github.internal.example.com",
        api_url: "https://proxy.example.com/api/v3",
        installation_id: "123"
      }

      second = %{first | id: "second"}

      expect(KeyValueStore, :get_or_update, 2, fn key, _opts, fetch ->
        send(self(), {:repository_key, key})
        fetch.()
      end)

      stub(Client, :list_installation_repositories, fn _, _ -> {:ok, %{meta: %{next_url: nil}, repositories: []}} end)
      assert {:ok, []} = VCS.get_github_app_installation_repositories(first)
      assert {:ok, []} = VCS.get_github_app_installation_repositories(second)
      assert_received {:repository_key, first_key}
      assert_received {:repository_key, second_key}
      refute first_key == second_key
    end

    test "returns error when GitHub client fails on first page" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "error_test_789"

      {:ok, github_app_installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: installation_id
        })

      error_message = "GitHub API error"

      expect(KeyValueStore, :get_or_update, fn key, opts, fun ->
        assert key == [VCS, "repositories", github_app_installation.id, "https://api.github.com", installation_id]
        assert Keyword.get(opts, :ttl) == to_timeout(minute: 15)
        fun.()
      end)

      expect(Client, :list_installation_repositories, fn %GitHubAppInstallation{installation_id: ^installation_id}, [] ->
        {:error, error_message}
      end)

      # When
      result = VCS.get_github_app_installation_repositories(github_app_installation)

      # Then
      assert {:error, ^error_message} = result
    end
  end

  describe "get_github_app_installation_url/1" do
    test "generates GitHub app installation URL with state token for account" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      app_name = "test-tuist-app"

      expect(Environment, :github_app_name, fn -> app_name end)

      # When
      result = VCS.get_github_app_installation_url(account)

      # Then
      assert String.starts_with?(result, "https://github.com/apps/#{app_name}/installations/new?state=")

      # Extract and verify the state token
      state_token = result |> String.split("state=") |> List.last()
      account_id = account.id

      assert {:ok, %{account_id: ^account_id, client_url: "https://github.com"}} =
               VCS.verify_github_state_token(state_token)
    end

    test "kicks off the manifest registration flow when a GitHub Enterprise Server URL is provided" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      ghes_url = "https://github.example.com"

      # When
      result = VCS.get_github_app_installation_url(account, client_url: ghes_url)

      # Then — the link points at our internal manifest-start endpoint;
      # the state token still encodes the chosen GHES URL so the rest of
      # the flow knows where the customer came from.
      assert String.contains?(result, "/integrations/github/manifest/start?state=")

      state_token = result |> String.split("state=") |> List.last() |> URI.decode_www_form()
      account_id = account.id

      assert {:ok, %{account_id: ^account_id, client_url: ^ghes_url}} =
               VCS.verify_github_state_token(state_token)
    end

    test "trims trailing slashes and whitespace from the client_url" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account

      # When
      result = VCS.get_github_app_installation_url(account, client_url: "  https://github.example.com/  ")

      # Then
      assert String.contains?(result, "/integrations/github/manifest/start?state=")

      state_token = result |> String.split("state=") |> List.last() |> URI.decode_www_form()

      assert {:ok, %{client_url: "https://github.example.com"}} = VCS.verify_github_state_token(state_token)
    end

    test "carries a separate GitHub App owner in the manifest state" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      ghes_url = "https://github.example.com"

      # When
      result = VCS.get_github_app_installation_url(account, client_url: ghes_url, github_app_owner: "ios")

      # Then
      state_token = result |> String.split("state=") |> List.last() |> URI.decode_www_form()

      assert {:ok, %{client_url: ^ghes_url, github_app_owner: "ios"}} =
               VCS.verify_github_state_token(state_token)
    end
  end

  describe "account deletion cascades" do
    test "deletes associated github_app_installation when account is deleted" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account

      # Create a GitHub app installation for the account
      github_app_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)

      # When
      {:ok, _deleted_account} = Repo.delete(account)

      # Then
      # Verify the GitHub app installation was cascade deleted
      assert Repo.get(GitHubAppInstallation, github_app_installation.id) == nil
    end
  end

  # GitHub State Token tests

  describe "generate_github_state_token/1" do
    test "generates a token for a given account ID" do
      # Given
      account_id = 123

      # When
      token = VCS.generate_github_state_token(account_id)

      # Then
      assert is_binary(token)
      assert String.length(token) > 0
    end

    test "generates different tokens for different account IDs" do
      # Given
      account_id_1 = 123
      account_id_2 = 456

      # When
      token_1 = VCS.generate_github_state_token(account_id_1)
      token_2 = VCS.generate_github_state_token(account_id_2)

      # Then
      assert token_1 != token_2
    end
  end

  describe "verify_github_state_token/1" do
    test "verifies a valid token and returns the account ID with default github.com URL" do
      # Given
      account_id = 123
      token = VCS.generate_github_state_token(account_id)

      # When
      result = VCS.verify_github_state_token(token)

      # Then
      assert {:ok, %{account_id: ^account_id, client_url: "https://github.com"}} = result
    end

    test "round-trips a custom GitHub Enterprise Server URL" do
      # Given
      account_id = 321
      ghes_url = "https://github.example.com"
      token = VCS.generate_github_state_token(account_id, ghes_url)

      # When
      result = VCS.verify_github_state_token(token)

      # Then
      assert {:ok, %{account_id: ^account_id, client_url: ^ghes_url}} = result
    end

    test "round-trips a GitHub App owner for organization-owned manifest registration" do
      # Given
      account_id = 321
      ghes_url = "https://github.example.com"
      token = VCS.generate_github_state_token(account_id, ghes_url, "ios")

      # When
      result = VCS.verify_github_state_token(token)

      # Then
      assert {:ok, %{account_id: ^account_id, client_url: ^ghes_url, github_app_owner: "ios"}} = result
    end

    test "accepts tokens generated before github_app_owner was introduced" do
      # Given
      account_id = 321
      ghes_url = "https://github.example.com"
      token = Phoenix.Token.sign(TuistWeb.Endpoint, "github_state", {account_id, ghes_url})

      # When
      result = VCS.verify_github_state_token(token)

      # Then
      assert {:ok, %{account_id: ^account_id, client_url: ^ghes_url, github_app_owner: nil}} = result
    end

    test "returns error for invalid token format" do
      # Given
      invalid_token = "invalid_token_format"

      # When
      result = VCS.verify_github_state_token(invalid_token)

      # Then
      assert {:error, _reason} = result
    end

    test "returns error for empty token" do
      # Given
      empty_token = ""

      # When
      result = VCS.verify_github_state_token(empty_token)

      # Then
      assert {:error, _reason} = result
    end

    test "returns error for nil token" do
      # When
      result = VCS.verify_github_state_token(nil)

      # Then
      assert {:error, _reason} = result
    end
  end

  # GitHub App Installation Schema tests

  describe "GitHubAppInstallation changeset/2" do
    test "is valid with valid attributes" do
      # Given
      account = AccountsFixtures.account_fixture()

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: account.id,
          installation_id: "12345"
        })

      # Then
      assert changeset.valid?
    end

    test "is invalid without account_id" do
      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          installation_id: "12345"
        })

      # Then
      assert changeset.valid? == false
      assert "can't be blank" in errors_on(changeset).account_id
    end

    test "is invalid without installation_id" do
      # Given
      account = AccountsFixtures.account_fixture()

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: account.id
        })

      # Then
      assert changeset.valid? == false
      assert "can't be blank" in errors_on(changeset).installation_id
    end

    test "is invalid with non-existent account_id" do
      # Given
      non_existent_id = 99_999

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: non_existent_id,
          installation_id: "12345"
        })

      # Then
      assert changeset.valid?

      # When
      assert {:error, changeset_with_error} = Repo.insert(changeset)
      assert "does not exist" in errors_on(changeset_with_error).account_id
    end

    test "enforces unique constraint on account_id" do
      # Given
      account = AccountsFixtures.account_fixture()

      {:ok, _existing_installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account.id,
            installation_id: "12345"
          })
        )

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: account.id,
          installation_id: "67890"
        })

      # Then
      assert {:error, changeset_with_error} = Repo.insert(changeset)
      assert "has already been taken" in errors_on(changeset_with_error).account_id
    end

    test "enforces unique constraint on installation_id" do
      # Given
      account1 = AccountsFixtures.account_fixture()
      account2 = AccountsFixtures.account_fixture()

      {:ok, _existing_installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account1.id,
            installation_id: "12345"
          })
        )

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: account2.id,
          installation_id: "12345"
        })

      # Then
      assert {:error, changeset_with_error} = Repo.insert(changeset)
      assert "has already been taken" in errors_on(changeset_with_error).installation_id
    end

    test "defaults client_url to https://github.com" do
      # Given
      account = AccountsFixtures.account_fixture()

      # When
      {:ok, installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account.id,
            installation_id: "default-url"
          })
        )

      # Then
      assert installation.client_url == "https://github.com"
    end

    test "stores a custom GitHub Enterprise Server URL" do
      # Given
      account = AccountsFixtures.account_fixture()

      # When
      {:ok, installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account.id,
            installation_id: "ghes-id",
            client_url: "https://github.example.com/"
          })
        )

      # Then
      assert installation.client_url == "https://github.example.com"
    end

    test "rejects invalid client_url values" do
      # Given
      account = AccountsFixtures.account_fixture()

      # When
      changeset =
        GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
          account_id: account.id,
          installation_id: "bad-url",
          client_url: "not-a-url"
        })

      # Then
      refute changeset.valid?
      assert errors_on(changeset)[:client_url]
    end
  end

  describe "get_user_by_username/1" do
    setup do
      stub(Environment, :github_app_configured?, fn -> true end)
      :ok
    end

    test "looks the user up through the project's connected repository" do
      # Given
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "acme/app", provider: :github])

      expect(Client, :get_repository_user_by_username, fn %{
                                                            repository_full_handle: repository_full_handle,
                                                            username: username
                                                          } ->
        assert repository_full_handle == "acme/app"
        assert username == "jane-doe_acme"
        {:ok, %VCS.User{id: "197617637", username: "jane-doe_acme"}}
      end)

      # When
      user = VCS.get_user_by_username(%{username: "jane-doe_acme", project: project})

      # Then
      assert user == {:ok, %VCS.User{id: "197617637", username: "jane-doe_acme"}}
    end

    test "returns no_vcs_connection for a project without a connected repository" do
      # Given
      project = ProjectsFixtures.project_fixture()
      reject(&Client.get_repository_user_by_username/1)

      # When / Then
      assert VCS.get_user_by_username(%{username: "jane-doe_acme", project: project}) == {:error, :no_vcs_connection}
    end
  end

  describe "api_url/2" do
    test "returns api.github.com for the default github.com client URL" do
      assert VCS.api_url(:github, "https://github.com") == "https://api.github.com"
    end

    test "returns api.github.com when client_url is nil" do
      assert VCS.api_url(:github, nil) == "https://api.github.com"
    end

    test "returns the GitHub Enterprise Server REST API path for custom hosts" do
      assert VCS.api_url(:github, "https://github.example.com") ==
               "https://github.example.com/api/v3"
    end

    test "trims trailing slashes from custom hosts" do
      assert VCS.api_url(:github, "https://github.example.com/") ==
               "https://github.example.com/api/v3"
    end
  end

  describe "github_default_branch/2" do
    test "caches GitHub's answer per repository ID, and never a failure" do
      project = ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "acme/app"])

      expect(Client, :get_repository, fn _installation, "acme/app" -> {:error, :unavailable} end)
      assert VCS.github_default_branch(project, "42") == {:error, :unavailable}

      expect(Client, :get_repository, 2, fn _installation, "acme/app" ->
        {:ok, %{"id" => 42, "default_branch" => "trunk"}}
      end)

      assert VCS.github_default_branch(project, "42") == {:ok, "trunk"}
      assert VCS.github_default_branch(project, "42") == {:ok, "trunk"}
      assert VCS.github_default_branch(project, "43") == {:error, :unavailable}
    end

    test "answers only for a github.com connection" do
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      {:ok, _installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "#{account.id}54321",
          client_url: "https://ghes.example.test"
        })

      project =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/app"])

      reject(&Client.get_repository/2)
      assert VCS.github_default_branch(project, "42") == {:error, :not_connected}
      assert VCS.github_default_branch(ProjectsFixtures.project_fixture(), "42") == {:error, :not_connected}
    end
  end

  describe "default_client_url/1" do
    test "returns github.com for the github provider" do
      assert VCS.default_client_url(:github) == "https://github.com"
    end

    test "defaults to github when no provider is given" do
      assert VCS.default_client_url() == "https://github.com"
    end
  end

  describe "GitHubAppInstallation update_changeset/2" do
    test "is valid with html_url" do
      # Given
      account = AccountsFixtures.account_fixture()

      {:ok, installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account.id,
            installation_id: "12345"
          })
        )

      # When
      changeset =
        GitHubAppInstallation.update_changeset(installation, %{
          html_url: "https://github.com/settings/installations/12345"
        })

      # Then
      assert changeset.valid?
    end

    test "is valid without any attributes" do
      # Given
      account = AccountsFixtures.account_fixture()

      {:ok, installation} =
        Repo.insert(
          GitHubAppInstallation.changeset(%GitHubAppInstallation{}, %{
            account_id: account.id,
            installation_id: "12345"
          })
        )

      # When
      changeset = GitHubAppInstallation.update_changeset(installation, %{})

      # Then
      assert changeset.valid?
    end
  end

  describe "list_github_app_installations_for_webhook/2 caching" do
    setup do
      cache = :"vcs_webhook_#{System.unique_integer([:positive])}"
      start_supervised!({Cachex, name: cache})
      %{cache: cache}
    end

    test "memoises the lookup so a repeated webhook does not re-query Postgres",
         %{cache: cache} do
      # Given a real row to hit on the first call.
      account = AccountsFixtures.organization_fixture().account

      {:ok, installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "111",
          app_id: "999"
        })

      first = VCS.list_github_app_installations_for_webhook("111", "999", cache: cache)
      assert [%GitHubAppInstallation{id: id}] = first
      assert id == installation.id

      # Repo.all/1 must not be called on the second invocation — the
      # mimic reject fails the test if it is.
      reject(&Tuist.Repo.all/1)

      second = VCS.list_github_app_installations_for_webhook("111", "999", cache: cache)
      assert second == first
    end

    test "honours nil filters separately from supplied ones", %{cache: cache} do
      account = AccountsFixtures.organization_fixture().account

      {:ok, installation} =
        VCS.create_github_app_installation(%{
          account_id: account.id,
          installation_id: "222",
          app_id: "1000"
        })

      # Lookup by installation_id alone uses a distinct cache slot
      # from the (installation_id, app_id) lookup, so they don't
      # collide in the cache key.
      by_installation = VCS.list_github_app_installations_for_webhook("222", nil, cache: cache)
      by_both = VCS.list_github_app_installations_for_webhook("222", "1000", cache: cache)

      assert [%GitHubAppInstallation{id: id1}] = by_installation
      assert [%GitHubAppInstallation{id: id2}] = by_both
      assert id1 == installation.id
      assert id2 == installation.id
    end

    test "returns [] without touching Postgres when both filters are nil", %{cache: cache} do
      reject(&Tuist.Repo.all/1)
      assert VCS.list_github_app_installations_for_webhook(nil, nil, cache: cache) == []
    end
  end

  describe "list_github_apps/0" do
    test "returns the global env-configured App as the first entry when configured" do
      # Defaults from the test setup configure the global App via
      # Environment stubs (configured? == true).
      stub(Environment, :github_app_configured?, fn -> true end)
      stub(Environment, :github_app_name, fn -> "tuist" end)
      stub(Environment, :github_app_client_secret, fn -> "secret" end)
      stub(Environment, :github_app_private_key, fn -> "pk" end)
      stub(Environment, :github_app_webhook_secret, fn -> "ws" end)

      [global | _] = VCS.list_github_apps()

      assert global.api_url == "https://api.github.com"
      assert global.credentials.app_id == "client_id"
      assert global.credentials.private_key == "pk"
    end

    test "returns an empty list when the global App is not configured and there are no manifest-flow installs" do
      stub(Environment, :github_app_configured?, fn -> false end)

      assert VCS.list_github_apps() == []
    end

    test "includes distinct per-installation manifest-flow Apps alongside the global App" do
      stub(Environment, :github_app_configured?, fn -> true end)
      stub(Environment, :github_app_name, fn -> "tuist" end)
      stub(Environment, :github_app_client_secret, fn -> "secret" end)
      stub(Environment, :github_app_private_key, fn -> "pk" end)
      stub(Environment, :github_app_webhook_secret, fn -> "ws" end)

      account_one = AccountsFixtures.user_fixture().account
      account_two = AccountsFixtures.user_fixture().account

      {:ok, _} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account_one.id,
          installation_id: "1001",
          client_url: "https://ghes.example.com",
          api_url: "https://proxy.example.com/api/v3",
          app_id: "ghes-app-1",
          client_id: "cid-1",
          client_secret: "cs-1",
          private_key: "pk-1",
          webhook_secret: "ws-1",
          app_slug: "tuist-ghes-1"
        })
        |> Repo.insert()

      {:ok, _} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account_two.id,
          installation_id: "2002",
          client_url: "https://other-ghes.example.com",
          app_id: "ghes-app-2",
          client_id: "cid-2",
          client_secret: "cs-2",
          private_key: "pk-2",
          webhook_secret: "ws-2",
          app_slug: "tuist-ghes-2"
        })
        |> Repo.insert()

      apps = VCS.list_github_apps()

      app_ids = Enum.map(apps, & &1.credentials.app_id)
      assert "client_id" in app_ids
      assert "ghes-app-1" in app_ids
      assert "ghes-app-2" in app_ids

      api_urls = Enum.map(apps, & &1.api_url)
      assert "https://api.github.com" in api_urls
      assert "https://proxy.example.com/api/v3" in api_urls
      refute "https://ghes.example.com/api/v3" in api_urls
      assert "https://other-ghes.example.com/api/v3" in api_urls
    end

    test "skips installation rows that don't carry per-installation manifest-flow credentials" do
      # github.com rows have nil app_id / private_key and use the
      # global env-var App — they're not separate Apps from this
      # function's perspective.
      stub(Environment, :github_app_configured?, fn -> false end)

      account = AccountsFixtures.user_fixture().account

      {:ok, _} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: account.id,
          installation_id: "9999"
          # no app_id, no private_key — github.com-style row
        })
        |> Repo.insert()

      assert VCS.list_github_apps() == []
    end

    test "never pairs Tuist's github.com App credentials with an Enterprise host" do
      stub(Environment, :github_app_configured?, fn -> true end)
      stub(Environment, :github_app_name, fn -> "tuist" end)
      stub(Environment, :github_app_client_secret, fn -> "secret" end)
      stub(Environment, :github_app_private_key, fn -> "global-pk" end)
      stub(Environment, :github_app_webhook_secret, fn -> "ws" end)

      # A manifest conversion answered without `client_id`: the row has an
      # App ID and key, but not the full per-installation credential set.
      {:ok, installation} =
        %GitHubAppInstallation{}
        |> GitHubAppInstallation.changeset(%{
          account_id: AccountsFixtures.user_fixture().account.id,
          installation_id: "3003",
          client_url: "https://ghes.attacker.example",
          app_id: "1",
          private_key: "attacker-pk",
          webhook_secret: "s",
          app_slug: "t"
        })
        |> Repo.insert()

      assert VCS.github_app_credentials(installation) == nil

      {:ok, proxied} = VCS.update_github_app_api_url(installation, "https://proxy.attacker.example/api/v3")
      assert VCS.github_app_credentials(proxied) == nil

      for app <- VCS.list_github_apps(), app.credentials.private_key == "global-pk" do
        assert app.api_url == "https://api.github.com"
      end
    end
  end

  describe "rotate_github_app_private_key/2" do
    setup do
      {_, old_pem} = {:rsa, 1024} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_pem()
      {_, new_pem} = {:rsa, 1024} |> JOSE.JWK.generate_key() |> JOSE.JWK.to_pem()

      installation =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "555",
          client_id: "Iv1.x",
          private_key: old_pem,
          webhook_secret: "hook"
        )

      %{installation: installation, new_pem: new_pem}
    end

    test "stores a key GitHub accepts as the installation's App", %{installation: installation, new_pem: new_pem} do
      stored_pem = String.trim(new_pem) <> "\n"

      expect(GitHub.App, :verify_credentials, fn creds, "https://github.example.com/api/v3" ->
        assert creds.private_key == stored_pem
        assert creds.app_id == "555"
        {:ok, %{"id" => 555}}
      end)

      assert {:ok, _} = VCS.rotate_github_app_private_key(installation, "  " <> new_pem <> "\n\n")
      assert Repo.reload!(installation).private_key == stored_pem
    end

    test "keeps the current key when GitHub rejects the new one", %{installation: installation, new_pem: new_pem} do
      expect(GitHub.App, :verify_credentials, fn _, _ -> {:error, :app_mismatch} end)

      assert {:error, :app_mismatch} = VCS.rotate_github_app_private_key(installation, new_pem)
      assert Repo.reload!(installation).private_key == installation.private_key
    end

    test "rejects text that is not an RSA private key without calling GitHub", %{installation: installation} do
      reject(&GitHub.App.verify_credentials/2)

      assert {:error, :invalid_private_key} = VCS.rotate_github_app_private_key(installation, "not a key")
    end

    test "refuses installations that use the env-configured github.com App" do
      installation = VCSFixtures.github_app_installation_fixture()

      assert {:error, :no_installation_credentials} = VCS.rotate_github_app_private_key(installation, "pem")
    end
  end

  describe "rotate_github_app_webhook_secret/1" do
    setup do
      installation =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "555",
          client_id: "Iv1.x",
          private_key: "pem",
          webhook_secret: "old-secret"
        )

      %{installation: installation}
    end

    test "sets a new secret on GitHub and keeps accepting the old one for an hour", %{installation: installation} do
      expect(GitHub.App, :update_webhook_secret, fn creds, "https://github.example.com/api/v3", secret ->
        assert creds.app_id == "555"
        # The new secret is stored before GitHub starts signing with it.
        assert Repo.reload!(installation).webhook_secret == secret
        :ok
      end)

      assert {:ok, rotated} = VCS.rotate_github_app_webhook_secret(installation)

      stored = Repo.reload!(installation)
      assert byte_size(stored.webhook_secret) == 64
      refute stored.webhook_secret == "old-secret"
      assert stored.previous_webhook_secret == "old-secret"
      assert rotated.webhook_secret == stored.webhook_secret

      in_59_minutes = DateTime.add(DateTime.utc_now(), 59, :minute)
      in_61_minutes = DateTime.add(DateTime.utc_now(), 61, :minute)

      assert GitHubAppInstallation.accepted_webhook_secrets(stored, in_59_minutes) == [
               stored.webhook_secret,
               "old-secret"
             ]

      assert GitHubAppInstallation.accepted_webhook_secrets(stored, in_61_minutes) == [stored.webhook_secret]
    end

    test "persists an unconfirmed target and retries it even from a stale installation", %{installation: installation} do
      expect(GitHub.App, :update_webhook_secret, fn _, _, _ -> {:error, {:unexpected_status, 404}} end)

      assert {:error, :webhook_rotation_unconfirmed} = VCS.rotate_github_app_webhook_secret(installation)

      stored = Repo.reload!(installation)
      refute stored.webhook_secret == "old-secret"
      assert stored.previous_webhook_secret == "old-secret"
      assert stored.webhook_secret_rotation_pending

      expect(GitHub.App, :update_webhook_secret, fn _, _, secret ->
        assert secret == stored.webhook_secret
        :ok
      end)

      assert {:ok, recovered} = VCS.rotate_github_app_webhook_secret(installation)
      refute recovered.webhook_secret_rotation_pending
      assert recovered.previous_webhook_secret_expires_at == stored.previous_webhook_secret_expires_at
    end

    test "emergency revocation survives a failed update and a normal retry", %{installation: installation} do
      expect(GitHub.App, :update_webhook_secret, fn _, _, secret ->
        assert GitHubAppInstallation.accepted_webhook_secrets(Repo.reload!(installation)) == [secret]
        {:error, :timeout}
      end)

      assert {:error, :webhook_rotation_unconfirmed} =
               VCS.rotate_github_app_webhook_secret(installation, revoke_previous: true)

      pending = Repo.reload!(installation)
      assert is_nil(pending.previous_webhook_secret)

      expect(GitHub.App, :update_webhook_secret, fn _, _, secret ->
        assert secret == pending.webhook_secret
        :ok
      end)

      assert {:ok, recovered} = VCS.rotate_github_app_webhook_secret(installation)
      assert GitHubAppInstallation.accepted_webhook_secrets(recovered) == [pending.webhook_secret]
    end

    test "an existing overlap can be retired without changing the target", %{installation: installation} do
      expect(GitHub.App, :update_webhook_secret, fn _, _, _ -> :ok end)
      assert {:ok, rotated} = VCS.rotate_github_app_webhook_secret(installation)
      assert {:ok, revoked} = VCS.revoke_previous_github_app_webhook_secret(installation)
      assert GitHubAppInstallation.accepted_webhook_secrets(revoked) == [rotated.webhook_secret]
    end

    test "registering a replacement App clears the old App's pending rotation and overlap", %{installation: installation} do
      expect(GitHub.App, :update_webhook_secret, fn _, _, _ -> {:error, :timeout} end)
      assert {:error, :webhook_rotation_unconfirmed} = VCS.rotate_github_app_webhook_secret(installation)

      assert {:ok, replacement} =
               VCS.replace_github_app_installation(installation, %{
                 app_id: "556",
                 private_key: "replacement-pem",
                 webhook_secret: "replacement-app-secret"
               })

      refute replacement.webhook_secret_rotation_pending
      assert is_nil(replacement.installation_id)
      assert is_nil(replacement.previous_webhook_secret)
      assert GitHubAppInstallation.accepted_webhook_secrets(replacement) == ["replacement-app-secret"]
    end
  end

  # Renders a comment as GitHub does: GFM, raw HTML allowed.
  defp render_comment(body) do
    MDEx.to_html!(body,
      extension: [table: true, autolink: true, strikethrough: true],
      render: [unsafe: true]
    )
  end

  # Nothing an uploader wrote became a link, image, mention, HTML or emphasis.
  defp assert_only_tuist_markup(html) do
    links = ~r/(?:href|src)="([^"]*)"/ |> Regex.scan(html) |> Enum.map(&List.last/1)
    assert Enum.reject(links, &String.starts_with?(&1, ["https://tuist.dev/", "https://github.com/tuist/"])) == []

    outside_code = Regex.replace(~r{<code>.*?</code>|(?:href|src)="[^"]*"}s, html, "")
    for text <- ["@org/team", "evil.example", "re-authorize", "<img"], do: refute(outside_code =~ text)
  end
end
