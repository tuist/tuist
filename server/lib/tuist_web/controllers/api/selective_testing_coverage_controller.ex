defmodule TuistWeb.API.SelectiveTestingCoverageController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Projects.Project
  alias Tuist.TestImpactAnalysis.Baselines
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Selections
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.Tests.TestImpact.Baseline
  alias TuistWeb.API.Schemas.Tests.TestImpact.Run
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  # The first CLI that undoes its module-hash skips when the run policy runs
  # every test.
  @undoes_hash_skips_minimum_cli_version Version.parse!("4.221.0-canary.109")

  # A skip list can name every skipped test, tens of MB at 200k tests.
  plug(TuistWeb.Plugs.GzipResponsePlug when action in [:create_run])

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.LoaderPlug)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :test)

  tags ["Tests"]

  @path_parameters [
    account_handle: [
      in: :path,
      type: :string,
      required: true,
      description: "The handle of the project's account."
    ],
    project_handle: [
      in: :path,
      type: :string,
      required: true,
      description: "The handle of the project."
    ]
  ]

  # Every client sends at most 5,000 changed files. Uncommitted files have no
  # client cap, but the run decides from all of them: the server stores only
  # 100 (`Storage.create_run/1`), so capping the request there would turn a
  # checkout with a few hundred dirty files into a run of every test. Past
  # 5,000 they'd make the diff too large anyway.
  @files_limit 5_000
  # A Git object id: 40 hexadecimal characters, 64 with SHA-256.
  @blob_length 64

  @path_schema %Schema{type: :string, maxLength: 4_096, description: "The repository-relative path."}

  @xcode_schema %Schema{
    type: :object,
    description: "Xcode only: the scope the invocation tests.",
    properties: %{
      scheme: %Schema{type: :string, description: "The scheme being tested."},
      test_plan: %Schema{type: :string, description: "The test plan being run."},
      destination: %Schema{type: :string, description: "The destination the tests run on."}
    }
  }

  @scope_schema %Schema{
    type: :string,
    minLength: 1,
    maxLength: 1_024,
    description:
      "The stable test invocation scope, matching `scheme` on its test reports. For example, a workspace test group. Takes precedence over the legacy `xcode.scheme`, `mix.scheme` and `gradle.scheme`. Omitted for clients that use an unscoped baseline."
  }

  @mix_schema %Schema{
    type: :object,
    description: "Mix only: the scope the invocation tests.",
    properties: %{
      scheme: %Schema{
        type: :string,
        description:
          "The execution variant `mix tuist.test --scheme` names, such as a database version. Only a baseline of the same scheme is picked; absent, any."
      },
      app: %Schema{type: :string, description: "The OTP application whose suite runs, for display."}
    }
  }

  @gradle_schema %Schema{
    type: :object,
    description: "Gradle only: the scope the invocation tests.",
    properties: %{
      scheme: %Schema{
        type: :string,
        description:
          "The root project's name, which Gradle coverage runs record as their `scheme`. Only a baseline of the same scheme is picked; absent, any."
      }
    }
  }

  operation(:baseline,
    summary: "Resolve the baseline for coverage-based test selection.",
    description:
      "Returns the nearest ancestor of the checked-out commit with a full run of the scheme on the same platform in the last 31 days, and whether the diff between the two is already stored. Returns a reason instead when there's none, including `not_enabled` when test impact analysis isn't enabled for the project, after which the client runs default selective testing.",
    operation_id: "resolveTestImpactBaseline",
    parameters: @path_parameters,
    request_body:
      {"Baseline params", "application/json",
       %Schema{
         title: "ResolveTestImpactBaselineParams",
         type: :object,
         properties: %{
           build_system: %Schema{
             type: :string,
             description: "The build system, `xcode` first. A plain string so new build systems don't need a new client."
           },
           commit_sha: %Schema{
             type: :string,
             description:
               "The checked-out commit, such as GitHub's synthetic merge commit on `pull_request` runs. It keys the stored diff."
           },
           parent_shas: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The parents of the checked-out commit (the pull request head and the base-branch tip) when it's a merge commit the server's history doesn't have. The walk then starts from both."
           },
           ancestor_shas: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The checked-out commit's ancestors the client has locally, nearest first, at most 200 (the rest are ignored). Sent on the retry after `history_unknown`, once the client deepened its checkout by 100 commits. The walk also starts from every one of them the server's history has. A known ancestor's distance from the checkout is its position in the list: exact for linear history, approximate across merges."
           },
           platform: %Schema{
             type: :string,
             description:
               "The platform the tests run on. Only a baseline on the same platform is picked. Absent where the build system has none."
           },
           scope: @scope_schema,
           xcode: @xcode_schema,
           mix: @mix_schema,
           gradle: @gradle_schema
         },
         required: [:build_system, :commit_sha]
       }},
    responses: %{
      ok: {"The baseline, or why there's none", "application/json", Baseline},
      unauthorized: {"You need to be authenticated", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      bad_request: {"The request parameters are invalid", "application/json", Error}
    }
  )

  def baseline(%{assigns: %{selected_project: selected_project}} = conn, _params) do
    if Coverage.supported?(selected_project) do
      json(conn, resolve_baseline(selected_project, conn.body_params))
    else
      json(conn, %{baseline_sha: nil, reason: "not_enabled", diff_cached: false})
    end
  end

  defp resolve_baseline(project, params) do
    commit_sha = params.commit_sha

    scope = %{
      commit_sha: commit_sha,
      parent_shas: Map.get(params, :parent_shas) || [],
      ancestor_shas: Map.get(params, :ancestor_shas) || [],
      platform: Map.get(params, :platform),
      scheme: BuildSystem.scheme(params)
    }

    case Baselines.resolve(project, scope) do
      # Never cached: the client then sends the diff it computes, and the
      # runs request decides from it rather than from a stored copy that a
      # replica behind the write may not hold yet.
      {:ok, %{sha: baseline_sha}} ->
        %{baseline_sha: baseline_sha, diff_cached: false}

      {:error, reason} ->
        %{baseline_sha: nil, reason: Atom.to_string(reason), diff_cached: false}
    end
  end

  operation(:create_run,
    summary: "Create an impact run for coverage-based test selection.",
    description:
      "Decides which tests one `tuist test` invocation runs. With a baseline, the server stores or reuses the diff, applies the impact analysis rules, and returns the tests not to run. Without one, it records a fallback with the client's reason. On `fallback`, an error, or when the request times out, the client runs default selective testing.",
    operation_id: "createTestImpactRun",
    parameters: @path_parameters,
    request_body:
      {"Impact run params", "application/json",
       %Schema{
         title: "CreateTestImpactRunParams",
         type: :object,
         properties: %{
           build_system: %Schema{
             type: :string,
             description: "The build system, `xcode` first, then `gradle`, `mix` and `cargo`. Recorded on the impact run."
           },
           head_sha: %Schema{
             type: :string,
             description:
               "The pull request head, or the checked-out commit outside pull requests. Used for display and branch history."
           },
           commit_sha: %Schema{
             type: :string,
             description:
               "The checked-out commit the diff ran against, such as the synthetic merge commit. Defaults to `head_sha`. Keys the diff."
           },
           parent_shas: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The parents of the checked-out commit, as sent to the baseline request, so the server can resolve the same baseline again."
           },
           ancestor_shas: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The checked-out commit's ancestors, as sent to the baseline request, so the server can resolve the same baseline again."
           },
           baseline_sha: %Schema{
             type: :string,
             description: "The baseline the baseline request returned. When absent, `fallback_reason` says why."
           },
           resolve_baseline: %Schema{
             type: :boolean,
             description:
               "Without `baseline_sha`: the server resolves the baseline itself, as the baseline request does, and takes the diff from both commits' files it stores (uploaded with `uploadCommitFiles`), so the client needs neither the baseline request nor `changed_files`: a dirty checkout sends its `uncommitted_files`, which the server lays over that diff (a client without them sends its uncommitted changes as `changed_files` marked `dirty`). When either commit's files aren't stored, the run falls back, with `fallback_reason` or `diff_unavailable`."
           },
           fallback_reason: %Schema{
             type: :string,
             description:
               "The baseline request's reason, or `history_unavailable` when deepening didn't reach the baseline within its budget. The server records a fallback without running the rules. With `resolve_baseline`, why the client couldn't store the checked-out commit's files (`commit_files_pending` while they're being written, `commit_files_unavailable` when the upload failed or there's no remote URL): the reason recorded when the server finds a baseline but can't diff the stored files."
           },
           changed_files: %Schema{
             type: :array,
             description:
               "The files that differ between the baseline and the checked-out commit, plus dirty and untracked files. Sent when the baseline request said the diff isn't cached, or when the checkout is dirty. At most 5,000 entries: past that, the first 5,000 in path order, with the total in `changed_files_count`.",
             maxItems: @files_limit,
             items: %Schema{
               type: :object,
               properties: %{
                 path: @path_schema,
                 status: %Schema{type: :string, description: "The change, as `git diff --raw` reports it."},
                 blob: %Schema{
                   type: :string,
                   maxLength: @blob_length,
                   description: "The file's blob in the checkout. Required except for deleted files."
                 },
                 affected_modules: %Schema{
                   type: :array,
                   items: %Schema{type: :string},
                   description:
                     "The test modules the file is test code of, from the client's project graph; empty when it's none's. A module that gained a file (status `A`) is never skipped whole, so a test the file adds runs. Selection doesn't otherwise read it: a changed file no coverage evidence includes selects nothing unless it's a tracked file."
                 },
                 dirty: %Schema{
                   type: :boolean,
                   description:
                     "Whether the change is uncommitted: the working tree differs from the checked-out commit for this tracked file. A dirty checkout's run keeps these files to show them, marked as uncommitted. Absent from older clients, which don't tell."
                 }
               },
               required: [:path, :status]
             }
           },
           changed_files_count: %Schema{
             type: :integer,
             description:
               "Sent with `changed_files`: the total number of changed files, larger than the list when it was capped."
           },
           uncommitted_files: %Schema{
             type: :array,
             description:
               "Every tracked file the working tree changed, whether or not it differs from the baseline, sent on every run from a dirty checkout, fallbacks included. With it the run can become a baseline: the server lays these files over the diff of later checkouts, so a lock file a CI job regenerates the same way each time is no change. Absent from older clients, whose dirty runs never become baselines. The run keeps at most the first 100 in path order; one that sent more never becomes a baseline.",
             maxItems: @files_limit,
             items: %Schema{
               type: :object,
               properties: %{
                 path: @path_schema,
                 status: %Schema{
                   type: :string,
                   maxLength: 1,
                   description: "The change against the checked-out commit (`A`, `M`, `D`, `T`)."
                 },
                 blob: %Schema{
                   type: :string,
                   maxLength: @blob_length,
                   description: "The working tree's blob, empty or absent when deleted."
                 },
                 head_blob: %Schema{
                   type: :string,
                   maxLength: @blob_length,
                   description:
                     "The checked-out commit's blob of the path, empty or absent when the working tree added it."
                 }
               },
               required: [:path, :status]
             }
           },
           dirty: %Schema{
             type: :boolean,
             default: false,
             description:
               "Whether the checkout had uncommitted changes. Selection applies as on a clean checkout: evidence is matched by blob, so the `changed_files` marked `dirty`, with their working-tree blobs, are decided like committed ones, tracked files included. The diff is kept with the run rather than as the commit's, and so are the files marked `dirty`."
           },
           modules: %Schema{
             type: :array,
             description:
               "Every test module in scope: what the invocation asked for, each marked `skipped` when the client skipped it because its hash matched. The rules decide the tests of the modules not skipped. The baseline's tests in skipped modules count as requested and skipped, and are never run. When every module is skipped, the server records a selection of nothing, without a diff or the rules.",
             items: %Schema{
               type: :object,
               properties: %{
                 name: %Schema{type: :string, description: "The test module."},
                 skipped: %Schema{
                   type: :boolean,
                   description: "Whether the client skipped the module because its hash matched. Defaults to false."
                 }
               },
               required: [:name]
             }
           },
           platform: %Schema{
             type: :string,
             description: "The platform the tests run on. Absent where the build system has none."
           },
           git_branch: %Schema{
             type: :string,
             description:
               "The git branch, shown on the overview and matched against the project's branch rules, which decide whether every test runs and at which level coverage is collected."
           },
           scope: @scope_schema,
           coverage_policy: %Schema{
             type: :string,
             enum: ["strict", "instrumented"],
             description:
               "Defaults to strict. Recorded on the impact run's build context. It no longer changes the decision: a changed file no coverage evidence includes selects nothing unless it's a tracked file, whatever the policy."
           },
           tracked_files: %Schema{
             type: :array,
             maxItems: 1000,
             items: %Schema{type: :string, maxLength: 256},
             description:
               "Tracked-file patterns the project configured, on top of the build system's defaults: repository-relative globs (`*`, `**`, `?`, `[...]`) a change to a file one matches falls back to every test (`tracked_file_changed`), for files that can affect tests without showing in coverage. A pattern starting with `!` excludes the files it matches, defaults included. The client resolves patterns written relative to the project's root. At most 1,000 patterns of at most 256 bytes. Recorded on the impact run."
           },
           paths: %Schema{
             type: :array,
             maxItems: 1000,
             items: %Schema{type: :string, maxLength: 256},
             description:
               "The project's coverage paths, as on the test report's `coverage` block: repository-relative globs where a pattern starting with `!` excludes. Changed files outside them neither select a test nor match a tracked-file pattern. At most 1,000 patterns of at most 256 bytes. Absent or empty means the whole repository. Recorded on the impact run."
           },
           xcode: @xcode_schema,
           mix: @mix_schema,
           gradle: @gradle_schema
         },
         required: [:build_system, :head_sha, :modules]
       }},
    responses: %{
      ok: {"The impact run", "application/json", Run},
      unauthorized: {"You need to be authenticated", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist or test impact analysis isn't enabled for it", "application/json", Error},
      bad_request: {"The request parameters are invalid", "application/json", Error}
    }
  )

  def create_run(%{assigns: %{selected_project: selected_project}} = conn, _params) do
    if Coverage.supported?(selected_project) do
      params = Map.put(conn.body_params, :keeps_hash_skips, keeps_hash_skips?(conn))
      {:ok, %{run: run, skipped_tests: skipped_tests}} = Runs.create(selected_project, params, actor(conn))
      json(conn, run_response(run, skipped_tests))
    else
      conn
      |> put_status(:not_found)
      |> json(%{message: "Test impact analysis isn't enabled for this project."})
    end
  end

  # Requests without a CLI version (other clients) and development builds
  # (`x.y.z`, which doesn't parse) count as current.
  defp keeps_hash_skips?(conn) do
    case Headers.get_cli_version(conn) do
      nil -> false
      cli_version -> Version.compare(cli_version, @undoes_hash_skips_minimum_cli_version) == :lt
    end
  end

  # Who the request authenticated as, never what the body claims.
  defp actor(conn) do
    {subject, token_id} =
      case Authentication.authenticated_subject(conn) do
        %User{} -> {"user", ""}
        %Project{} -> {"project", ""}
        %AuthenticatedAccount{token_id: token_id} -> {"account", to_string(token_id || "")}
      end

    user = Authentication.attributed_user(conn)

    %{
      auth_subject: subject,
      actor_account_id: (user && user.account && user.account.id) || 0,
      actor_user_id: user && user.id,
      auth_token_id: token_id
    }
  end

  defp coverage_scope(%{policy: %{"coverage" => scope}}), do: scope
  defp coverage_scope(_run), do: nil

  defp run_response(%{outcome: "selected"} = run, skipped_tests) do
    put_present(
      %{
        id: run.id,
        outcome: run.outcome,
        counts: %{requested: run.requested_count, selected: run.selected_count, skipped: run.skipped_count},
        skipped_tests: skipped_tests
      },
      :coverage_scope,
      coverage_scope(run)
    )
  end

  defp run_response(run, _skipped_tests) do
    %{id: run.id, outcome: run.outcome}
    |> put_present(:coverage_scope, coverage_scope(run))
    |> put_present(:reason, run.reason)
    |> put_present(:matched_path, run.matched_path)
    |> put_present(:matched_pattern, run.matched_pattern)
    |> put_present(:matched_pattern_default, Selections.matched_pattern_default?(run))
  end

  defp put_present(response, _key, value) when value in [nil, ""], do: response
  defp put_present(response, key, value), do: Map.put(response, key, value)
end
