defmodule TuistWeb.API.TestsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.IdempotentRequests
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.ReportDate
  alias Tuist.Tests
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Query, as: CoverageQuery
  alias Tuist.Tests.Coverage.Schemas, as: CoverageSchemas
  alias Tuist.Tests.Selections.Query, as: SelectionQuery
  alias Tuist.Tests.Selections.Schemas, as: SelectionSchemas
  alias Tuist.Tests.TestRunQuery
  alias Tuist.Tests.Workers.IngestTestReportWorker
  alias Tuist.Tests.XcresultProcessing
  alias Tuist.VCS.RemoteURL
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.BuildSystem
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.PaginationMetadata
  alias TuistWeb.API.Schemas.ReportActor
  alias TuistWeb.API.Schemas.Tests.Coverage, as: CoverageSchema
  alias TuistWeb.API.Schemas.Tests.StressNewTestsResult
  alias TuistWeb.API.Schemas.Tests.Test
  alias TuistWeb.API.Schemas.Tests.XcodeCoverage
  alias TuistWeb.Authentication
  alias TuistWeb.Plugs.ReportPublishingPlug

  require Logger

  plug(ReportPublishingPlug, {:preflight, :test} when action == :create)

  plug(TuistWeb.Plugs.CastAndValidate,
    json_render_error_v2: true,
    render_error: TuistWeb.RenderAPIErrorPlug
  )

  plug(TuistWeb.Plugs.ReportActorPlug when action == :create)
  plug(ReportPublishingPlug, :test when action == :create)
  plug(TuistWeb.Plugs.LoaderPlug when action != :create)
  plug(TuistWeb.API.Authorization.AuthorizationPlug, :test when action != :create)

  tags ["Tests"]

  operation(:index,
    summary: "List test runs for a project.",
    operation_id: "listTestRuns",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      git_branch: [
        in: :query,
        type: :string,
        description: "Filter by git branch."
      ],
      query: [
        in: :query,
        type: :string,
        description:
          ~s(Search query for richer filtering over `git_branch`, `scheme`, `status` and `selective_testing`. Supports exact matches with `field:"value"` and substring matches with `field~"value"`, except on `selective_testing`. Prefix a field with `-` to negate the filter, for example `-git_branch~"gh-readonly-queue"`. Query filters compose with the explicit query parameters using AND semantics.)
      ],
      status: [
        in: :query,
        type: %Schema{
          title: "TestRunStatus",
          type: :string,
          enum: ["success", "failure", "skipped"]
        },
        description: "Filter by test run status."
      ],
      scheme: [
        in: :query,
        type: :string,
        description: "Filter by scheme name."
      ],
      selective_testing: [
        in: :query,
        type: %Schema{
          title: "TestRunSelectiveTestingStrategy",
          type: :string,
          enum: ["coverage", "module_hash"]
        },
        description:
          "Filter by selective testing strategy: `coverage` (coverage-based test selection, fallbacks included) or `module_hash` (the default, which skips the test modules whose hash already passed)."
      ],
      page: [
        in: :query,
        type: %Schema{
          title: "TestRunsIndexPage",
          description: "The page number to return.",
          type: :integer,
          default: 1,
          minimum: 1
        }
      ],
      page_size: [
        in: :query,
        type: %Schema{
          title: "TestRunsIndexPageSize",
          description: "The maximum number of test runs to return in a single page.",
          type: :integer,
          default: 20,
          minimum: 1,
          maximum: 100
        }
      ]
    ],
    responses: %{
      ok:
        {"List of test runs", "application/json",
         %Schema{
           type: :object,
           properties: %{
             test_runs: %Schema{
               type: :array,
               items: %Schema{
                 type: :object,
                 properties: %{
                   id: %Schema{type: :string, format: :uuid, description: "The test run ID."},
                   actor: ReportActor,
                   duration: %Schema{type: :integer, description: "Duration in milliseconds."},
                   status: %Schema{
                     type: :string,
                     description:
                       "Run status: success, failure, skipped, in_progress, processing or failed_processing. More values can be added, so clients should accept unknown ones."
                   },
                   is_ci: %Schema{type: :boolean, description: "Whether the run was on CI."},
                   is_flaky: %Schema{type: :boolean, description: "Whether the run was flaky."},
                   scheme: %Schema{type: :string, nullable: true, description: "Build scheme."},
                   git_branch: %Schema{type: :string, nullable: true, description: "Git branch."},
                   git_commit_sha: %Schema{type: :string, nullable: true, description: "Git commit SHA."},
                   ran_at: %Schema{
                     type: :string,
                     format: :"date-time",
                     nullable: true,
                     description: "ISO 8601 timestamp."
                   },
                   total_test_count: %Schema{type: :integer, description: "Total number of test cases."},
                   ran_tests: %Schema{type: :integer, description: "Number of test cases that ran."},
                   skipped_tests: %Schema{type: :integer, description: "Number of skipped test cases."},
                   selective_testing_strategy: SelectionSchemas.strategy()
                 },
                 required: [:id, :duration, :status, :is_ci, :is_flaky]
               }
             },
             pagination_metadata: PaginationMetadata
           },
           required: [:test_runs, :pagination_metadata]
         }},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      bad_request: {"The request parameters are invalid", "application/json", Error}
    }
  )

  def index(
        %{assigns: %{selected_project: selected_project}, params: %{page_size: page_size, page: page} = params} = conn,
        _params
      ) do
    case TestRunQuery.filters(Map.get(params, :query)) do
      {:ok, query_filters} ->
        filters =
          [%{field: :project_id, op: :==, value: selected_project.id}]
          |> maybe_add_filter(:git_branch, :==, Map.get(params, :git_branch))
          |> maybe_add_filter(:status, :==, Map.get(params, :status))
          |> maybe_add_filter(:scheme, :==, Map.get(params, :scheme))
          |> maybe_add_filter(:selective_testing, :==, Map.get(params, :selective_testing))
          |> Kernel.++(query_filters)

        attrs = %{
          filters: filters,
          order_by: [:ran_at],
          order_directions: [:desc],
          page: page,
          page_size: page_size
        }

        {test_runs, meta} = Tests.list_test_runs(attrs)
        metrics_list = Tests.Analytics.test_runs_metrics(selected_project.id, test_runs)
        metrics_map = Map.new(metrics_list, &{&1.test_run_id, &1})
        strategies = SelectionQuery.strategies(selected_project.id, test_runs)

        json(conn, %{
          test_runs:
            Enum.map(test_runs, fn run ->
              run_metrics = Map.get(metrics_map, run.id, %{})

              %{
                id: run.id,
                actor: Tuist.ReportActor.actor(run),
                duration: run.duration,
                status: to_string(run.status),
                is_ci: run.is_ci,
                is_flaky: run.is_flaky,
                scheme: run.scheme,
                git_branch: run.git_branch,
                git_commit_sha: run.git_commit_sha,
                ran_at: format_ran_at(run.ran_at),
                total_test_count: Map.get(run_metrics, :total_tests, 0),
                ran_tests: Map.get(run_metrics, :ran_tests, 0),
                skipped_tests: Map.get(run_metrics, :skipped_tests, 0),
                selective_testing_strategy: Map.get(strategies, run.id)
              }
            end),
          pagination_metadata: %{
            has_next_page: meta.has_next_page?,
            has_previous_page: meta.has_previous_page?,
            current_page: meta.current_page,
            page_size: meta.page_size,
            total_count: meta.total_count,
            total_pages: meta.total_pages
          }
        })

      {:error, :invalid_query} ->
        conn
        |> put_status(:bad_request)
        |> json(%{message: "Invalid query parameter"})
    end
  end

  defp maybe_add_filter(filters, _field, _op, nil), do: filters
  defp maybe_add_filter(filters, _field, _op, ""), do: filters
  defp maybe_add_filter(filters, field, op, value), do: filters ++ [%{field: field, op: op, value: value}]

  operation(:create,
    summary: "Create a new test run.",
    parameters: [
      "x-tuist-actor-id": ReportActor.header(),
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
        description: "The handle of the project to create a test run for."
      ]
    ],
    operation_id: "createTest",
    request_body:
      {"Test params", "application/json",
       %Schema{
         title: "TestParams",
         description: "Parameters to create a single test run.",
         type: :object,
         properties: %{
           id: %Schema{
             type: :string,
             format: :uuid,
             description: "Optional client-generated UUID for the test run. If not provided, the server generates one."
           },
           contract_version: %Schema{
             type: :string,
             description:
               "Version of the client-server analytics contract the caller was built against (e.g. \"0.1\"). Older clients may omit it; the server accepts unknown values."
           },
           elixir_version: %Schema{type: :string, maxLength: 128, description: "Optional Mix client runtime metadata."},
           otp_version: %Schema{type: :string, maxLength: 128, description: "Optional Mix client runtime metadata."},
           mix_env: %Schema{type: :string, maxLength: 128, description: "Optional Mix client environment metadata."},
           custom_metadata: %Schema{
             type: :object,
             description: "Optional client metadata accepted for wire compatibility; not persisted on test runs.",
             properties: %{
               tags: %Schema{
                 type: :array,
                 items: %Schema{type: :string, maxLength: 50, pattern: "^[a-zA-Z0-9_-]+$"},
                 maxItems: 50
               },
               values: %Schema{
                 type: :object,
                 additionalProperties: %Schema{type: :string, maxLength: 500},
                 maxProperties: 64
               }
             }
           },
           ran_at: %Schema{
             type: :string,
             format: :"date-time",
             description: "ISO 8601 timestamp for when the test run started."
           },
           duration: %Schema{
             description: "Duration of the run in milliseconds.",
             type: :integer
           },
           macos_version: %Schema{
             type: :string,
             description: "The version of macOS used during the run."
           },
           xcode_version: %Schema{
             type: :string,
             description: "The version of Xcode used during the run."
           },
           is_ci: %Schema{
             type: :boolean,
             description: "Indicates if the run was executed on a Continuous Integration (CI) system."
           },
           model_identifier: %Schema{
             type: :string,
             description: "Identifier for the model where the run was executed, such as MacBookAir10,1."
           },
           scheme: %Schema{
             type: :string,
             description: "The scheme used for the test run."
           },
           status: %Schema{
             type: :string,
             description: "The status of the test run.",
             enum: ["success", "failure", "skipped", "processing", "failed_processing"]
           },
           git_commit_sha: %Schema{
             type: :string,
             description: "The commit SHA."
           },
           git_branch: %Schema{
             type: :string,
             description: "The git branch."
           },
           git_ref: %Schema{
             type: :string,
             description: "The git reference."
           },
           git_remote_url_origin: %Schema{
             type: :string,
             description: "The git remote URL origin."
           },
           base_branch: %Schema{
             type: :string,
             description:
               "The branch the run's commit will merge into: the pull request's base, or the project's default branch."
           },
           merge_base_sha: %Schema{
             type: :string,
             description: "The merge base between the run's commit and the base branch, when the client could resolve it."
           },
           is_pull_request: %Schema{type: :boolean, description: "Whether the run was for a pull or merge request."},
           pull_request_number: %Schema{type: :integer, description: "The pull or merge request number, when known."},
           git_object_format: %Schema{
             type: :string,
             enum: ["sha1", "sha256"],
             description: "The repository's Git object format."
           },
           history_source: %Schema{
             type: :string,
             enum: ["client", "none"],
             description:
               "Whether the client collected the run's Git history (merge base, commit graph) or could not (`none`)."
           },
           history_fallback_reason: %Schema{
             type: :string,
             description:
               "Why the client could not collect part of the Git history, for example a shallow clone that could not be deepened in time."
           },
           build_run_id: %Schema{
             type: :string,
             description: "The UUID of an associated build run."
           },
           ci_run_id: %Schema{
             type: :string,
             description: "The CI run identifier (e.g., GitHub Actions run ID, GitLab pipeline ID)."
           },
           ci_project_handle: %Schema{
             type: :string,
             description: "The CI project handle (e.g., 'owner/repo' for GitHub, project path for GitLab)."
           },
           ci_host: %Schema{
             type: :string,
             description: "The CI host URL (optional, for self-hosted instances)."
           },
           ci_provider: %Schema{
             type: :string,
             description: "The CI provider.",
             enum: Tests.valid_ci_providers()
           },
           gradle_build_id: %Schema{
             type: :string,
             description: "The UUID of an associated Gradle build."
           },
           shard_plan_id: %Schema{
             type: :string,
             description: "The shard plan ID if this test run is part of a sharded execution."
           },
           test_impact_run_id: %Schema{
             type: :string,
             format: :uuid,
             description:
               "The impact run coverage-based test selection created for this invocation, sent on fallbacks too, sharded or not."
           },
           only_test_identifiers: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The tests the caller asked this run to be limited to, as `Module/Suite` or `Module/Suite/testCase`. Filters Tuist itself applies, for a shard or for quarantine, are not included, since those are already known from the shard plan and the project's quarantine state."
           },
           skip_test_identifiers: %Schema{
             type: :array,
             items: %Schema{type: :string},
             description:
               "The tests the caller told this run to exclude, as `Module`, `Module/Suite` or `Module/Suite/testCase`. Quarantined tests Tuist skipped are not included: they are outside the suite, so code coverage neither carries them forward nor counts them as missing. Code coverage carries forward what the caller's skips covered the last time they ran."
           },
           coverage_enabled: %Schema{
             type: :boolean,
             description:
               "Whether the run was set up to collect code coverage, even if selective testing skipped every test and nothing was measured. Only runs set up to collect coverage say what a commit's coverage skipped; omit it when unknown."
           },
           shard_index: %Schema{
             type: :integer,
             description: "The zero-based shard index for this test result.",
             nullable: true
           },
           shard_attempt: %Schema{
             type: :integer,
             minimum: 0,
             maximum: 4_294_967_295,
             description:
               "Monotonic execution attempt for this shard. Increase when rerunning it; retries of the same upload keep it unchanged. Defaults to zero."
           },
           shard_report_revision: %Schema{
             type: :integer,
             minimum: 0,
             maximum: 4_294_967_295,
             description:
               "Monotonic correction revision within a shard attempt. Processing and its parsed result use the same revision. Defaults to zero."
           },
           build_system: BuildSystem.schema(),
           stress_new_tests: StressNewTestsResult,
           git_dirty: %Schema{
             type: :boolean,
             description:
               "Whether the checkout had uncommitted changes. The run's coverage and evidence count like any other run's, for the files' contents it ran (their working-tree blobs)."
           },
           execution_mode: %Schema{
             type: :string,
             enum: ["parallel", "serial"],
             description:
               "Whether the run executed tests in parallel or serially, from the xcodebuild arguments and the xctestrun; absent when unknown."
           },
           coverage_evidence: %Schema{
             type: :object,
             description:
               "Which files each test of the run executed, as the run's test processes recorded it (TestCoverageAttribution, or `mix tuist.test`): what test selection plans over. Paths are repository-relative, listed once; scopes refer to them by index. Instead of `paths` and `scopes`, a client may upload the scopes (see `createCoverageUpload`) and send `storage_key`.",
             properties: %{
               storage_key: %Schema{
                 type: :string,
                 description:
                   "The `evidence_storage_key` createCoverageUpload returned for this run's id, in place of `paths` and `scopes`. The object is DEFLATE-compressed NDJSON, one scope per line, shaped as an item of `scopes` (`evidence` included) except that `files` holds the repository-relative paths themselves rather than indices; `overlapped_tests` and `status` stay in this object. The server reads it while it creates the run; an object it can't read leaves the run without evidence, its status `failed`."
               },
               paths: %Schema{type: :array, maxItems: 200_000, items: %Schema{type: :string}},
               scopes: %Schema{
                 type: :array,
                 maxItems: 500_000,
                 items: %Schema{
                   type: :object,
                   properties: %{
                     kind: %Schema{
                       type: :string,
                       enum: ["test", "suite", "target"],
                       description:
                         "`test`: what one test executed. `suite`: what ran around a suite's tests and belongs to none. `target`: sent by older clients; accepted and ignored."
                     },
                     module: %Schema{type: :string, description: "The test target."},
                     suite: %Schema{type: :string, description: "Empty for a test outside any suite."},
                     name: %Schema{type: :string, description: "The test's name; empty unless the scope is a test."},
                     files: %Schema{
                       type: :array,
                       maxItems: 200_000,
                       items: %Schema{type: :integer},
                       description: "Indices into `paths`."
                     },
                     evidence: %Schema{
                       type: :string,
                       enum: ["external"],
                       description:
                         "On a `test` scope with no `files`: `external` when the client observed the test, every repository target it can reach was instrumented, and it executed no file in the repository (only dependencies' code, or nothing). The test then has evidence with no files, so a pass vouches for it until a tracked file or its suite's files change. An empty scope without it is ignored."
                     },
                     lines: %Schema{
                       type: :array,
                       maxItems: 200_000,
                       items: %Schema{type: :array, maxItems: 200_000, items: %Schema{type: :integer}},
                       description:
                         "The lines the scope ran in each of `files`, in the same order, as inclusive ranges flattened (`[3, 5, 9, 9]` is lines 3 to 5 and line 9); empty for a file without line evidence. Left out when the scope has none."
                     }
                   },
                   required: [:kind, :module, :files]
                 }
               },
               overlapped_tests: %Schema{
                 type: :array,
                 maxItems: 500_000,
                 description:
                   "The tests that have no scope because they overlapped another test of their process (Swift Testing running in parallel), so nothing could be attributed to them. At most one per test the run executed.",
                 items: %Schema{
                   type: :object,
                   properties: %{
                     module: %Schema{type: :string, description: "The test target."},
                     suite: %Schema{type: :string, description: "Empty for a test outside any suite."},
                     name: %Schema{type: :string, description: "The test's name."}
                   },
                   required: [:module, :name]
                 }
               },
               status: %Schema{
                 type: :string,
                 enum: ["collected", "not_linked", "failed"],
                 description:
                   "Whether the run collected evidence: `collected`; `not_linked` when it asked for evidence but no test process recorded any (no test target links TestCoverageAttribution); `failed` when what they recorded could not be read. Left out by clients that don't report it."
               }
             }
           },
           coverage: CoverageSchema,
           xcode_coverage: XcodeCoverage,
           xcode_coverage_storage_key: %Schema{
             type: :string,
             description:
               "The storage key `createCoverageUpload` returned for this run's id, once the client PUT the compressed coverage there; used instead of `xcode_coverage` when the coverage is too large to send inline."
           },
           xcode_coverage_partial: %Schema{
             type: :boolean,
             description: "With `xcode_coverage_storage_key`: whether the run left tests out on purpose."
           },
           test_modules: %Schema{
             type: :array,
             description: "The test modules associated with the test run.",
             items: %Schema{
               type: :object,
               properties: %{
                 name: %Schema{
                   type: :string,
                   description: "The name of the test module/target."
                 },
                 status: %Schema{
                   type: :string,
                   description: "The status of the test module.",
                   enum: ["success", "failure"]
                 },
                 duration: %Schema{
                   type: :integer,
                   description: "The duration of the test module in milliseconds."
                 },
                 execution_mode: %Schema{
                   type: :string,
                   enum: ["parallel", "serial"],
                   description: "Whether the module's tests executed in parallel or serially; absent when unknown."
                 },
                 test_suites: %Schema{
                   type: :array,
                   description: "The test suites within this module.",
                   items: %Schema{
                     type: :object,
                     properties: %{
                       name: %Schema{
                         type: :string,
                         description: "The name of the test suite."
                       },
                       status: %Schema{
                         type: :string,
                         description: "The status of the test suite.",
                         enum: ["success", "failure", "skipped", "processing", "failed_processing"]
                       },
                       duration: %Schema{
                         type: :integer,
                         description: "The duration of the test suite in milliseconds."
                       }
                     },
                     required: [:name, :status, :duration]
                   }
                 },
                 test_cases: %Schema{
                   type: :array,
                   description: "The test cases within this module.",
                   items: %Schema{
                     type: :object,
                     properties: %{
                       name: %Schema{
                         type: :string,
                         description: "The name of the test case."
                       },
                       test_suite_name: %Schema{
                         type: :string,
                         description: "The name of the test suite this test case belongs to (optional)."
                       },
                       status: %Schema{
                         type: :string,
                         description: "The status of the test case.",
                         enum: ["success", "failure", "skipped", "processing", "failed_processing"]
                       },
                       duration: %Schema{
                         type: :integer,
                         description: "The duration of the test case in milliseconds."
                       },
                       is_quarantined: %Schema{
                         type: :boolean,
                         description: "Whether this test case was quarantined when it ran."
                       },
                       failures: %Schema{
                         type: :array,
                         description: "The failures that occurred in this test case.",
                         items: %Schema{
                           type: :object,
                           properties: %{
                             message: %Schema{
                               type: :string,
                               description: "The failure message."
                             },
                             path: %Schema{
                               type: :string,
                               description: "The file path where the failure occurred, relative to the project root."
                             },
                             line_number: %Schema{
                               type: :integer,
                               description: "The line number where the failure occurred."
                             },
                             issue_type: %Schema{
                               type: :string,
                               description: "The type of issue that occurred.",
                               enum: ["error_thrown", "assertion_failure", "issue_recorded"]
                             }
                           },
                           required: [:line_number]
                         }
                       },
                       repetitions: %Schema{
                         type: :array,
                         description: "The repetition attempts for this test case (when run with retry-on-failure).",
                         items: %Schema{
                           type: :object,
                           properties: %{
                             repetition_number: %Schema{
                               type: :integer,
                               description: "The repetition attempt number (1 = First Run, 2 = Retry 1, etc.)"
                             },
                             name: %Schema{
                               type: :string,
                               description: "The name of the repetition (e.g., 'First Run', 'Retry 1')."
                             },
                             status: %Schema{
                               type: :string,
                               description: "The status of this repetition attempt.",
                               enum: ["success", "failure", "skipped"]
                             },
                             duration: %Schema{
                               type: :integer,
                               description: "The duration of this repetition in milliseconds."
                             },
                             source: %Schema{
                               type: :string,
                               description:
                                 "Who asked for the execution: `run` for the run's own attempts, including its retries, and `stress` for a rerun the new-test stress gate solicited. Defaults to `run`.",
                               enum: ["run", "stress"]
                             }
                           },
                           required: [:repetition_number, :name, :status]
                         }
                       },
                       arguments: %Schema{
                         type: :array,
                         description:
                           "The argument variants for parameterized tests (Swift Testing @Test with arguments, JUnit5 @ParameterizedTest).",
                         items: %Schema{
                           type: :object,
                           properties: %{
                             name: %Schema{
                               type: :string,
                               description: "The argument label (e.g., '.cardUser')."
                             },
                             status: %Schema{
                               type: :string,
                               description: "The status for this argument variant.",
                               enum: ["success", "failure"]
                             },
                             duration: %Schema{
                               type: :integer,
                               description: "The duration of this argument variant in milliseconds."
                             },
                             failures: %Schema{
                               type: :array,
                               description: "The failures for this argument variant.",
                               items: %Schema{
                                 type: :object,
                                 properties: %{
                                   message: %Schema{type: :string, description: "The failure message."},
                                   path: %Schema{type: :string, description: "The file path where the failure occurred."},
                                   line_number: %Schema{
                                     type: :integer,
                                     description: "The line number where the failure occurred."
                                   },
                                   issue_type: %Schema{
                                     type: :string,
                                     description: "The type of issue.",
                                     enum: ["error_thrown", "assertion_failure", "issue_recorded"]
                                   }
                                 },
                                 required: [:line_number]
                               }
                             },
                             repetitions: %Schema{
                               type: :array,
                               description: "The repetition attempts for this argument variant.",
                               items: %Schema{
                                 type: :object,
                                 properties: %{
                                   repetition_number: %Schema{
                                     type: :integer,
                                     description: "The repetition attempt number."
                                   },
                                   name: %Schema{type: :string, description: "The name of the repetition."},
                                   status: %Schema{
                                     type: :string,
                                     description: "The status.",
                                     enum: ["success", "failure"]
                                   },
                                   duration: %Schema{type: :integer, description: "The duration in milliseconds."},
                                   source: %Schema{
                                     type: :string,
                                     description:
                                       "Who asked for the execution: `run` for the run's own attempts and `stress` for a rerun the new-test stress gate solicited. Defaults to `run`.",
                                     enum: ["run", "stress"]
                                   }
                                 },
                                 required: [:repetition_number, :name, :status]
                               }
                             }
                           },
                           required: [:name, :status]
                         }
                       }
                     },
                     required: [:name, :status, :duration]
                   }
                 }
               },
               required: [:name, :status, :duration]
             }
           }
         },
         required: [
           :duration,
           :test_modules,
           :is_ci
         ]
       }},
    responses: %{
      ok: {
        "The created test run",
        "application/json",
        Test
      },
      unauthorized: {"You need to be authenticated to create a test run", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized to perform this action", "application/json", Error},
      too_many_requests: Responses.authorization_throttled(),
      not_found: {"The project doesn't exist", "application/json", Error},
      bad_request: {"The request parameters are invalid", "application/json", Error},
      service_unavailable:
        {"The shard plan is not visible yet or the test run could not be scheduled for processing", "application/json",
         Error}
    }
  )

  defp notify_connected(conn, project) do
    if Project.mix_project?(project) and not ReportPublishingPlug.network_publisher?(conn),
      do: Projects.notify_connected(project, Authentication.current_user(conn))
  end

  def create(%{assigns: %{selected_project: selected_project}, body_params: body_params} = conn, _params) do
    # Limited here, and not where the run is stored, so that the job that writes the
    # run again after processing its bundle carries the same date.
    body_params =
      conn
      |> ReportPublishingPlug.parameters(body_params)
      |> RemoteURL.strip_credentials_from_params()
      |> Map.replace_lazy(:ran_at, &ReportDate.limit/1)

    request_id = Map.get(body_params, :id)

    run_params =
      body_params
      |> Map.put(:project, selected_project)
      |> Map.put(:ran_by_account, Authentication.authenticated_subject_account(conn))
      |> Map.merge(Tuist.ReportActor.attributes(conn))

    # A client retries a report whose response it lost. The run is written through
    # a buffer, so the lookup by id in `get_or_create_test` misses until the buffer
    # flushes, and the retry would create the run, its children and its jobs again.
    # A request carrying an id therefore claims it first; a retry gets the first
    # request's response back, and retries the processing job when scheduling it
    # failed the first time.
    respond_async? = respond_async?(body_params)

    case IdempotentRequests.run("test_run", selected_project.id, request_id, fn ->
           if respond_async?,
             do: accept_test_run(conn, body_params, run_params, selected_project),
             else: create_test_run(conn, body_params, run_params, selected_project)
         end) do
      {:ok, creation} ->
        respond_to_test_creation(conn, creation)

      {:replayed, creation} ->
        replay_test_creation(conn, selected_project, request_id, creation)

      {:error, :in_progress} ->
        conn
        |> put_status(:service_unavailable)
        |> put_resp_header("retry-after", "1")
        |> json(%{message: "A test run with this id is still being created; retry this report"})

      {:error, reason} ->
        respond_to_test_creation_error(conn, reason)
    end
  end

  # A Mix report is answered once it is validated and stored, before the run
  # is written: a large run with coverage evidence can take longer to write
  # than tuist_ex waits. It gets the same 200 as a written run, with no test
  # case runs, as Xcode remote mode's processing reports already do (their
  # run is written by this job too, once `ProcessXcresultWorker` parsed the
  # bundle). Only an Xcode report parsed on the Mac must stay synchronous,
  # since the CLI uploads attachments against the test case runs it reads
  # back; the other clients can move here once verified like tuist_ex.
  defp respond_async?(body_params) do
    Map.get(body_params, :build_system) == "mix" and Map.get(body_params, :status) != "processing"
  end

  # Everything that answers a 4xx or 503 synchronously is checked here, before
  # the report is stored: the coverage keys, an id another project holds and
  # the shard plan. A report whose run is already stored is answered without
  # writing it again.
  defp accept_test_run(conn, body_params, run_params, selected_project) do
    test_id = Map.get(run_params, :id) || UUIDv7.generate()

    attrs = test_attrs(run_params, test_id)

    with :ok <- validate_coverage_storage_key(run_params, test_id),
         :new <- stored_test(run_params, test_id),
         :ok <- validate_shard_plan(run_params) do
      vcs_comment_params =
        if !ReportPublishingPlug.network_publisher?(conn), do: vcs_comment_params(body_params, selected_project)

      case IngestTestReportWorker.accept(selected_project, attrs, vcs_comment_params: vcs_comment_params) do
        :ok ->
          notify_connected(conn, selected_project)
          {:ok, accepted_creation(attrs, selected_project)}

        {:error, _reason} ->
          {:error, :not_scheduled}
      end
    else
      :stored -> {:ok, accepted_creation(attrs, selected_project)}
      {:error, _reason} = error -> error
    end
  end

  defp stored_test(params, test_id) do
    case Tests.get_test(test_id) do
      {:ok, %{project_id: project_id} = test_run} when project_id == params.project.id ->
        if test_run.reporting_version == 1 and not is_nil(Map.get(params, :shard_plan_id)), do: :new, else: :stored

      {:ok, _test_run} ->
        {:error, :id_conflict}

      {:error, :not_found} ->
        with :ok <- reserve_id(params), do: :new
    end
  end

  # The lookup by id misses a run another project just reported, until its
  # buffer flushes or its job writes it.
  defp reserve_id(params), do: IdempotentRequests.reserve("test_run", params.project.id, Map.get(params, :id))

  defp validate_shard_plan(params) do
    case Map.get(params, :shard_plan_id) do
      nil ->
        :ok

      shard_plan_id ->
        case Tuist.Shards.get_shard_plan(shard_plan_id) do
          {:ok, %{project_id: project_id}} when project_id == params.project.id -> :ok
          {:ok, _plan} -> {:error, :not_found}
          {:error, :not_found} -> {:error, :shard_plan_not_visible}
        end
    end
  end

  # The same body a written run is answered with, as Xcode remote mode's
  # processing reports are: the report's own duration and actor, and no test
  # case runs until the job writes them.
  defp accepted_creation(attrs, selected_project) do
    test_run =
      struct(
        Tuist.Tests.Test,
        attrs
        |> Map.take([:id, :duration, :account_id, :actor_account_id, :actor_user_id, :claimed_actor_id, :submission_auth])
        |> Map.reject(fn {_key, value} -> is_nil(value) end)
        |> Map.merge(%{project_id: selected_project.id, test_case_runs: []})
      )

    %{scheduled: true, body: test_creation_body(test_run, selected_project)}
  end

  defp vcs_comment_params(body_params, selected_project) do
    %{
      git_commit_sha: Map.get(body_params, :git_commit_sha),
      git_ref: Map.get(body_params, :git_ref),
      git_remote_url_origin: Map.get(body_params, :git_remote_url_origin),
      project_id: selected_project.id
    }
  end

  defp create_test_run(conn, body_params, run_params, selected_project) do
    case get_or_create_test(run_params) do
      {:ok, test_run} ->
        notify_connected(conn, selected_project)

        vcs_comment_params = vcs_comment_params(body_params, selected_project)

        # Trigger off the request status, not the merged Test row's status:
        # for sharded runs, create_or_update_sharded_test rewrites the row
        # to "in_progress" while it waits for the other shards, so
        # test_run.status is never "processing" even though the CLI is
        # uploading an xcresult that still needs parsing.
        processing =
          if Map.get(body_params, :status) == "processing" do
            # The CLI uploads each shard's xcresult to S3 keyed on the UUID
            # it generated locally (body_params.id). For sharded runs, the
            # server merges all shards into a single Test row, so test_run.id
            # is the merged id — only the first shard's. Falling back to the
            # merged id would point the worker at a missing object for every
            # other shard, leaving their data unprocessed and the dashboard
            # stuck at 0.
            xcresult_id = Map.get(body_params, :id) || test_run.id

            storage_key =
              "#{selected_project.account.name}/#{selected_project.name}/runs/#{xcresult_id}/result_bundle.zip"

            # The gate's pass writes its own bundle, uploaded beside the run's under
            # the same id. The worker folds its executions into the test cases they
            # belong to, so the key travels with the job rather than being rebuilt there.
            stress_storage_key =
              if get_in(body_params, [Access.key(:stress_new_tests), Access.key(:has_result_bundle)]) do
                "#{selected_project.account.name}/#{selected_project.name}/runs/#{xcresult_id}/stress_result_bundle.zip"
              end

            %{
              test_run_id: test_run.id,
              source_test_run_id: xcresult_id,
              storage_key: storage_key,
              stress_storage_key: stress_storage_key,
              # The worker replaces this row once the bundle is parsed, from the
              # attributes it carries, so the gate's verdict and the run's Git
              # history ride along or are lost.
              stress_mode: test_run.stress_mode,
              stress_outcome: test_run.stress_outcome,
              stress_skip_reason: test_run.stress_skip_reason,
              stress_new_count: test_run.stress_new_count,
              stress_stressed_count: test_run.stress_stressed_count,
              stress_excluded_count: test_run.stress_excluded_count,
              stress_known_count: test_run.stress_known_count,
              base_branch: test_run.base_branch,
              merge_base_sha: test_run.merge_base_sha,
              is_pull_request: test_run.is_pull_request,
              pull_request_number: test_run.pull_request_number,
              git_object_format: test_run.git_object_format,
              history_source: test_run.history_source,
              history_fallback_reason: test_run.history_fallback_reason,
              git_repository_id: test_run.git_repository_id,
              git_dirty: test_run.git_dirty,
              execution_mode: test_run.execution_mode,
              coverage_enabled: test_run.coverage_enabled,
              reporting_version: test_run.reporting_version,
              account_id: test_run.account_id,
              actor_account_id: test_run.actor_account_id,
              actor_user_id: test_run.actor_user_id,
              claimed_actor_id: test_run.claimed_actor_id,
              submission_auth: test_run.submission_auth,
              project_id: selected_project.id,
              account_handle: selected_project.account.name,
              project_handle: selected_project.name,
              is_ci: test_run.is_ci || false,
              git_branch: test_run.git_branch,
              git_commit_sha: test_run.git_commit_sha,
              git_ref: test_run.git_ref,
              macos_version: test_run.macos_version,
              xcode_version: test_run.xcode_version,
              model_identifier: test_run.model_identifier,
              scheme: test_run.scheme,
              ci_run_id: test_run.ci_run_id,
              ci_project_handle: test_run.ci_project_handle,
              ci_host: test_run.ci_host,
              ci_provider: test_run.ci_provider,
              build_run_id: test_run.build_run_id,
              shard_plan_id: test_run.shard_plan_id,
              test_impact_run_id: test_run.test_impact_run_id,
              shard_index: Map.get(body_params, :shard_index),
              shard_attempt: Map.get(body_params, :shard_attempt),
              shard_report_revision: Map.get(body_params, :shard_report_revision),
              # The evidence the client uploaded (its storage key validated with the run),
              # which the bundle no longer carries.
              coverage_evidence: Map.get(body_params, :coverage_evidence),
              # The coverage block is published with the placeholder, so the evidence written
              # once the bundle is parsed needs its scope carried with the job.
              coverage_paths: coverage_paths(body_params),
              ran_at: processing_ran_at(body_params, test_run),
              vcs_comment_params: vcs_comment_params
            }
          else
            if !ReportPublishingPlug.network_publisher?(conn),
              do: Tuist.VCS.enqueue_vcs_pull_request_comment(vcs_comment_params)

            nil
          end

        {:ok,
         %{
           body: test_creation_body(test_run, selected_project),
           processing: processing,
           scheduled: is_nil(processing) or enqueue_xcresult_processing(processing) == :ok
         }}

      {:error, _reason} = error ->
        error
    end
  end

  defp replay_test_creation(conn, selected_project, request_id, %{scheduled: false, processing: processing} = creation) do
    case enqueue_xcresult_processing(processing) do
      :ok ->
        creation = %{creation | scheduled: true}
        IdempotentRequests.update_result("test_run", selected_project.id, request_id, creation)
        respond_to_test_creation(conn, creation)

      {:error, _reason} ->
        respond_to_test_creation(conn, creation)
    end
  end

  defp replay_test_creation(conn, _selected_project, _request_id, creation) do
    respond_to_test_creation(conn, creation)
  end

  defp respond_to_test_creation_error(conn, :shard_plan_not_visible) do
    conn
    |> put_status(:service_unavailable)
    |> put_resp_header("retry-after", "1")
    |> json(%{message: "The shard plan is not visible yet; retry this report"})
  end

  defp respond_to_test_creation_error(conn, :invalid_coverage_storage_key) do
    conn
    |> put_status(:bad_request)
    |> json(%{message: "The coverage storage key must be the key createCoverageUpload returned for this run's id"})
  end

  defp respond_to_test_creation_error(conn, :not_scheduled) do
    conn
    |> put_status(:service_unavailable)
    |> put_resp_header("retry-after", "5")
    |> json(%{message: "The test run could not be scheduled to be written; retry this report"})
  end

  defp respond_to_test_creation_error(conn, _reason) do
    conn |> put_status(:bad_request) |> json(%{message: "The request parameters are invalid"})
  end

  defp test_creation_body(test_run, selected_project) do
    actor = test_run |> Tuist.ReportActor.preload() |> Tuist.ReportActor.actor()

    %{
      type: "test",
      id: test_run.id,
      actor: actor,
      duration: test_run.duration,
      project_id: test_run.project_id,
      url: url(~p"/#{selected_project.account.name}/#{selected_project.name}/tests/test-runs/#{test_run.id}"),
      test_case_runs:
        Enum.map(test_run.test_case_runs, fn run ->
          result = %{
            id: run.id,
            actor: actor,
            name: run.name,
            module_name: run.module_name,
            suite_name: run.suite_name
          }

          case Map.get(run, :arguments) do
            nil ->
              result

            arguments ->
              Map.put(result, :arguments, Enum.map(arguments, &Map.take(&1, [:id, :name])))
          end
        end)
    }
  end

  defp respond_to_test_creation(conn, %{scheduled: true, body: body}) do
    conn
    |> put_status(:ok)
    |> json(body)
  end

  defp respond_to_test_creation(conn, %{scheduled: false}) do
    conn
    |> put_status(:service_unavailable)
    |> json(%{message: "The test run could not be scheduled for processing"})
  end

  defp coverage_paths(%{coverage: %{paths: paths}}), do: paths
  defp coverage_paths(_body_params), do: nil

  defp processing_ran_at(body_params, test_run) do
    XcresultProcessing.serialize_ran_at(Map.get(body_params, :ran_at) || test_run.ran_at)
  end

  defp enqueue_xcresult_processing(args) do
    case XcresultProcessing.enqueue(args) do
      {:ok, _result} ->
        :ok

      {:error, reason} = error ->
        Logger.error("Failed to enqueue Xcode result processing: #{inspect(reason)}")

        case XcresultProcessing.mark_test_run_failed(Map.new(args, fn {key, value} -> {to_string(key), value} end)) do
          :ok ->
            :ok

          {:error, mark_reason} ->
            Logger.error("Failed to mark unscheduled Xcode result processing: #{inspect(mark_reason)}")
        end

        error
    end
  end

  operation(:show,
    summary: "Get a test run by ID.",
    operation_id: "getTestRun",
    parameters: [
      account_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the account."
      ],
      project_handle: [
        in: :path,
        type: :string,
        required: true,
        description: "The handle of the project."
      ],
      test_run_id: [
        in: :path,
        schema: %Schema{type: :string, format: :uuid},
        required: true,
        description: "The ID of the test run."
      ]
    ],
    responses: %{
      ok:
        {"Test run details", "application/json",
         %Schema{
           type: :object,
           properties: %{
             id: %Schema{type: :string, format: :uuid, description: "The test run ID."},
             actor: ReportActor,
             status: %Schema{
               type: :string,
               description:
                 "Run status: success, failure, skipped, in_progress, processing or failed_processing. More values can be added, so clients should accept unknown ones."
             },
             duration: %Schema{type: :integer, description: "Duration in milliseconds."},
             is_ci: %Schema{type: :boolean, description: "Whether the run was on CI."},
             is_flaky: %Schema{type: :boolean, description: "Whether the run was flaky."},
             scheme: %Schema{type: :string, nullable: true, description: "Build scheme."},
             macos_version: %Schema{type: :string, nullable: true, description: "macOS version."},
             xcode_version: %Schema{type: :string, nullable: true, description: "Xcode version."},
             model_identifier: %Schema{type: :string, nullable: true, description: "Model identifier."},
             device_name: %Schema{type: :string, nullable: true, description: "Human-readable device name."},
             git_branch: %Schema{type: :string, nullable: true, description: "Git branch."},
             git_commit_sha: %Schema{type: :string, nullable: true, description: "Git commit SHA."},
             ran_at: %Schema{
               type: :string,
               format: :"date-time",
               nullable: true,
               description: "ISO 8601 timestamp when the run executed."
             },
             total_test_count: %Schema{type: :integer, description: "Total number of test cases."},
             failed_test_count: %Schema{type: :integer, description: "Number of failed test cases."},
             flaky_test_count: %Schema{type: :integer, description: "Number of flaky test cases."},
             avg_test_duration: %Schema{type: :integer, description: "Average test case duration in milliseconds."},
             coverage: CoverageSchemas.run_coverage(),
             selective_testing: SelectionSchemas.test_run()
           },
           required: [
             :id,
             :status,
             :duration,
             :is_ci,
             :is_flaky,
             :total_test_count,
             :failed_test_count,
             :flaky_test_count,
             :avg_test_duration
           ]
         }},
      not_found: {"Test run not found", "application/json", Error},
      forbidden: {"You don't have permission to access this resource", "application/json", Error},
      too_many_requests: Responses.authorization_throttled()
    }
  )

  def show(%{assigns: %{selected_project: selected_project}, params: %{test_run_id: test_run_id}} = conn, _params) do
    case Tests.get_test(test_run_id) do
      {:ok, %{project_id: project_id} = run} when project_id == selected_project.id ->
        test_metrics = Tests.Analytics.get_test_run_metrics(run)

        json(conn, %{
          id: run.id,
          actor: Tuist.ReportActor.actor(run),
          status: to_string(run.status),
          duration: run.duration,
          is_ci: run.is_ci,
          is_flaky: run.is_flaky,
          scheme: run.scheme,
          macos_version: run.macos_version,
          xcode_version: run.xcode_version,
          model_identifier: run.model_identifier,
          git_branch: run.git_branch,
          git_commit_sha: run.git_commit_sha,
          ran_at: format_ran_at(run.ran_at),
          total_test_count: test_metrics.total_count,
          failed_test_count: test_metrics.failed_count,
          flaky_test_count: test_metrics.flaky_count,
          avg_test_duration: test_metrics.avg_duration,
          coverage: CoverageQuery.test_run(run),
          selective_testing: SelectionQuery.test_run(run)
        })

      _error ->
        conn
        |> put_status(:not_found)
        |> json(%{message: "Test run not found."})
    end
  end

  defp format_ran_at(nil), do: nil

  defp format_ran_at(%NaiveDateTime{} = ran_at) do
    ran_at |> NaiveDateTime.truncate(:second) |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
  end

  defp format_ran_at(%DateTime{} = ran_at), do: DateTime.to_iso8601(ran_at)

  defp get_or_create_test(params) do
    test_id = Map.get(params, :id, UUIDv7.generate())

    with :ok <- validate_coverage_storage_key(params, test_id) do
      get_or_create_test(params, test_id)
    end
  end

  # An uploaded coverage file is only ever read back under the run's own key
  # (`Tuist.Tests.Coverage.storage_key/2`, `evidence_storage_key/2` for the
  # evidence), so a run cannot point at another's.
  # Every key the request names is checked: either one may be the one read.
  defp validate_coverage_storage_key(params, test_id) do
    own = Coverage.storage_key(params.project, test_id)
    evidence = Map.get(Map.get(params, :coverage_evidence) || %{}, :storage_key)

    [Map.get(params, :xcode_coverage_storage_key), Map.get(Map.get(params, :coverage) || %{}, :storage_key)]
    |> Enum.reject(&is_nil/1)
    |> Enum.all?(&(&1 == own))
    |> Kernel.and(evidence in [nil, Coverage.evidence_storage_key(params.project, test_id)])
    |> if(do: :ok, else: {:error, :invalid_coverage_storage_key})
  end

  defp get_or_create_test(params, test_id) do
    case Tests.get_test(test_id, preload: [test_case_runs: [arguments: &Tests.list_test_case_run_arguments/1]]) do
      {:ok, %{project_id: project_id} = test_run} when project_id == params.project.id ->
        if test_run.reporting_version == 1 and not is_nil(Map.get(params, :shard_plan_id)) do
          create_test_from_params(params, test_id)
        else
          {:ok, test_run}
        end

      {:ok, _test_run} ->
        {:error, :id_conflict}

      {:error, :not_found} ->
        with :ok <- reserve_id(params), do: create_test_from_params(params, test_id)
    end
  end

  defp create_test_from_params(params, test_id) do
    params |> test_attrs(test_id) |> Tests.create_test()
  end

  defp test_attrs(params, test_id) do
    build_system = Map.get(params, :build_system, "xcode")
    build_system = if build_system == "struo", do: "once", else: build_system

    %{
      id: test_id,
      duration: params.duration,
      macos_version: Map.get(params, :macos_version),
      xcode_version: Map.get(params, :xcode_version),
      is_ci: Map.get(params, :is_ci),
      model_identifier: Map.get(params, :model_identifier),
      scheme: Map.get(params, :scheme),
      project_id: params.project.id,
      account_id: if(params.ran_by_account, do: params.ran_by_account.id, else: 0),
      actor_account_id: params.actor_account_id,
      actor_user_id: params.actor_user_id,
      claimed_actor_id: params.claimed_actor_id,
      submission_auth: params.submission_auth,
      status: Map.get(params, :status),
      git_branch: Map.get(params, :git_branch),
      git_commit_sha: Map.get(params, :git_commit_sha),
      git_ref: Map.get(params, :git_ref),
      base_branch: Map.get(params, :base_branch),
      merge_base_sha: Map.get(params, :merge_base_sha),
      is_pull_request: Map.get(params, :is_pull_request),
      pull_request_number: Map.get(params, :pull_request_number),
      git_object_format: Map.get(params, :git_object_format),
      history_source: Map.get(params, :history_source),
      history_fallback_reason: Map.get(params, :history_fallback_reason),
      git_dirty: Map.get(params, :git_dirty),
      git_remote_url_origin: Map.get(params, :git_remote_url_origin),
      execution_mode: Map.get(params, :execution_mode),
      ran_at: Map.get(params, :ran_at, NaiveDateTime.utc_now()),
      ci_run_id: Map.get(params, :ci_run_id),
      ci_project_handle: Map.get(params, :ci_project_handle),
      ci_host: Map.get(params, :ci_host),
      ci_provider: Map.get(params, :ci_provider),
      build_system: build_system,
      test_modules: Map.get(params, :test_modules, []),
      test_cases: Map.get(params, :test_cases, []),
      build_run_id: Map.get(params, :build_run_id),
      gradle_build_id: Map.get(params, :gradle_build_id),
      shard_plan_id: Map.get(params, :shard_plan_id),
      test_impact_run_id: Map.get(params, :test_impact_run_id),
      shard_index: Map.get(params, :shard_index),
      shard_attempt: Map.get(params, :shard_attempt),
      shard_report_revision: Map.get(params, :shard_report_revision),
      only_test_identifiers: Map.get(params, :only_test_identifiers, []),
      skip_test_identifiers: Map.get(params, :skip_test_identifiers, []),
      coverage_enabled: Map.get(params, :coverage_enabled),
      stress_new_tests: Map.get(params, :stress_new_tests),
      # A processing report's evidence is written with the run once its bundle is parsed
      # (`ProcessXcresultWorker`), not into the placeholder answered here.
      coverage_evidence: if(Map.get(params, :status) != "processing", do: Map.get(params, :coverage_evidence)),
      coverage: Map.get(params, :coverage),
      xcode_coverage: Map.get(params, :xcode_coverage),
      xcode_coverage_storage_key: Map.get(params, :xcode_coverage_storage_key),
      xcode_coverage_partial: Map.get(params, :xcode_coverage_partial)
    }
  end
end
