# Coverage-based test selection

How Tuist skips the tests a change can't affect, using the per-test coverage evidence earlier runs recorded. Users see it as selective testing's coverage strategy; the code calls it test impact analysis (`Tuist.TestImpactAnalysis` on the server, `TestImpact*` in the CLI). It builds on the evidence described in [Code coverage](code-coverage.md).

**The invariant.** Coverage evidence only ever removes tests from what default selective testing would run, never adds to it, so off the default branch a coverage run never runs more than a default run. Within that, anything Tuist can't prove unaffected runs: new tests, tests without evidence, and every test whenever selection can't be computed. When coverage can't decide, the run is a plain selective testing run.

The document has two parts. The [shared model](#strategy) (baselines, the rules, impact runs and their shards, storage, the API, the UI and the flag) holds for every build system and is written in build-system terms; a build system plugs in through the [hooks](#what-each-build-system-supplies), though some shared code still reads Xcode's names (listed under the hooks). The [Xcode](#xcode), [Mix](#mix), [Gradle](#gradle) and [Cargo](#cargo) parts describe what only each client and its evidence do. All four select.

## Strategy

Coverage is a second strategy for selective testing, chosen per project in the build system's own configuration (Xcode's is under [Configuration](#configuration)). Leaving it out keeps default selective testing.

| Strategy | What it skips | Decided by | Granularity |
| --- | --- | --- | --- |
| none (default) | Test modules whose hash already passed | The client, locally | Test module |
| coverage | What the default skips, then, in the modules left, the tests whose baseline evidence touches no changed file | The client for module hashes, then the server, before the build | Test module, then test case |

- **Coverage runs on top of the default.** The client hashes and prunes test modules as today, and coverage decides the tests in the modules left. What coverage can't decide per test (tests without test-scoped evidence) keeps today's module-level behaviour. When every module's hash matched, nothing is left to decide: the client still records an impact run, with every module marked `skipped`, so its tests count as skipped, and the server records a selection of nothing without a diff or the rules.
- **Hash decisions are reported as today.** Each build system already reports its module hashes and hits with the run, also when selective testing is off, and the run page and coverage carry read them. The runs request doesn't repeat them; it only sends the modules left.
- **Turning it off** is the switch that already turns selective testing off for a run, `TUIST_TEST_SELECTIVE_TESTING`, which every client reads (Mix and the CLI also take `--no-selective-testing`). Coverage being off doesn't turn it off: see [Recording and selecting](#recording-and-selecting).
- **Test-scoped evidence decides tests, not baselines.** A baseline needs none: each test's evidence comes from whichever run recorded it, and tests without any are selected by `no_evidence`. A scheme whose tests never record it (Swift Testing, targets without TestCoverageAttribution) gets a regular selection that runs every test hashing left. Which tests record it is up to each build system.

### Recording and selecting

Selecting reads evidence and recording writes it, and a run does either independently. Three settings decide what a run does, each in the build system's configuration and each overridable for one run by an environment variable that every client reads:

| Setting | Xcode (`Tuist.swift`) | Mix (`mix.exs` `tuist:`) | Gradle (`tuist { }`) | Cargo (`[workspace.metadata.tuist]` or `tuist.toml`) | Override |
| --- | --- | --- | --- | --- | --- |
| Test selection | `selectiveTesting: .selectiveTesting(strategy: .coverage())` | `selective_testing: [strategy: :coverage]` | `selectiveTesting { strategy = "coverage" }` | `[selective_testing] strategy = "coverage"` | `TUIST_TEST_SELECTIVE_TESTING=0` turns it off (`--no-selective-testing` on the CLI and Mix) |
| Coverage | `coverage: .coverage(upload: true)` | `coverage: [enabled: true]`, or `--cover` | `coverage { enabled = true }` | `[test_insights.coverage] upload = true` | `TUIST_TEST_COVERAGE=0/1` (also `TUIST_COVERAGE_UPLOAD` on Xcode and Cargo, which wins) |
| Coverage scope | `.coverage(upload: true, scope: .test)` | `coverage: [scope: :test]` | `coverage { scope = "test" }` | `[test_insights.coverage] scope = "test"` | `TUIST_TEST_COVERAGE_SCOPE=run/test` |

Unset, the scope is `test` in a project with the coverage strategy, even on a run that turns selection off, and `run` otherwise; an explicit scope or `TUIST_TEST_COVERAGE_SCOPE` wins. `run` reports the run's coverage alone. `test` also records the test- and suite-scoped evidence selection reads, at a cost: Mix runs test modules one at a time (`--max-cases 1`), Xcode tests need TestCoverageAttribution and Swift Testing tests must not overlap, and Cargo runs each test through its recording runner. The scope means nothing without coverage. So a run is one of five kinds:

| Coverage | Selection | Scope | The run |
| --- | --- | --- | --- |
| on | on | `test` | selects, reports coverage and records evidence |
| on | on | `run` | selects from others' evidence, reports coverage |
| off | on | | selects from others' evidence, reports nothing of coverage |
| on | off | `test` | runs every test, reports coverage and records evidence: the usual default-branch baseline |
| on | off | `run` | runs every test, reports coverage |

A run that selects without recording says so in its output. A project typically leaves the default `test` scope and turns selection off on its default branch, and has feature branches select with `TUIST_TEST_COVERAGE_SCOPE=run` or `TUIST_TEST_COVERAGE=0`.

Each kind of run affects the shared model as follows:

- **Recording run** (coverage scoped to tests): as described throughout this document.
- **Coverage scoped to the run.** The client sends `coverage` and no `coverage_evidence`, so its test run's `coverage_evidence_status` is empty. Its coverage counts toward the commit's figure and completeness like any run's, and coverage carry fills the tests it skipped from the line sets other runs confirmed. A clean, whole run of it is a baseline: a baseline needs no evidence, since each test is matched against the content-addressed versions any run recorded ([TestEvidence](#data-model)). Its passes write no version (`TestEvidence` keys only tests with evidence of their own), and its failures still write `failed` confirmations against the test's existing versions, so a test it failed runs next time.
- **No coverage.** It reports `coverage_enabled: false` and no coverage row, so it is never a baseline and never counts toward a commit's coverage, carry or completeness (`Commits.clean_run_condition`). It writes nothing to `TestEvidence`, failures included: another non-recording run on unchanged files may still skip a test this one failed, until a recording run fails or passes it.
- **Both non-recording kinds refresh nothing.** A test they pass keeps being decided by the evidence it was decided from, and a test added since the last recording run is selected by `no_evidence` every time. Recording runs on the default branch stay the safety net.
- **Applying the skip list needs no coverage.** Xcode's skip file is read by TestCoverageAttribution without recording, Mix's filter and Cargo's plan file and filterset don't measure, and Gradle loads the coverage listener's jar on its own to get `TuistSelectionFilter`. With coverage scoped to the run, Gradle's listener still runs, so TestKit builds stay in the run's coverage, and the report leaves the evidence out.
- **History.** A selecting run publishes the commit's history and files as a coverage run does: Mix, Xcode and Cargo before selecting, Gradle with its own diff and its reports' history.
- **UI.** The Test Selection page counts such a run's selection like any other, since the tests it skipped didn't run. Its Selective Testing tab marks it **Evidence: Not recorded** when its test run's `coverage_evidence_status` isn't `collected`.

### Enabling it

The server decides whether a project selects: `Tuist.FeatureFlags.test_impact_analysis_enabled?/3` requires coverage for the project (`Tuist.Tests.Coverage.supported?/1`, its build system's) and the `:test_impact_analysis` account flag, which needs an explicit toggle on canary and production and is on everywhere else. `test_impact_analysis_account_enabled?/2` is its per-account side, which `Tuist.Ops.FeatureFlags` reports. Coverage itself is on for every account, so the flag alone gates selection. No per-run flag turns it on: the project's configuration is the opt-in.

When the project isn't enabled, the baseline request answers `not_enabled`, the client runs default selective testing without deepening, diffing or calling the runs endpoint, and nothing is stored. The runs endpoint answers 404, and the Test Selection sidebar item is hidden.

### What each build system supplies

| Hook | What it is | Xcode |
| --- | --- | --- |
| **Configuration** | Where a project opts into the strategy. | [`Tuist.swift`](#configuration) |
| **Module hashing** | Which modules default selective testing prunes before coverage is asked, and where it reports hits. | [Test target hashes, `xcode_targets`](#rule-inputs-on-xcode) |
| **Test-scoped evidence** | Which tests record the files they executed. The rest fall to `no_evidence`. | [XCTest and XCUITest with TestCoverageAttribution](#swift-testing) |
| **Platform key** | What a baseline must match, recorded on every coverage upload (`coverage_reports.platform`) and sent in the baseline request. | [The destination's platform](#schemes-and-destinations) |
| **Build context** | The generic `scope` in both selection requests, matching `scheme` on the test reports. It picks which baselines qualify. Legacy clients can still send their build-system block. | [`xcode`: scheme, test plan, destination](#schemes-and-destinations) |
| **Tracked files** | Files whose change stops coverage from narrowing the run, shared with coverage carry. A list per `build_system` in `Tuist.GitHistory` (`@tracked_file_globs`); one without its own list uses Xcode's. | [Xcode's list](#rule-inputs-on-xcode) |
| **`affected_modules`** | Which test modules a changed file can affect, from a build graph. | [The generated graph or XcodeGraphMapper](#rule-inputs-on-xcode) |
| **Applying a skip list** | How whole modules and single tests are kept from running. | [Pruning, `-skip-testing` and a skip file](#applying-the-selection-on-xcode) |

**Cargo** supplies every hook but module hashing, which it doesn't have: `tuist.toml` or `Cargo.toml` configuration, `test` evidence from `tuist cargo test` and `tuist cargo nextest run`, which both run each test in a process of its own, the target triple as platform, the generic `scope` (the run's scheme) instead of a block, its tracked files, `affected_modules` from the workspace's packages, and a skip list applied as a plan file or a nextest filterset. See [Cargo](#cargo).

**Mix** supplies every hook but module hashing, which it doesn't have: `mix.exs` configuration, `test` evidence from ExUnit tests that run alone, no platform, the `mix` block (scheme, OTP application), its tracked files, `affected_modules` from the project's layout, and ExUnit filters. See [Mix](#mix).

**Gradle** supplies every hook but module hashing too: the plugin's `selectiveTesting` DSL in `settings.gradle.kts`, `test` and `suite` evidence from JUnit Platform tests through JaCoCo, no platform, the `gradle` block (scheme, the root project's name), its tracked files, `affected_modules` from each project's unit test source sets, and test filters and `onlyIf`. See [Gradle](#gradle).

**The server-side hooks live in `Tuist.TestImpactAnalysis.BuildSystem`**: which build systems select (`selects?/1`, which the sidebar reads), each one's request block and the keys an impact run stores from it (`context/1`, `context_keys/0`), the key that scopes baselines (`scheme/1`), and how a shard plan distributes a selection (`shard_granularity/1`). Adding a build system adds an entry there.

**Scope.** Both endpoints accept `scope`, a nonempty string of at most 1,024 characters, without a build-system block. It takes precedence over the block's `scheme` (`xcode.scheme`, `mix.scheme`, `gradle.scheme`) and must match `scheme` on the client's test reports. The server uses it for the baseline and branch overlay and stores it under the existing `build_context.scheme` key, with the runs request's `coverage_policy`, so the run reads, baseline links and coverage carry keep the same scope. The optional legacy blocks still supply the rest of the context (Xcode's `test_plan` and `destination`, Mix's `app`). Clients omitting both scope forms retain their existing unscoped baseline lookup, so any commit whose measured set lists a scheme can be its baseline; clients needing isolated test groups must send a scope.

One hook still reads Xcode's names directly:

- **Module hashing.** The run tab's module-level hash data is Xcode's `xcode_targets` (see [UI](#ui)). A build system without hashing skips no modules, so its runs show the impact run's own module table.

### Once / Struo

Once, now named Struo, selects affected test targets from its declared graph and package ownership, produces portable test plans and reports hosted partitions to Tuist. **Graph selection remains the strict default.** Coverage exclusion is an explicit, approximate opt-in: executed source lines do not describe every compile-time dependency, resource or dynamically loaded input.

The integration reuses the shared test-report, baseline and impact-run endpoints with `build_system: "once"`. `Coverage.supported?/1` accepts Once; canary and production still require the existing account selection flag. Native collectors normalize coverage before upload; the server neither parses native profiles nor constructs runner filters. The provider contract uses:

- **Identity:** canonical target as `module`, empty `suite`, opaque native unit ID as case `name`, identically in test reports, evidence and skip decisions. Display names cannot replace opaque identities.
- **Compatibility:** the same versioned `scope` in baseline and runs requests and `scheme` in test reports, bound to collector/configuration and current test inventory, plus the same `platform`. Production-source contents must not define the scope, or an ordinary edit could never use historical evidence.
- **Observation:** the neutral `coverage` block (tool/version, repository-relative files, Git blobs, executable lines and counts, partial status) and `coverage_evidence` (paths and measured scopes). An isolated exact case can supply test evidence; an aggregate target profile supplies none and cannot authorize per-test exclusion.
- **Selection:** resolve an ancestral baseline, diff against that baseline, then request a decision for graph-selected modules. The response is a skip list, never a replacement current inventory. A module-only skip entry means every baseline test in that module was excluded, so trusting it requires a compatible complete current inventory.

The runs request may send `coverage_policy` (`"strict"`, the default, or `"instrumented"`). It is kept in `build_context.coverage_policy` for audit and no longer changes the decision: since rules version 4 a changed file that no evidence includes selects nothing unless a tracked pattern matches it ([Tracked files](#tracked-files)), so the zero-hit proof `instrumented` used to skip a single target has nothing left to decide. Actual coverage hits, failed tests and missing or stale per-test evidence still select tests.

The first client increment collects isolated Go cases and narrows only whole targets, retaining portable plans' complete-inventory validation. It must retain a target unless every current unit is explicitly excluded by compatible evidence. Unknown/new/changed test inputs, partial or failed collection, unsupported collectors, incompatible or stale inventory and provider failures all retain graph-selected work. Once's tracked files are Struo/Once manifests, Starlark graph rules, Go module/workspace manifests and locks, and mise/toolchain pins; a change stops coverage narrowing. Other adapters retain graph selection until they supply compatible observations. Full runs periodically refresh history and detect coverage-selection misses.

For an early-adopter Go project, enable `coverage_per_test = true` on its `go_test` targets and configure its Tuist infrastructure destination and credentials. From a clean repository-root checkout with an `origin` remote, publish a full observation, then plan from the complete diff against the baseline:

```sh
struo test --all --coverage-report --format json
struo query test-plan --changed-path shared/source.go --format json
struo query test-plan --changed-path shared/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json --format json
```

Repeat `--changed-path` for every changed path. The command without `--coverage-selection` uses graph selection only. Discovery compiles and lists the current native tests, so fresh workers need no retained test results. Baseline publication uploads bounded Git ancestry and listings through the existing history APIs; history or checkpoint processing may initially be unavailable, in which case selection retains graph work. Schedule full observations periodically rather than treating selected runs as replacement baselines. Struo's `fixtures/test_selection/go_coverage/validate.sh` exercises this flow against a disposable Tuist project, including fresh workers and conservative fallback controls.

## Naming

Users see selective testing, the name they already know, with coverage as its second strategy. "Selective testing" and "test selection" are umbrellas, since the default already selects tests and other strategies may follow, so paths name the strategy and code names the technique.

| Layer | Name |
| --- | --- |
| UI | "Test Selection" in navigation, and the run page's existing "Selective Testing" tab |
| API | `/api/projects/{account}/{project}/tests/selective-testing/coverage/…`: `POST …/baseline` and `POST …/runs`, beside `/tests/coverage`, `/tests/shards` and `/tests/git-history`. Another strategy gets its own segment beside `coverage`. |
| Server | `Tuist.TestImpactAnalysis`, with the decision in `Tuist.TestImpactAnalysis.Decision` and the evidence in `Tuist.TestImpactAnalysis.TestEvidence`; the controller is `TuistWeb.API.SelectiveTestingCoverageController`, next to `SelectiveTestingTargetsController`; the UI's reads are in `Tuist.Tests.Selections` |
| PostgreSQL | `test_impact_runs` (impact runs with their decisions), `test_impact_diffs` (their diffs) and `test_impact_baselines` |
| ClickHouse | the `test_evidence_*` evidence and its `test_impact_line_*` line sets, and `test_impact_run_id` on `shard_plans` and `test_runs`; the baselines are PostgreSQL's `test_impact_baselines` |

The Xcode client's names are under [Configuration](#names-in-the-xcode-client).

## Concepts

| Concept | What it is |
| --- | --- |
| **Baseline** | The nearest ancestor of the checked-out commit with a live baseline record of the requested scope on the same platform: the commit's full runs, kept 31 days. They say which tests exist and give the checkout's blobs. See [Baselines](#baselines). |
| **Version** | A test's file set in one scope (scheme and platform) and the hash of those files' Git blobs when it ran. A test has as many versions as distinct contents its files had; the decision matches its newest 50. See [Content-addressed evidence](#content-addressed-evidence). |
| **Confirmation** | A version's result, `passed` or `failed`, at one commit, with the run that recorded it and, for a pass, the line sets coverage carry adds. |
| **Evidence** | The files a test and its suite's setup executed, stored as its versions and confirmations. What ran outside every test and suite, such as an app's launch at process start or a Mix application's boot, belongs to no test. The fold writes it from `coverage_files` evidence, which then expires after two days; selection and coverage carry read only the stored versions, so the two always agree. |
| **Diff** | The changed files between the baseline and the commit that is actually checked out, with each file's status, blob and affected test modules: at most 5,000 entries plus the total count. Keyed by checked-out commit and baseline, so it's computed once and reused by every invocation on that commit. A dirty checkout's diff is its working tree's, so it's stored under the run instead (`commit_sha` `<sha>:<run id>`, `Runs.diff_sha/1`), where no clean run of the commit reuses it, and is never written as the commit's file changes. The changed files its client marked `dirty` are also kept on the run (`test_impact_runs.dirty_files`, for the file retention), which is how the run page tells them apart. |
| **Impact run** | The decision for one test invocation: the diff, the build context, the requested modules, the outcome and reason, the rule trace and the counts. Runs with a reason are recorded too. It knows nothing about shards: a shard plan points to it. A retried invocation creates a new one. |
| **Decision** | Every test the baseline's runs executed in the modules left, selected or skipped with the rule that decided it and the changed file that matched. Only the selected tests are stored, on the impact run; the skipped ones are the baseline runs' other tests in those modules. It records intent; `test_case_runs` records the outcome. |

## Baselines

`Tuist.TestImpactAnalysis.Baselines.resolve/3` walks the commit graph (`Tuist.GitHistory.ancestors/3`) from the checked-out commit, or, when the server's history doesn't have it, from every parent and ancestor the client sent that the history has, nearest first. A known ancestor's distance from the checkout is its position in `ancestor_shas`: exact for linear history, approximate across merges. With none of them in the history the walk can't start, and the answer is `history_unknown`. The walk only starts in repositories where the project has a live baseline, and walks a little deeper each time (64, 256, 1,024 commits, then the history window), reading the baselines among the commits it reached once per step, so the common case reads a few dozen commits.

A commit is a baseline when it has a live **baseline record** (`test_impact_baselines`, PostgreSQL, `Tuist.TestImpactAnalysis.Baseline`, not expired) of the requested scope:

- of the requested scheme (the build-system block's `scheme`, `BuildSystem.scheme/1`); a request without a scheme accepts any;
- on the requested platform (see [Scope and platform](#scope-and-platform)); a request without a platform matches only runs that recorded none.

The fold (`Tuist.TestImpactAnalysis.Fold.record/2`) writes one for every scope a commit's **full runs** measured, once their results are processed and while their evidence is whole: runs at the commit whose `coverage_reports` row (the PostgreSQL ledger of run totals) isn't `partial` (no filter narrowed them and every shard reported) and whose impact run, if they have one, skipped nothing. A run whose impact run skipped tests or modules (`skipped_count` above zero) is partial whatever its coverage says, as a Mix client reports it: Xcode clients report a run whose only skips are the single tests the skip file removed as full, and it wouldn't list those tests. The record holds only the runs (`test_run_ids`), the commit, the branch and when they ran. Its runs give the two things a decision needs from the baseline: which tests exist (the tests they ran), and the checkout's blobs (the blobs they reported, with the diff applied). Each test's evidence is found by content, wherever it was recorded. A test without test-scoped evidence is still in the runs, and is selected as `no_evidence`. A commit whose runs are still being processed has no baseline yet, and no request waits for one.

A selective run never makes its commit a baseline, since it doesn't say which tests exist. It still writes evidence for every test it ran (see [Content-addressed evidence](#content-addressed-evidence)), so a branch's next run skips what it passed whichever commit is the baseline. A later full run at a commit adds a newer record, and readers take the newest.

Distance isn't capped by a commit count. What bounds it is the baselines' 31-day retention, the history window, and the diff's 5,000-file limit; since a project's default branch runs in full at least daily, the nearest baseline is rarely more than a day behind. A checkout whose ancestors have no live baseline within the history window records `no_baseline`.

| Result | When |
| --- | --- |
| The baseline: `sha`, the full runs it holds (`run_ids`) and its `distance` in commits | The nearest ancestor with a live baseline of the scope |
| `history_unknown` | The history has none of the checked-out commit and the parents and ancestors the client sent, so the walk can't start |
| `no_baseline` | No live baseline of the scope within the history window, or the project has none to walk from |

The runs request resolves the same baseline again (`baseline_sha:` fixed) and records its runs on the impact run (`baseline_run_ids`).

- **A large diff applies no coverage.** Above 5,000 changed files the run records `diff_too_large`, keeps its baseline and counts its tests, and executes every test hashing left.
- **Every run refreshes evidence.** A run writes evidence for every test it ran, full or selective, so the next run decides from the newest evidence. A skipped test writes nothing. Evidence and baselines expire after 31 days unconfirmed; a commit older than its newest live baseline's reach runs every test as `no_baseline`.

## Impact analysis rules

`Tuist.TestImpactAnalysis.Runs.create/2` checks the diff first: a changed tracked file (`Decision.tracked_path/2`, the first in path order that matches the project's tracked files) means every test of the modules left runs, with outcome `fallback`, reason `tracked_file_changed` and that path, and nothing else is read. Otherwise `Tuist.TestImpactAnalysis.Decision.decide/4` decides every test the baseline's runs executed in the modules left, each by its own evidence ([Content-addressed evidence](#content-addressed-evidence)), wherever it was recorded:

| Reason | Decides |
| --- | --- |
| `unaffected` | Skips a test when one of its newest 50 versions matches the checkout byte for byte and the newest such confirmation, at a commit whose tracked files are the baseline's, passed. |
| `failed_last_run` | Selects a test when that confirmation failed, or, when nothing matches, when the baseline's runs failed or flaked it. |
| `test_file_changed` | Selects a test nothing matches when a changed path is test code in the file set its baseline run confirmed: its own test file or a test file its suite's tests executed, so a suite whose file changed runs whole. |
| `impacted` | Selects a test nothing matches when another path in that file set changed. |
| `no_evidence` | Selects a test nothing matches and no changed path explains: a test the build system records no test-scoped evidence for, one whose files the report held without blobs, or one whose only versions are older than its newest 50. New tests aren't in the baseline's runs and aren't on the skip list, so they run. |

A selected test's reason explains it; only the match decides it. `test_file_changed` and `impacted` name the first changed path in path order (test code first) among the paths the diff changed since the baseline's runs, in the version those runs confirmed. A test whose files changed and then changed back is skipped, since its version matches again.

**A changed file no evidence includes selects nothing** unless a tracked pattern matches it, which the diff check catches before any rule runs. Rules version 3 had a rule, `owned_without_evidence`, that selected every test of the `affected_modules` of such a file; it is gone, and the UI keeps its label for decisions stored under version 3. See [Tracked files](#tracked-files) for the trade-off.

**A module that gained a file is never skipped whole.** `mark_added/2` keeps a client-diffed added file as the matched path of its module's skipped tests, so the skip list names them one by one and a test the file adds runs. A server diff names no modules, so a run whose diff the server took lists every skipped test, except on Mix (see [Applying the selection](#applying-the-selection)).

**A skipped test needs a name.** A skipped test without a `test_cases` row is selected as `undecided`, since the skip list identifies tests by name. Tests the baseline's runs didn't execute aren't on the skip list either, so a missing decision can only select more.

**Stored as the selected tests, on the run.** `Decision.encode/1` groups the selected tests, and the skipped tests that kept a matched path (reason `unaffected`), by reason and matched path, and stores each group as the tests' positions in the run's universe: every test it decided, ordered by test case id, a byte or two per test where an id takes 16. It goes in the impact run's PostgreSQL row (`decision`) with the universe's size and digest, in the runs request's one insert, so no reader sees the run without its decision. `Decision.stored/2` reads the universe again from the baseline runs' `test_case_runs` and decodes the positions against it; a universe that no longer has that size and digest (the baseline runs' tests expired) reads as no decision. A run that selects all of 200,000 tests stores about 25 KB. `Decision.store/3` also copies the decision to ClickHouse's `test_impact_run_selected` (one row per stored test), which the run page's Tests tab reads; runs only ClickHouse holds are read from that copy. Each impact run stores `rules_version` (bump `@rules_version` in `Tuist.TestImpactAnalysis` when a rule's behaviour or the order changes) and a `rule_trace`: per rule, how many tests it selected and skipped.

The baseline isn't a rule: it's resolved first, and a run without one records the reason there's none. `diff_too_large` isn't a rule either: `Runs` checks the count before reading any evidence.

**Tracked files are the coverage carry list.** The check reads the setting coverage carry already stops at, so a commit where carry stops makes selection fall back. Carry matches a skipped test the way selection does: it takes the newest confirmation of one of its newest 50 versions whose files all have the commit's blobs, at a commit whose tracked files are the commit's, and adds that confirmation's line sets ([Code coverage](code-coverage.md#the-pipeline), step 6). A narrower list would skip tests whose coverage then shows as unknown; a wider one would fall back for no reason. The defaults are the project's build system's (`GitHistory.settings/1` picks them by `build_system`), plus the patterns the project configured at the commit, which carry reads from the commit's own impact runs ([Tracked files](#tracked-files)), so a monorepo commit that only touches another toolchain's build files doesn't make selection fall back. Carry doesn't stop at them for a target skipped by its hash, which it trusts for every build input ([Code coverage](code-coverage.md#the-pipeline), step 5), so a fallback's modules that hashing skipped still carry. Xcode's is under [Rule inputs on Xcode](#rule-inputs-on-xcode).

**`affected_modules` name a test file's modules.** For each changed file the client lists the test modules whose test code it is: the test targets that own it on Xcode, the modules a `*_test.exs` defines on Mix, the projects whose unit test source sets hold it on Gradle; empty for any other file. The server reads it only for added files (status `A`): a module that gained a file is never skipped whole (see [Applying the selection](#applying-the-selection)), so a test the file adds runs. Older clients that still send every dependent module only make the server prune less.

## Tracked files

A tracked file is one whose change can affect any test without showing in coverage: dependency pins, build settings, toolchain versions, a migration, a fixture a test reads. A change to one makes the run fall back to every test of the modules hashing left (`tracked_file_changed`). Every other changed file selects only through the tests' evidence: one no evidence includes, and no pattern matches, selects nothing.

**Patterns.** Each build system has defaults in `GitHistory`'s `@tracked_file_globs` (listed under each build system's rule inputs). The project adds its own with `tracked_files`, repository-relative globs (`*`, `**`, `?`, `[...]`, as `ExcludedPaths` translates them) the client resolves from the project's root and sends with every runs request. A pattern that starts with `!` excludes what it matches, a default or the project's own include alike, so a project can opt out of a default such as `**/project.pbxproj`. `Tuist.TestImpactAnalysis.TrackedFiles` merges both and returns the first include that matches a changed file, after the excludes, with whether it's a default. The impact run stores the patterns (`tracked_files`) and the one that matched (`matched_pattern`); the runs response returns `matched_pattern` and `matched_pattern_default`, and the branch overlay, coverage carry and the run's pages read the same matcher. The patterns are part of the project's configuration, so they belong to a commit: carry has no request, so it reads them from the impact runs of the commit's runs (the newest when there are several), and a commit without one has only the defaults. A new run at the commit folds it again, so the cached reported coverage, keyed by the fold's version, never holds stale patterns.

**Where a project declares them.**

| Build system | Configuration |
| --- | --- |
| Xcode | `Tuist.swift`: `.selectiveTesting(strategy: .coverage(trackedFiles: ["Fixtures/**", "!**/project.pbxproj"]))`, relative to the directory of `Tuist.swift` |
| Mix | `mix.exs`: `tuist: [selective_testing: [strategy: :coverage, tracked_files: ["priv/gettext/**"]]]`, relative to the project's directory. The client also sends the `lib/**` and `priv/**` of every path dependency inside the repository, which aren't compiled with counters |
| Gradle | `settings.gradle.kts`: `tuist { selectiveTesting { trackedFiles.addAll(listOf("src/test/resources/**")) } }`, relative to the root project |
| Cargo | `tuist.toml`: `[selective_testing] tracked_files = ["tests/fixtures/**"]`, or the same table under `[workspace.metadata.tuist]` in `Cargo.toml`, relative to the workspace root |
| Bazel | `tuist.toml`: `[selective_testing] tracked_files = ["testdata/**"]`, relative to the workspace root, once Bazel reports coverage and selects by it |

The request field is the same for every build system, so a client that starts selecting needs no server change beyond `BuildSystem.selects?/1`.

**What it borrows.** Datadog Test Impact Analysis selects nothing for a changed file no coverage includes and lets the project list tracked files, a change to which runs every test, and mark tests unskippable; Gradle Develocity Predictive Test Selection and Nx affected both take extra inputs as globs on top of what the tool infers; Bazel target determinators treat `BUILD` and `.bzl` files as inputs of everything below them. From Datadog: the rule (untracked, uncovered files select nothing) and the per-project list on top of defaults. From Nx and Develocity: `!` excludes in the same list rather than a second setting. From the target determinators: Bazel's defaults.

**The trade-off.** Selecting nothing for an uncovered file skips tests that depended on it in a way coverage can't see: a template a test renders through a compiled module, a resource loaded at runtime, a constant folded at compile time. `owned_without_evidence` caught those for a whole module at once, which on a suite where most files belong to one module (an OTP application) meant every test for a README, a `.pot` file or a new migration. The project now names those inputs, and the defaults cover the common ones per build system. Full runs on the default branch catch what a project hasn't named.

## Coverage paths

A project in a monorepo names the part of the repository its coverage and selection act on with `paths`: repository-relative globs (the same syntax as `tracked_files`) where a `!` pattern excludes. Excludes win, a list with only excludes covers everything else, and no `paths` means the whole repository. Clients resolve patterns written relative to the configuration file and send them on the test report's `coverage` block and on the runs request (`Tuist.Tests.Coverage.Scope`).

- **At store time.** `Coverage.rows` and `Evidence.record` drop the files outside the run's `paths`, so neither the coverage nor the per-test evidence ever holds them, and file sets are hashed over in-scope paths only. `coverage_reports.paths` records the scope a run was stored under.
- **At decision time.** `Runs` drops the changed files outside the request's `paths` before the tracked-file check and the rules, and `TrackedFiles.matcher/3` only matches inside the scope, defaults and the project's own patterns alike. Another product's `mise.toml` or `mix.lock` therefore neither falls back nor selects. The stored diff stays whole. `test_impact_runs.paths` records the scope, which carry and the run pages read with `tracked_files`.
- **A scope change never falls back.** Narrowing is exact at once. Widening leaves the newly added paths without evidence until runs record it; a change to one selects nothing meanwhile, as for any file no evidence includes.
- **The trade-off.** A test that runs code outside its project's paths isn't selected when that code changes, so a project lists the shared code its tests run. Datadog Code Coverage (`services[].paths`, `ignore`) and Codecov (`ignore`, flag paths) scope figures the same way, applied when coverage is processed.

## Client ↔ server flow

Only for the coverage strategy. Default selective testing keeps its own flow and creates no impact run.

The decision is made once per invocation, before the build: in the plan job for sharded runs and in the single job otherwise. Shards make no impact-analysis calls and need no Git history.

1. **Prune.** The client runs its default selective testing. Every test module in scope is either left to decide or skipped because its hash matched.
2. **Publish the history.** The client uploads the commits the server's graph lacks and the branch heads, as the run's report does (`GitHistoryService.publish`: `POST …/tests/git-history/commits/missing`, then `POST …/tests/git-history/commits`), so a new commit is in the graph before the baseline is asked for. On CI a shallow clone is first deepened until the server has the commits' parents (`connectedGitHistory`), within the history window and `deepen_budget_seconds`. The history is the commit `gitInfo` reports, the checked-out commit, so on a pull request's merge checkout it's the synthetic merge commit, the same one the diff and `commit_sha` use. It's gated as the report's is: on CI or with coverage upload, not with `TUIST_GIT_UPLOAD_ENABLED=false`, with no remote reads under `TUIST_GIT_UNSHALLOW_ENABLED=false`, and never for a run that reports without credentials. The process keeps the collection and whether its commits are up (`GitHistoryCache`, keyed by the repository's top level, commit, project and server), so the report sends them only if this upload failed. A failure only warns, and only with coverage; selection goes on.
3. **Baseline.** `POST …/tests/selective-testing/coverage/baseline` with the checked-out commit, its parents (`parent_shas`), the platform and the build context. With step 2 done the server's graph has the checked-out commit and its parents. The parents also let the server place a commit its history doesn't have: a new commit whose history step 2 couldn't upload, or a pull request's synthetic merge commit, whose two parents are the base-branch tip and the pull request head. It's a merge checkout when the ref is a `refs/pull/` ref, `GITHUB_SHA` (where set) is the checked-out commit, and that commit has two parents. The parents are read from the commit object, since a depth-1 checkout grafts them away. The response is `baseline_sha` and `diff_cached`, or `null` with a reason. `diff_cached` is always false: the client sends the diff it computes and the runs request decides from that diff, never from a stored copy read back, which a ClickHouse replica behind the write may not hold (older servers answered true when the diff was stored). When the history doesn't reach the checkout (`history_unknown`), the client deepens a shallow clone once by 100 commits (`git fetch --no-tags --filter=blob:none --deepen=100 origin <refs>`, through the pull request ref and the base branch) and repeats the request with `ancestor_shas`: the checkout's ancestors it now has, nearest first, at most 200. If the answer is still `history_unknown`, it goes on with that reason. After a successful step 2 this retry is only the fallback for when the history couldn't be uploaded or the upload is off.
4. **Diff**, only with a baseline and only when it isn't cached or the checkout is dirty. When the baseline isn't in the checkout, the client deepens a shallow clone once by 100 commits, unless the retry in step 3 already did: a clone is deepened at most once per invocation. It diffs the baseline against the checked-out commit, not the pull request head, reading only trees, and adds the working tree's changes, only those to files Git tracks, as the coverage run's `git_dirty` counts them, each marked `dirty`. Each changed file gets its `affected_modules`. A baseline the client can't reach is `history_unavailable`: a full clone without it, a shallow clone with no ref to deepen or no `.history` remote access, a deepen that failed or ran out of budget, or a baseline more than 100 commits beyond the checkout.
5. **Runs.** `POST …/tests/selective-testing/coverage/runs`, synchronous, with a 30 s timeout: the build context, every test module in scope with whether hashing skipped it (`modules: [{name, skipped}]`), the same `parent_shas` and `ancestor_shas` as step 3, and either the baseline (plus the diff when step 3 asked for it) or the reason there's none. The server records an impact run and returns its `id`, the `outcome` (`selected` or `fallback`), the `reason` coverage isn't applied and its `matched_path` (on `fallback`), the counts, and on `selected` the skip list. A timeout or an error means default selective testing on the client, with a warning and no impact run. When every module is skipped, the server skips the diff and the rules and records a `selected` run that selects nothing.
6. **Act on the outcome** (see [The outcome on the client](#the-outcome-on-the-client)).
7. **Plan shards** (sharded runs only), after the build as today: `POST …/tests/shards` with `test_impact_run_id` when the outcome was `selected`. The server plans the suites that have selected tests, at suite granularity. Without the ID it plans as today.
8. **Read a shard** (sharded runs only), by reference and index as today. For a plan that points to an impact run, the response also carries `skipped_tests`, the shard's skip list.
9. **Run** with the skip list applied (see [Applying the selection](#applying-the-selection)).
10. **Upload** as today, plus `test_impact_run_id` on `POST …/tests`, for runs with a reason too, sharded or not. It's stored on the test run, which is how the run page finds its impact run. The history step 2 uploaded isn't sent again; the commit's file listing still goes up once the run exists.

### Server-resolved baselines (Mix)

`tuist_ex` replaces steps 2 to 4 when the server stores commit files (older servers answer 404 and get the flow above):

1. **Publish the history and the checked-out commit's files together**, once per commit, before the build: `POST …/tests/git-history/missing` (`findMissingGitHistory`) answers which of the client's commits the graph lacks and, for the checked-out commit (`files_sha`, with its `parent_shas`), whether its files are missing, with bases and a signed URL as below; the client PUTs the files, then `POST …/tests/git-history` (`uploadGitHistory`) stores the commits and branch heads first and then the files, answering `files_status`. The bases also come from the client's own commits, nearest first, so a head whose parents the graph doesn't have yet still diffs from a known commit. Each is one request: the client's history holds at most the project's `window_commits`, which both endpoints take (more is a 422), so `upload_batch_size` doesn't apply; both bodies go raw-DEFLATE compressed (`Content-Encoding: deflate`); without the settings the client sends nothing and the next run sends it. A project without coverage gets only the commit half. The coverage report skips the files when this stored them. The separate `…/files/missing` and `…/files` endpoints below do the same for the files alone; selection uses them when the history upload didn't store the files.
2. **Upload the checked-out commit's files** (when step 1 didn't), `POST …/tests/git-history/files/missing` returns the commits whose files the server doesn't know, each with up to 8 **bases**, commits whose files it knows (`FileChanges.bases/4`): the commit's nearest written ancestors by depth, then written commits that share a parent with it, which is how a pull request's merge checkout (a new commit for every push and every move of the base branch) diffs against the previous one instead of sending the whole tree. The client counts the paths each base it has changes (`git diff --name-only`, trees only), fetching the nearest one into a shallow clone without blobs when it has none and CI history access, and PUTs the smallest `git diff --raw -z --no-renames --no-abbrev`, or `git ls-tree -r -z --full-tree` when no base helps, raw-DEFLATE compressed, to the signed URL. `POST …/tests/git-history/files` streams it from storage into ClickHouse and writes the commit's file changes before answering (see [The checked-out commit's files](#the-checked-out-commits-files)). A dirty checkout uploads its commit's files too: the commit is what it checked out.
3. **Runs** with `resolve_baseline: true` and no baseline or diff: the server resolves the baseline as the baseline request would, takes the diff from both commits' stored files (`GitHistory.changed_files/4`) and decides, in one request. The diff is stored whole in `test_impact_diffs`, with the run's uncommitted files over it, under `Runs.diff_sha/1`, so the Changed files tab and carry read it after the commits' file changes are rewritten or expire. The run records `server_diff`; for a run recorded while server diffs weren't stored, the tab takes the diff from both commits' file state again (`Runs.server_diff/1`). A dirty checkout sends no `changed_files` either, only its whole uncommitted list as `uncommitted_files`, with their working-tree and commit blobs (`tuist_ex`, the Xcode CLI and `tuist cargo`; also on fallbacks, so the run can be a baseline); a client without that list sends its uncommitted changes as changed files marked `dirty`, which the server reads the same way. The server lays them over the stored diff, each replacing its path's committed change and dropping out when its blob is back to the baseline's. When its upload didn't store the checked-out commit's files, the client says why in `fallback_reason`: `commit_files_pending` while the upload is still being written (`pending` in `findMissingCommitFiles`, `pending_files` in `findMissingGitHistory`: not missing, so not uploaded again, but not readable yet), `commit_files_unavailable` when the upload failed or the repository's remote URL is unknown. When either commit's files can't be read once the baseline is found (the checkout's, for those reasons, or the baseline's: expired, never uploaded, or truncated), the server records a fallback with the client's reason, or `diff_unavailable` when it gave none (its files were stored, so the baseline's are missing), counted against the baseline like any fallback, and every test runs. The checkout's files may have become readable by then, and the run then selects as usual; without a baseline, the walk's reason wins. The server no longer answers 409 `diff_required`, so `tuist_ex` releases that sent their own diff after it get the fallback too, and run every test. Only a server without the files endpoints, which answers them 404, gets steps 3 and 4 from the client.

The server diff has no `affected_modules`. The rules read it only for an added file, to keep a module that gained one from being skipped whole; a Mix test file defines new ExUnit modules, which no checkpoint knows, so they always run. On every other build system a run whose diff the server took names each skipped test instead of skipping modules whole (`Runs.whole_modules?/1`), so the tests a new file adds run without knowing its module.

### The checked-out commit's files

A commit's files reach the server as a whole tree or as a diff from a commit whose file changes are written (`git_file_changes`, not only a staged listing), which is the commit's tree too: the base's files with the diff applied. Either is staged as an object, which the write reads back: the client's own upload (kept, with a PostgreSQL `git_commit_uploads` row, until the commit's file changes are written and the listing retention passed), or, for an inline listing, one deflated object the server writes per request. The write runs in PostgreSQL under the repository's ref lock: the entries are copied (`COPY`) into a temporary table, so no request parameter carries them and their size is unbounded, and the commit's rows are written in the same transaction that marks the listing written, so a read right after the write sees them on any server.

- **An uploaded diff** (`tuist_ex`, [above](#server-resolved-baselines-mix)) carries modes and both blobs. `GitHistory.record_upload/4` stages it, records the listing row with its base (`git_commit_listings.base_sha`, `diff_count`) and writes the file changes under the repository's ref lock; when it can't finish (another write holds the lock, the commit has no place yet) `FileChangesWorker` does, from the staged object, while it's kept. A diff that no longer applies (the base's changes expired between the two requests, it adds a path the base has, or changes or deletes one it lacks) is unstaged and answered `rejected`, and the client uploads the tree.
- **An inline selection diff** from older clients: a clean checkout's whole diff (not capped at 5,000) against a baseline whose file changes are written. The runs request writes it as the commit's file changes (`GitHistory.FileChanges.write_from_diff/5`), with its listing row, so when the client asks `listings/missing` before uploading the commit's listing, the commit isn't missing and the client uploads nothing. The diff carries no mode, so a path keeps the baseline's and an added path is a regular file. The commit has to be in the graph to have a place: a new commit's history is usually uploaded after the run, so the runs request finds it only when an earlier invocation uploaded it, and `listings/missing` tries again from the stored diff (`Runs.write_file_changes/3`), after the client published the commit's history and before it uploads the listing. A commit no ref owns gets a detached ref; one whose first parents reach no owned commit is left to the upload.

Nothing is written, and the client uploads the listing as before, when the checkout is dirty, the diff was capped, the baseline's file changes aren't current or its listing is truncated, the diff doesn't apply to the baseline's files (it adds a path the baseline has, or changes or deletes one it lacks), the result exceeds `commit_file_limit`, the commit has a listing already, or another write holds the repository's ref lock (the write doesn't wait for it). A write that fails never fails its request. An uploaded diff or tree has no `commit_file_limit`: the limit and truncation apply only to the listing endpoints older clients use. The listing row records the files as never uploaded (`git_commit_listings.staged` false): the commit's files are known only while its file changes are current, so it counts as missing once they aren't, and an upload then replaces the row.

### Baselines come from runs without selection

Selection doesn't treat any branch specially: the default branch selects like any other. Users run `tuist test --no-selective-testing` on the default branch, and on any other branch that shouldn't select, so each of its commits with a run is a full run with fresh evidence, and a pull request's baseline is usually its merge base. Excluded branches the user configures are a later step (see [Known limits](#known-limits)).

### The outcome on the client

| Outcome | What runs | Why |
| --- | --- | --- |
| `selected` | What hashing left, minus the skip list | Modules with nothing selected aren't built at all where the build system can avoid it |
| A reason (outcome `fallback`), `not_enabled`, a failed or timed-out request | What hashing left | Coverage evidence isn't applied |

There's one path whatever the outcome: the client gets the baseline if there is one, prunes by hash, records the impact run (with the baseline when it has one, and the reason coverage evidence isn't applied when there is one) and runs what hashing left minus what the run skips. A run with a reason skips nothing, so every test of the modules hashing left runs and a coverage run never runs more than a default one. The client sends the impact run's ID, whatever its outcome, with every test upload of the invocation and with the shard plan. A fallback stores no decision, so an Xcode plan for one is built as without a run, and its shards restore the run from the test products' run metadata. A Mix plan keeps it, since Mix shards learn the run only from the plan.

A `selected` outcome can leave nothing to run on any build system, for example on a commit that changed only documentation. The run still reports, with the impact run, `coverage_enabled` and, when it collects coverage, an empty `partial` `coverage` block. The block folds its commit even when no other run measured it: the figure is what the impact run skipped, carried from its evidence ([Carried coverage](code-coverage.md#carried-coverage)), so the commit gets a complete figure and stays in its branch's trend.

## Runs API

Both endpoints are in `TuistWeb.API.SelectiveTestingCoverageController`, under `/api/projects/{account}/{project}/tests/selective-testing/coverage`.

| Operation | Request | Response |
| --- | --- | --- |
| `POST …/baseline` (`resolveTestImpactBaseline`) | `build_system`, `commit_sha` (required); `parent_shas` (the checked-out commit's parents; on a merge checkout, the base-branch tip and the pull request head), `ancestor_shas` (at most 200, the rest ignored), `platform`, the build system's block (`xcode` or `mix`) | `TestImpactBaseline`: `baseline_sha` (nullable), `reason` (`history_unknown` asks the client to deepen and repeat the request with `ancestor_shas`), `diff_cached` |
| `POST …/runs` (`createTestImpactRun`) | `build_system`, `head_sha`, `modules [{name, skipped?}]` (required); `commit_sha` (defaults to `head_sha`, keys the diff), `parent_shas` and `ancestor_shas` (as in the baseline request), `baseline_sha` or `fallback_reason`, or `resolve_baseline` (the server resolves the baseline and diffs the stored files itself; see [Server-resolved baselines](#server-resolved-baselines-mix)), `changed_files [{path, status, blob?, affected_modules?, dirty?}]` (`dirty`: the working tree has the file differing from the checked-out commit; absent when only commits changed it, or from a client that doesn't report it) with `changed_files_count`, `dirty`, `uncommitted_files [{path, status, blob, head_blob}]` (every file the working tree changed against the checked-out commit, with its working-tree and commit blobs, `""` when absent: a dirty run that sends it can be a baseline), `platform`, `git_branch`, the build system's block | `TestImpactRun`: `id`, `outcome`; `reason` and `matched_path` on a fallback; `counts {requested, selected, skipped}` and `skipped_tests [SkippedTest]` on `selected` |
| `POST …/tests/git-history/missing` (`findMissingGitHistory`) | `repository_url`, `shas` (at most `window_commits`, nearest first), `files_sha`, `parent_shas` | `missing_commits`, `missing_files [{sha, bases, storage_key, upload_url}]` (empty without coverage), `pending_files` |
| `POST …/tests/git-history` (`uploadGitHistory`) | `repository_url`, `object_format`, `commits` (at most `window_commits`), `branch_heads`, `files {sha, storage_key, base_sha?}` | `files_status` (`written`, `queued`, `rejected` or `invalid`) and `files_reason`, absent without `files` or coverage; the commits are stored regardless |
| `POST …/tests/git-history/files/missing` (`findMissingCommitFiles`) | `repository_url`, `shas` (at most 100), `parent_shas` (of a commit the graph may not have yet) | `missing [{sha, bases, storage_key, upload_url}]`, `pending` (uploaded, still being written) |
| `POST …/tests/git-history/files` (`uploadCommitFiles`) | `repository_url`, `sha`, `storage_key`, `base_sha` (absent for a whole tree) | `status`: `written`, `queued` or `rejected`; 422 for a key that isn't the project's or an upload that doesn't parse |
| `POST …/tests/shards` (`createShardPlan`) | gains optional `test_impact_run_id` | unchanged |
| `GET …/tests/shards/{reference}/{index}` (`getShard`) | unchanged | gains `skipped_tests [SkippedTest]` and `test_impact_run_id` for a plan that points to an impact run, whatever its outcome |
| `POST …/tests` (`createTest`) | gains optional `test_impact_run_id` | unchanged |

`SkippedTest` is `{module, suite?, name?}`, named the same way for every build system. Both responses call the list `skipped_tests`, since a shard read doesn't depend on which selection produced it; the shard read's existing `skip` (the catch-all's identifiers as strings) is unchanged. The runs response includes `skipped_tests` on every `selected` outcome; sharded clients ignore it and read their shard's list.

- **Required stays minimal.** Only what every build system has is required. A required field can't become optional without breaking generated clients.
- **One block per build system.** Xcode's build context goes in `xcode` and Mix's in `mix`; the server reads only the block of the request's `build_system`. Cargo sends only the generic `scope`; Gradle gets its own block when it needs fields. A field moves to the top level only once a second build system needs it.
- **`build_system` is recorded, not used.** It's stored on the impact run and shown on its Configuration sub-tab.
- **New fields are optional**, with a default that keeps today's behaviour. **Values that will grow are strings, not enums**: the CLI's generated client turns enums into frozen Swift enums, so an unknown value would fail decoding.

## Sharding

- **Selection and planning are separate calls.** The runs call writes the selected tests before the build; `POST …/tests/shards` plans them after it, as today. A plan points to its impact run (`shard_plans.test_impact_run_id`); the impact run holds no shard information, so runs with a reason need no second planning path.
- **Plans are per suite.** A coverage plan holds only the suites with selected tests (`Runs.shard_units/2`, from the stored decision), stored in `shard_plan_test_suites` like any suite plan, and each shard's selected tests stay in the stored decision. Nothing is stored twice.
- **Shards are balanced on what will run**: each suite is priced at its selected tests' `test_cases.avg_duration`, a test without one counting as the median of those with one. Skipped work can lower the shard count.
- **Each shard's skip list is narrowed to its work.** A regular shard runs only its suites and skips the unselected tests inside them. The catch-all shard keeps its role of running every suite no other shard owns, so new suites still run; its list adds the modules with nothing selected, the other shards' suites, and the unselected tests everywhere else.
- **A plan never drops its run.** The runs request stores the decision with the run, in one PostgreSQL row, so a run that can be read has its whole decision, and the plan reads it whatever ClickHouse's replicas hold. A plan whose impact run, or a selecting run's decision, can't be read, because the ID names no run of the project, the baseline's tests expired, or the run is one only ClickHouse holds and the read reached a replica its insert hasn't, waits about four seconds for it (`Shards.plan_inputs/3`) and then answers 503 with `Retry-After` rather than planning without it, which would run every test and leave the shards' coverage reading as a full run. The CLI retries a 503, and tuist_ex retries `createShardPlan` on a 503 only, since a plan it answered otherwise may exist. A fallback, or a selection of nothing, plans as described above.
- **Shards can't disagree.** The decision is fixed before planning, and a shard reads the same plan and stored decision. Re-running failed shards gets the same run; re-running the whole workflow gets a new plan and impact run.
- **Mix plans per module.** A Mix shard runs test files, which can't be narrowed to suites, so `BuildSystem.shard_granularity/1` is `module` for Mix: `Runs.shard_units/2` returns no suites, the plan job sends only the test modules with something selected, and the plan balances them as without a selection, keeping `test_impact_run_id`. Each shard read carries the run's whole skip list (`Runs.skipped_tests/2`) and the run, and the shard keeps the entries of its own files. A selection of nothing still plans every module, so each shard reports the run. A fallback plans every module and keeps the run too, so its shards report it without a skip list and their test runs show the reason on the Selective Testing tab and the Test Selection page, which lists only the impact runs a test run points to.
- Immutable shard plans (reporting version 1) drop coverage at ingest, so sharded runs on them never become baselines.

## Applying the selection

The server sends a skip list of `{module, suite?, name?}` entries (`Runs.skip_entries/2` unsharded, `Runs.shard_skip/4` per shard): the tests in scope that weren't selected.

- A test the server doesn't know, such as one added in the change, isn't on it and runs, which keeps the invariant.
- Tests are never collapsed into a suite, because a suite can gain tests the server hasn't seen.
- A module is one `{module}` entry only when none of its tests is selected, it gained no file, and the server knows that: the run sent its own diff, whose `affected_modules` name the modules each added file belongs to, or it's a Mix run, where a module is defined in exactly one file, so a new file defines a new module and a test added to an existing one changes its file. A run whose diff the server took (`server_diff`) on any other build system names every skipped test (`Runs.whole_modules?/1`): a Swift extension or a Gradle source set can add tests to a module from a file the server diff doesn't tie to it. Such a list is as long as its skipped tests, about 80 bytes of JSON each. `test_file_changed` selects the suites of a changed test file; for a module that gained one (a changed file with status `A` naming it in `affected_modules`), `Decision.decide/4` keeps the file as its skipped tests' `matched_path` (never shown: the Tests tab reads it only for selected tests), and `skip_entries/2` and the catch-all shard list them test by test, so a suite or test the new file adds runs.
- `{module, suite}` entries appear only in the catch-all shard's list, for the other shards' suites.
- The skip list is never stored as names: it's derived per request from the stored decision and the baseline runs' test names.

### Per build system

Every client receives the same list and turns it into its own filters; Xcode's are under [Applying the selection on Xcode](#applying-the-selection-on-xcode) and Gradle's under [Applying the selection on Gradle](#applying-the-selection-on-gradle). Whatever the mechanism, a test missing from the list runs, and quarantine keeps its existing path.

## Data model

Impact runs and their decisions live in PostgreSQL (`Tuist.TestImpactAnalysis.RunRecord`, through `Tuist.TestImpactAnalysis.Storage`): the shard plan reads a run a few hundred milliseconds after the runs request wrote it, and its shards, the fold and coverage carry read it again, so it's stored where a committed write is what every reader sees, and the selections pages read it there too. Earlier releases also wrote the run and its decision to ClickHouse (`test_impact_runs`, `test_impact_run_selected`); the runs only ClickHouse held were copied over once (`RunsBackfill`, queued by a migration on its own `test_impact_backfill` queue, with a decision only where ClickHouse held all of it and its tests are still the run's universe), and nothing writes or reads those tables any more until a later release drops them. Diffs are PostgreSQL rows too (`Tuist.TestImpactAnalysis.DiffRecord`): the Changed files tab, coverage carry (`TestEvidence.checkout_blobs/3`, a run's stored diff first, then, for a server diff recorded before those were stored, `Runs.server_diff/1`) and `listings/missing` read a run's diff back. Matching and reasons still use the request's own diff (`TestEvidence.verdicts/3`, `Decision.decide/4`). Earlier releases kept diffs in ClickHouse's `test_impact_diffs`; the release that moved them copied every row over (`DiffsBackfill`, keeping each row's `inserted_at`) and wrote a best-effort copy there for one release, and the next dropped the table.

| Table | What it holds | Retention |
| --- | --- | --- |
| `test_impact_diffs` (PostgreSQL, `Tuist.TestImpactAnalysis.DiffRecord`) | One row per project, checked-out commit (a dirty checkout's own key, `Runs.diff_sha/1`, up to 109 characters) and baseline, the primary key; a diff stored again under it replaces the row: `changed_files`, the `(path, status, blob, affected_modules)` tuples compressed with `:erlang.term_to_binary/2` (stored as is, `STORAGE EXTERNAL`), and `changed_files_count`: a client's diff, at most 5,000 since clients stop there, a diff the server took from the stored files, whole, or a diff laid over a dirty baseline's files. Indexed by `inserted_at` for retention. About 44 bytes a path, 20 MB for production's 31 days on Dec 9. | `TUIST_COVERAGE_FILE_RETENTION_DAYS` (31), pruned daily by `Coverage.Workers.RetentionWorker` (`Storage.prune_diffs/1`) |
| `test_impact_runs` (PostgreSQL, `Tuist.TestImpactAnalysis.RunRecord`) | One row per invocation, runs with a reason included: `head_sha`, `commit_sha`, `baseline_sha`, `baseline_run_ids`, `git_branch`, `dirty`, `strategy`, `build_system`, `platform`, `build_context` (the build system's block: Xcode's `scheme`, `test_plan` and `destination`, Mix's `scheme` and `app`, each capped at 1,024 characters), `outcome`, `reason`, `matched_path`, `rules_version`, `rule_trace` as `(rule, selected, skipped, verdict)`, `requested_modules` (the modules left to decide; the skip lists and the run page derive skipped tests from them), `skipped_modules` (each module the client skipped because its hash matched, with its number of tests in the baseline, 0 until the baseline is confirmed), and the counts. Once the baseline is confirmed, `requested_count` and `skipped_count` include the baseline's tests in the modules hashing skipped, so `requested = selected + skipped`; a run with a reason then counts the modules left as selected, since all of them run. Runs that end before the server confirms the baseline record zeros, no `baseline_sha` (even when the client sent one), and the reason there's none, a selection of nothing included. With a dirty checkout's uncommitted files as parallel arrays (`dirty_paths`, `dirty_statuses`, `dirty_blobs`, `dirty_head_blobs`), and its decision (`decision`, `universe_count`, `universe_digest`). Indexed by `inserted_at` for retention and by `(project_id, inserted_at)` for the Test Selection page's period reads. | `TUIST_COVERAGE_RUN_RETENTION_DAYS` (365); the uncommitted files `TUIST_COVERAGE_FILE_RETENTION_DAYS` (31), both pruned daily by `Coverage.Workers.RetentionWorker` (`Storage.prune/1`) |
| `coverage_reports.platform` | The platform each coverage run tested, for baseline matching. | With `coverage_reports` |
| `shard_plans.test_impact_run_id` | The impact run a coverage plan distributes. | With `shard_plans` |
| `test_runs.test_impact_run_id` | The impact run of the invocation, set at ingest like `shard_plan_id` (also on `shard_test_reports` and the summary views built over them). | With `test_runs` |
| `test_evidence_versions`, `test_evidence_confirmations`, `test_evidence_filesets` | Content-addressed per-test evidence; see [Content-addressed evidence](#content-addressed-evidence). | 31 days |

- **The link sits on the test run**, not the impact run, because the impact run is written before any test run exists. Linking it the other way would mean updating a ClickHouse row after upload, and an impact run whose build fails would never get one. `test_runs` has no TTL, so an old test run can keep an ID whose impact run expired; its tab then says so.
- **Retention.** Diffs share the coverage file retention; runs keep the overview's statistics for as long as coverage run totals. Both tables are in `Tuist.Tests.Coverage`'s retention tables, so `mix tuist.coverage.retention` re-applies a changed setting. Evidence, baselines and stored decisions have a fixed 31 days (see [Content-addressed evidence](#content-addressed-evidence)).
- **One copy of the evidence.** Selection and carry read only the evidence tables below, written once per run from its `coverage_files` evidence, which then expires. Skipped tests produce no `test_case_runs` rows.
- These are stored customer data: `server/data-export.md` documents them.

### Content-addressed evidence

`Tuist.TestImpactAnalysis.TestEvidence` keeps each test's evidence by the content of the files it executed, so a decision reuses a run at any commit whose files the checkout reproduces, without walking history or reading per-commit test maps. It's written for every project with coverage, whether or not it selects.

- **Version.** A test's file set in one scope (scheme and platform, hashed into `scope`): the repository paths it and its suite's setup executed, plus the test files its suite's tests executed, so a changed test file decides as `test_file_changed` does. `fileset_id` hashes the sorted paths; `state_digest` hashes their Git blobs in path order. Tracked files aren't in the key: a change to one would give every test a new version at once and push its useful versions out of the newest 50. The decision matches the newest 50 versions per test, newest by when they were first recorded (`created_at`).
- **Confirmation.** A version's result at one checkout, `passed` or `failed`, with the run that recorded it and, for a pass, the line sets its test and its suite's setup ran. Keyed by the run's **checkout key** (`Checkout.key/3`): its commit, or `<commit>~<digest>` when its checkout had uncommitted tracked files, the digest of their paths and working-tree blobs. Not keyed by a digest of the commit's tracked files, because a commit's fold can run before its file listing is uploaded; readers compare the commit's tracked files when they read, and the suffix with the baseline's.
- **Write rules** (`record/2`, from `Fold.record/2` for every instrumented, processed run whose evidence is whole, selective runs included, oldest first). A run from a dirty checkout records like any other: its versions are keyed by the working-tree blobs it executed (read from its own stored diff, `Runs.diff_sha/1`), so they match wherever those contents come back, committed or not, and it counts toward its commit's coverage. When its client sent its whole uncommitted list (`uncommitted_files`, stored as `test_impact_runs.dirty_files` with `dirty_head_blobs`), it can also be a baseline, so a project whose CI regenerates a lock file on every job still gets one; an older client's dirty run, whose list holds only the changed files, makes no baseline and confirms at `<commit>~unknown`, which nothing reads:
  - a test that passed writes its version, keeping the earliest `created_at` and refreshing `confirmed_at`, and a `passed` confirmation at the run's commit with its line sets;
  - a test that failed or was flaky writes a `failed` confirmation at the run's commit for each of its newest 50 versions in the scope, whatever files the failing run executed: a run that stopped early or took an error path has a file set of its own, which no stored version holds, and an older version would otherwise still match and skip it. A test without a stored version writes nothing, since nothing matches it and it runs anyway;
  - a confirmation's status is last-writer-wins by the run's `ran_at`, and a decision takes the newest confirmation among the versions that match, so a failed test runs until one run passes it again, as `failed_last_run` did before. That pass recovers only the version it ran under; a version that hasn't passed since the failure runs once more if the checkout matches it again, such as after a revert;
  - a file the report holds without a blob leaves the test without a version;
  - a skipped test writes nothing: its evidence stays the run that last executed it.
- **Replicas.** Evidence inserts take no quorum and reads take no sequential consistency: both waited on Keeper while holding a ClickHouse connection. A replica behind can then miss a run's newest `failed` confirmations, and a decision on it would skip a test that just failed. So on a replicated cluster a run with failed or flaky tests first records them in PostgreSQL (`test_evidence_pending`, `Tuist.TestImpactAnalysis.PendingFailure`), writes its evidence, then marks the row confirmed once every replica holds those tests' failed confirmations or newer ones. `verdicts/3` selects every test of an unconfirmed row in the scope as `failed_last_run`, so a lagging replica makes more tests run, never fewer. The next fold retries rows left unconfirmed, and rows older than a day are deleted. Line numbering (`test_impact_line_paths`, `test_impact_line_patterns`) is numbered from what is stored, so the numbering lease is held until every replica holds the same rows. A single server writes no pending rows.
- **Read** (`verdicts/3`, inside `Decision.decide/4`): the checkout's blobs are the baseline's runs' blobs with the stored diff applied. A version matches when its digest over those blobs equals the recorded one. Its confirmations count when their commit's tracked files equal the baseline's (`GitHistory.changed_files/4` with the tracked include pattern; the request's own check already compared the checkout's with the baseline's) and their key's digest is the baseline's (none for a clean baseline), and the newest decides: `passed` skips, `failed` selects as `failed_last_run`.
- **Dirty baselines.** Fold groups a commit's runs by scope and working-tree state (`Checkout.state/1`, none for a clean checkout), so a clean and a dirty checkout of one commit are separate baselines, the newest chosen; the baseline row names the dirty run's impact run (`test_impact_baselines.dirty_impact_run_id`). Its runs measured the working tree, so the request lays the baseline's uncommitted files over the diff from its commit (`Checkout.overlay/2`): a path the checkout holds at the baseline's working-tree blob drops out (a lock file regenerated alike), and any other is a change with the checkout's blob, or none when unknown, which no evidence matches. A tracked file among them falls back as `tracked_file_changed`, as a clean checkout of a commit whose baseline regenerated it does. That diff isn't the commit's, so it's stored under the run (`Runs.diff_sha/1`), and the run records `baseline_dirty`. The coverage paths apply as to any diff: the overlay and the checkout's uncommitted files are filtered to them ahead of the tracked-file check, and an uncommitted file outside them is never a tracked file, so it leaves the checkout key alone.
- **Carry** (`Tuist.TestImpactAnalysis.Carry`, from `Reported.compute/3`): a skipped test carries the line sets of the newest valid matching confirmation (`matches/4`), against the commit's blobs (the commit's reported blobs, then its impact runs' checkout blobs, then its file listing). Line sets are stored once per project and week (`test_impact_line_sets`, `test_impact_line_patterns`, `test_impact_line_paths`), identified by a hash of their files and lines, as before; a confirmation names its week (`epoch`).
- **Retention.** Only each test's newest 50 versions per scope are kept, the ones every read matches. 50 is a starting point to revisit against production's storage and lookup times: in a replay of a month of pull request traffic it kept 99.9% of skips, and 98.9% with pull requests left open for 4 days, at about 39 stored versions and 6 file sets per test: after writing a run's evidence, the fold deletes its tests' older versions with their confirmations (in `TestEvidence.record/2`, a check that costs one read when no test went past 50). Both backfill migrations prune the same way once they finish. File sets aren't pruned: they change rarely and are shared across tests and versions, and the carry plans commits keep name them (see [Code coverage](code-coverage.md)), so they expire 31 days after a run last wrote them. Within that cap, versions still expire 31 days after their last confirmation, so a test skipped for a month runs once more; confirmations and stored decisions 31 days after they were written; a week's line sets 31 days after the week ends.
- **Cost.** One statement per run and table on write. The prune adds one read per run, and three deletes when a test went past 50 versions (about 2 s at 200,000 tests). A read is one statement over the requested modules' 50 versions per test, so it stays flat whatever the retention.

| Table | What it holds |
| --- | --- |
| `test_impact_baselines` (PostgreSQL, `Tuist.TestImpactAnalysis.Baseline`) | One row per scope and set of full runs at a commit: the runs, the branch and when they ran. |
| `test_evidence_filesets` | Each distinct file set once per project: its paths, and which are test code (`test_paths`), whose lines carry leaves out. |
| `test_evidence_versions` | One row per test, scope, file set and digest, with `created_at` and `confirmed_at`. |
| `test_evidence_confirmations` | A version's result per commit, the run, and a pass's line sets. |
| `test_impact_line_sets`, `test_impact_line_patterns`, `test_impact_line_paths` | Carry's line sets, once per project and week. |
| `test_evidence_pending` (PostgreSQL, `Tuist.TestImpactAnalysis.PendingFailure`) | A replicated cluster's runs whose failed tests not every replica held yet, for a day at most. |

**Migration.** Release A creates the tables, backfills `test_impact_baselines` from the live checkpoints (`20261130110000`, reusing their ids) and the evidence tables from the live snapshots (`20261130130000`, oldest first, recording each done snapshot in `test_evidence_backfills`), and switches the code. Release B backfills the snapshots old pods wrote during release A's rollout, then drops `test_impact_snapshots` and the `test_impact_snapshot_*`, `test_impact_run_decisions` and `test_evidence_backfills` tables.

## Scope and platform

- **The invocation defines the scope.** The client sends the modules left after hashing and its build context, and selection only narrows that set. Shard plans have no scope of their own: a plan belongs to one invocation, and so does an impact run.
- **Evidence is per commit, not per scope.** A test is identified by module, suite and name. Its evidence is the union across every invocation that ran it, which can only select more. The requested scope still has to be one the baseline commit ran whole.
- **A baseline matches the request's platform.** The same test can execute different files on two platforms, so `Baselines` only picks a commit whose full runs recorded the requested platform. A test the matching baseline didn't run still falls to `no_evidence`. A request without a platform matches only runs that recorded none.
- **Platform, not OS version.** CI pipelines almost always test one platform per invocation, and projects that test several run each in its own job at the same commit, so each finds a same-platform baseline. OS versions of one platform mostly change over time, as toolchains and simulators are upgraded: matching them would leave runs without a baseline after every upgrade. Evidence doesn't record the device or OS version either.

What scope and platform mean for Xcode is under [Schemes and destinations](#schemes-and-destinations), and for Gradle under [Scope on Gradle](#scope-on-gradle).

## Server cost

The runs request is a lookup over data the baseline already ingested, so it's synchronous.

- The decision is one statement over the requested modules' baseline tests and their newest 50 versions each: it reads those versions' file sets, computes their digests over the baseline runs' blobs with the diff applied, and joins the matching confirmations. Its cost grows with the tests and their file-set sizes, not with retention or how many versions the 31 days accumulated (see the design evaluation's benchmark for 200,000 tests). The diff is stored per commit and baseline; decisions are recomputed on every run.
- No request waits on a job: a commit whose coverage isn't folded yet simply isn't a baseline.
- Commit files at scale (a 500,000-file tree, 1,000 commits of history; wall time and BEAM memory): a whole listing costs 2.7–3.8 s and writes a million rows whatever changed; an uploaded diff of 100 paths costs 57 ms, and of 10,000 paths 147 ms. The server's selection diff takes 20 ms for 100 changed paths, 31 ms for 5,000 and 193 ms (50 MiB) for 50,000, where comparing two whole states took 2.5–3.1 s and 360–400 MiB. A staged inline diff writes 5,000 entries in about 110 ms and 50,000 in 0.7 s; with parameters, a 50,000-entry diff failed.
- A client that sends its files sends each commit's once, as the change from a commit the server knows, through object storage; the server takes the selection diff from the stored files, reading only the paths with a row on one commit's chain and not the other's (`FileChanges.changed/4`, one query). Older clients send the changed paths and blobs inline. Writing the checked-out commit's file changes from either adds, under the repository's ref lock, a read of the diff's paths at the baseline and one `INSERT … SELECT` over the diff's paths and those the baseline and the commit's place disagree on, plus one statement per 200 written commits above the commit when it's written below others.

## Reasons coverage isn't applied

An impact run can carry a reason why coverage evidence won't narrow the modules hashing left: every test in them runs, as default selective testing would run them. A reason doesn't mean there's no baseline: the client sends one when it found none (`no_baseline`, `history_unknown`, `history_unavailable`), and the server records one for a run that has a baseline (`tracked_file_changed`, `diff_too_large`, `diff_unavailable`, and `commit_files_pending` or `commit_files_unavailable`, which the client sends with `resolve_baseline` and the server records only when it can't diff; runs recorded before dirty checkouts were selected may carry `dirty_checkout`). A dirty checkout has no reason of its own: evidence is matched by blob, so its uncommitted changes, with the working-tree blobs the client sends (`git hash-object`), are changed files like committed ones, and a tracked file among them falls back with `tracked_file_changed`. The API and storage call such a run's outcome `fallback` and the reason `reason` (`fallback_reason` in the runs request), and the UI says "Coverage not applied".

Selection fails open to default selective testing, as the quarantine fetch does. Reasons are plain strings, never enums, so the server can add one without breaking older clients, which treat an unknown outcome as `fallback`.

| Situation | Result |
| --- | --- |
| No ancestor in the history window has a live baseline (31 days) of the scheme on the requested platform | `no_baseline`, from the baseline request: default selective testing |
| The history has none of the checked-out commit, its parents and its ancestors, even after the client deepened by 100 commits and sent `ancestor_shas` | `history_unknown`, from the baseline request: default selective testing |
| More than 5,000 changed files in a client's diff (a server diff has no cap) | `diff_too_large`: default selective testing |
| A tracked file changed | `tracked_file_changed` with the path, before any rule: default selective testing |
| The baseline isn't in the checkout and the single deepen of 100 commits didn't reach it, or couldn't run | `history_unavailable`, sent by the client: default selective testing |
| The stored diff vanished, or, with `resolve_baseline`, either commit's stored files can't be read though the client's were stored (usually the baseline's expired, were never uploaded or are truncated) | `diff_unavailable`: default selective testing. |
| With `resolve_baseline`, the client's upload of the checked-out commit's files is still being written, and the server can't diff | `commit_files_pending`, sent by the client: default selective testing |
| With `resolve_baseline`, the client couldn't upload the checked-out commit's files (the upload failed, or the repository's remote URL is unknown), and the server can't diff | `commit_files_unavailable`, sent by the client: default selective testing |
| The project or account isn't enabled | `not_enabled`, from the baseline request: default selective testing, nothing stored |
| A request timed out or failed | Default selective testing on the client, with a warning. A runs request the client gave up on may still write an impact run, which no test run points to, so the UI leaves it out |

There's no separate accuracy measurement. Default-branch runs are the safety net: a test coverage skipped on a branch that breaks shows up as a regular failure once the change reaches the default branch.

## UI

| Where | What it shows | Data |
| --- | --- | --- |
| Sidebar | "Test Selection" under Tests, for projects whose build system selects (`BuildSystem.selects?/1`: Xcode, Mix and Gradle) when `test_impact_analysis_enabled?/3` (`TestSelectionsLive.enabled?/2`). The runs list names each run by its test plan, scheme or, for Mix, OTP application | |
| Test Selection page (`TuistWeb.TestSelectionsLive`, `/tests/test-selection`) | The period's skip rate (bars), estimated time saved and runs, with trends. The time saved is the skipped tests' baseline durations, stored per test run and reason in `test_run_selections.avoided_duration_by` when its row is recorded (`Selections.skipped_durations/1`: the decision's skipped tests while it is kept, else the baseline's requested tests no test run of the impact run executed), so it outlives the decision's 31 days. When hashing skipped anything in the period (`split?`), the skip rate and time saved are stacked into "Skipped by coverage" and "Skipped by module hash", and the widgets' descriptions give the period's split; otherwise, as for build systems without hashing, they're one series. A run's `skipped_count` includes the tests in the modules selective testing skipped by hash, so a run's skip rate is `skipped / requested` (the share of modules hashing skipped for a run without a baseline). The period's skip rate and its trend are the dashboards' test selection effectiveness over the period's impact runs: their test runs' avoided tests over their tests in scope, pooled, as `test_run_selections` recorded them (`Tuist.Tests.RunSelections`), the avoided tests of an impact run several test runs share counted once; then the period's impact runs (one row per impact run, its tests run out of requested, opening the Selective Testing tab of the latest test run that points to it). A run with a reason decides no test but still skips modules by hash: one with a baseline stored the tests in those modules as skipped and reads like any selection, and one without a baseline has no tests to count, so it reads the test modules hashing left out of all requested and the share hashing skipped, with its reason. Only impact runs some test run points to count, so a run whose client timed out stays out of the figures and the list | PostgreSQL's `test_impact_runs` in the range (the list is a PostgreSQL query, searched by scheme and test plan), with the range's `test_runs` (from its start to a day past its end) grouped by `test_impact_run_id`, and to their rows in `test_run_selections` (`avoided_by` and `avoided_duration_by` per reason) |
| Test run page, Selective Testing tab (`TuistWeb.TestSelection.RunTab`) | Outcome, counts and baseline, then the Tests, Modules, Changed files and Debug sub-tabs. A sharded run's shards are on the Overview tab, and the Tests tab shows each test's shard. The rest of the invocation (scheme, destination, commit) is on the run's Overview tab. The counts are the selected tests out of requested and the skipped tests; the skip rate as on the Test Selection page; the skipped modules (the keys of `skipped_modules`) out of all requested modules; and the estimated time saved, from the baseline durations of every skipped test, in skipped modules too. The test run's overview card, Selective Testing, shows the selected tests out of requested and the skipped tests for a run with a baseline, the skip rate as on the Test Selection page, and the modules hashing skipped out of all requested modules. Whether a run shows as a selection depends only on its baseline (`Selections.has_baseline?/1`): a run with a reason and a baseline (`tracked_file_changed`, for one) shows its counts, baseline and sub-tabs, its Tests the tests that ran under its reason. A run without a baseline shows the reason, titled Coverage not applied, followed by the run page's existing selective testing table when the run has default selective testing data. The tab shows for a run with a `test_impact_run_id`, or when the run has default selective testing data, which alone shows only that table. A run without a baseline also shows only that table when it has one: coverage decided nothing to show. Once the impact run expired, the tab says so instead of hiding. | The run's impact run |
| &nbsp;&nbsp;Tests | Every requested test, its decision and the rule, and its shard, filterable by decision, reason and shard; the outcome is on the Overview tab | The run's decision (`Decision.stored_groups/1`, once ClickHouse confirms the universe's size and digest), passed to ClickHouse as each group's reason and path with its positions as gaps, matched to the baseline runs' tests numbered by id (`row_number()` over the sorted ids), the others in the requested modules as skipped, read only for the page shown; a decision that's expired lists none. The baseline's tests in the keys of `skipped_modules` follow, with reason `module_skipped`. For a run with a reason that found its baseline, nothing is stored: the baseline's tests in `requested_modules` are selected under the run's reason. The rows name the rule, not the file that triggered it; a test case run's tab shows the file |
| &nbsp;&nbsp;Modules | Per module left to decide, tests selected of requested, skip rate within the module, why it runs and estimated time saved, then the modules hashing found not changed, each with its number of tests in the baseline. A test run with module-level selective testing data shows the run page's existing selective testing table here instead. | The Tests rows grouped by module, then `test_impact_runs.skipped_modules`; the replacement reads Xcode's `xcode_targets` (`Xcode.has_selective_testing_data?/1`) |
| &nbsp;&nbsp;Changed files | Path and status, the tracked-file pattern that matches it, and how many tests it selected (in a `tracked_file_changed` fallback, which stores no decision, each tracked file is credited with every test the run selected, since any one of them alone runs them all), filterable by Files: a run with coverage paths lists, and counts in the tab's label, only the changed files inside them by default (In coverage paths, `Tuist.Tests.Coverage.Scope` over the stored files, the ones the decision considered), with All listing the whole diff and Tracked its tracked files, which are always inside the paths; a run without paths lists the whole diff as before. A note shows when the diff was capped at 5,000 files. The API and MCP list the whole diff. For a dirty checkout it lists every changed file, committed and uncommitted, each uncommitted one with an Uncommitted badge (from `test_impact_runs.dirty_files`; `uncommitted` in the API). A dirty run recorded before dirty checkouts were selected stored no diff, so it lists its uncommitted changes alone, saying so. A run whose diff the server took (`server_diff`) and didn't store, recorded while server diffs weren't stored, reads it from both commits' file state again. Without any stored files the tab shows no count and says the diff is past retention | `test_impact_diffs` or Git file state (`server_diff`), and the selected bitmaps' cardinality per `matched_path` (a tracked-file fallback's `selected_count`) |
| &nbsp;&nbsp;Config | The run's tracked-file patterns, 20 a page with the one a fallback matched first, each with its source (a Tuist default or the build system's configuration file) and the file it matched; the only tab of a fallback without a baseline | `Selections.tracked_patterns/3`: the defaults and the run's `tracked_files` |
| &nbsp;&nbsp;Debug | Tuist operators only (`Accounts.tuist_operator?/1`): the rule trace (selected, skipped and verdict per rule, aborts highlighted), then the reason coverage evidence wasn't applied and its matched path and pattern, when there is one | `test_impact_runs` |
| Test case run page, Selective Testing tab (`TuistWeb.TestSelection.TestCaseRunTab`, `?tab=selective-testing`) | Why the test ran (rule, matched path), its shard, and the files the baseline's evidence says it executed, the changed ones first | The run's stored decision for the test, and the file set of the version its baseline run confirmed, or its newest version (`Selections.baseline_covered_paths/2`) |

## Reads

The API, the MCP tools and the CLI read a run's selection through `Tuist.Tests.Selections.Query` (schemas in `Tuist.Tests.Selections.Schemas`), the same reads the run tab uses. They're read-only and not gated by the flag: a run without a coverage selection reads empty or null.

| Read | API | MCP | CLI |
| --- | --- | --- | --- |
| A run's summary: strategy, baseline, requested, selected, skipped and estimated tests | `selective_testing` on `GET /tests/:id` | `get_test_run` | `tuist test show` |
| Runs by strategy | `selective_testing` (`coverage` or `module_hash`) on `GET /tests`, also in `query`; each row's `selective_testing_strategy` | `list_test_runs` | `tuist test list --selective-testing` |
| The tests a selection decided, with decision, reason, matched path, shard and outcome | `GET /tests/:id/selective-testing/tests` | `list_selective_testing_tests` | `tuist test selective-testing list` |
| The changed files since the baseline | `GET /tests/:id/selective-testing/changed-files` | `list_selective_testing_changed_files` | `tuist test selective-testing changed-files` |
| Why a test case run's test was kept | `selective_testing` on `GET /tests/test-cases/runs/:id` | `get_test_case_run` | `tuist test case run show` |

The strategy is the run's latest `test_run_selections` row (`RunSelections.strategy_filter/3`, a Flop filter scoped to the project's rows). A fallback is recorded under `coverage`, so the `coverage` filter includes it; its tests' reason tells it apart. A run with no selective testing data has no row: it matches neither value, only `-selective_testing:"…"`. The summary has no outcome or reason, since those are each test's. Its counts are the run's `test_run_selections` row, the ones test selection effectiveness pools (`scope_tests` as requested, `avoided_tests` as skipped, their difference as selected, and `estimated_tests`), so they're each shard's own and a fallback without a baseline still counts the tests it ran. The baseline comes from the impact run. Until the row is recorded, a few seconds after the run arrives (later when the run's receipts in `coverage_receipts` name test cases or targets some ClickHouse replica doesn't hold yet: `RunInputs.run_status/2`, the fold's count, waited for up to its ten minutes), a run with a `test_impact_run_id` reads its impact run's counts, which its shards share. The period's analytics stay page-only.

## Known limits

- Evidence records what ran, so it can't see compile-time dependencies (a changed macro, a constant folded at compile time). A changed file no evidence includes selects nothing unless it's tracked, so a project lists such inputs in `tracked_files`.
- Inputs outside the project graph and the tracked files (scripts, test data loaded from outside the project, toolchain files) are invisible to both evidence and the graph.
- The 31-day retention is fixed, and no branch is excluded: users pass `--no-selective-testing` where selection shouldn't run, such as the default branch. Excluded branches would go on the strategy, next to `tracked_files`.
- **Content-addressed evidence reaches back 50 versions per test.** A test whose files match only an older version, or only confirmations at commits whose tracked files differ from the baseline's, runs; the next run that passes it refreshes the evidence. A read returns each test's newest 3 confirming commits; when all of them are at commits with other tracked files (other branches' dependency bumps, say), it reads past them, up to 4 times, so they don't hide an older valid confirmation. A decision checks the tracked files of at most 64 distinct commits.
- **No excluded paths, so monorepos fall back on unrelated changes.** The diff spans the whole repository and the default tracked globs match anywhere in it (`**/Project.swift`, `**/Package.resolved`, `**/*.xcconfig`, …). In a monorepo such as tuist/tuist, editing a fixture's `Project.swift`, or anything under another product's folder, makes the CLI project's selection fall back with `tracked_file_changed`. Unrelated files also count toward the 5,000-file cap and inflate the stored diff. Unrelated sources are already harmless, since no test's evidence includes them.
  - **The addition:** repository-relative globs a project ignores, such as `cli/Tests/Fixtures/**`, `server/**` or `app/**`. They apply to both the tracked-file check and the diff, so carry and selection keep one rule set. They'd be configured under `coverage`, next to custom tracked files.
  - **The CLI drops excluded paths before sending the diff**, so they never count toward the cap or reach the server. The server applies the same globs to tracked files when it carries coverage.
- Xcode, Mix and Gradle select. Another build system sends the same requests with its own block, supplies the [hooks](#what-each-build-system-supplies), and adds its entry to `Tuist.TestImpactAnalysis.BuildSystem`.

## Decided against

- **Coverage instead of module hashing, falling back to it.** Coverage then had to decide the tests it has no evidence for: always running them made modules without test-scoped evidence run more than today, and letting the server consult hashes could still run more when a flaky test pulled a hash-matched module back in. Hashing first keeps the coverage strategy a strict improvement on the default.
- **A feature flag in the client.** No released CLI should depend on a flag that's later removed; the manifest option is the client's switch, and the server's `:test_impact_analysis` flag decides per project.
- **A named default strategy, a "none" strategy, or environment overrides.** Leaving the strategy out already means the default, and the existing switch for selective testing already turns selection off; a second way to say either could disagree with the first.
- **Platform-aware evidence.** Recording the exact device and OS version on each test's evidence would let another platform's baseline serve, but a same-platform baseline is nearly always there.
- **Dry-run modes for clients.** They add flags and columns to the client; server-side changes are checked by replaying runs instead.
- **Diffing full file listings on the server for the selection diff.** The payload grows with the repository and large listings are truncated by `commit_file_limit`. The server diff reads the incremental `git_file_changes` instead, which each commit's own diff fed once.
- **The client diffing against the baseline for every run.** It needs the baseline first (a second round trip), deepens shallow clones to reach it, caps at 5,000 files, and sends overlapping diffs for every run and commit. A commit's files are sent once, as a diff from whichever known commit is nearest, and every later diff is the server's.
- **Inline or batched JSON for commit files.** Paths repeat a commit's whole tree per request and JSON triples the size; Git's NUL-separated output, deflated, through signed object storage has no body limit and needs no parsing before the server streams it.
- **Caching decisions per commit.** Decisions depend on evidence, which can still arrive after the first run, and on the rules version. Only the diff is per commit.
- **Per-commit test maps (checkpoints and overlays).** Each commit's full runs wrote every test and an inverted index from files to tests, and a selective run an overlay against it. A decision read only the baseline's map, so a test whose files a selective run or another branch already proved was run again, a second candidate was needed for the branch's newest overlay, and every map copied every test. Content-addressed versions decide each test from any run whose files the checkout reproduces, store a test once per distinct content, and stay flat on read by matching only the newest 50.
- **Per-test versions without a cap (`coverage_test_sources`).** Evaluating every version of every test grows with tests times code states; the newest 50 recover nearly every skip pull requests get from all of them.
- **One table for maps and decisions without weekly line epochs.** Line sets differ between few tests, so storing them once per project and week keeps carry's lines small; a single table would copy them per run.
- **Keeping the baseline's 20-commit cap and `baseline_too_old`.** With daily full runs and 31-day baselines, the nearest baseline is close, and an older one only selects more. Retention and the diff's 5,000-file limit bound the distance instead; the reason is gone from new runs, and old runs keep their label.
- **Checking the baseline's file listing.** The old rules compared each test's blobs with the checkout's, which needed the baseline's complete listing. The maps compare paths against the diff, which the client computes against the baseline, so neither the listing nor `commit_file_limit` limits selection.
- **A `target_changed` rule.** A module's hash includes transitive sources, so it would select nearly everything with evidence. Tests without evidence already run as `no_evidence`.
- **Planning shards in the runs call.** It tied the impact run to sharding settings and needed a second planning path for runs with a reason.
- **An idempotency key on impact runs.** ClickHouse can't enforce uniqueness, and shards already reach the run through the newest plan for their reference.
- **`owned_without_evidence`.** Selecting every test of the modules a changed uncovered file can affect turned a README, a template or a new migration into a full run on a single-module suite. A changed file without evidence selects nothing now, as on Datadog, and the project tracks what coverage can't see ([Tracked files](#tracked-files)).
- **A separate list of test modules or a manifest-based run list for new tests.** A new test isn't on the skip list, so it runs; only a module skipped whole could hide it, which the added file's status already rules out.
- **Storing the skip list, or collapsing it into suites.** It's most of the suite, and a suite can gain a test the server doesn't know, which would then be skipped.

## Xcode

What only the Xcode client and its evidence do.

### Configuration

The strategy is set in `Tuist.swift`, next to the coverage option:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: ["Fixtures/**"])) // omit strategy for the default
    ),
    project: .tuist()
)
```

- **The strategy is optional.** `.selectiveTesting(strategy: Strategy? = nil)` and `.testInsights(selectiveTesting: SelectiveTesting? = nil)`; `nil` means default selective testing. `Strategy` is a struct with static constructors, like `TestInsights.Coverage`, not an enum: adding a parameter to an enum case breaks every manifest that wrote `.coverage`, while a new defaulted parameter on `.coverage(…)` doesn't.
- **Tracked files** (`.coverage(trackedFiles:)`, empty by default) are globs relative to the directory of `Tuist.swift`. The loader makes them absolute and the selector sends them relative to the repository, dropping any outside it.
- **Coverage paths** (`coverage: .coverage(upload:paths:)`, empty by default) follow the same path: relative to `Tuist.swift`, made absolute by the loader with `..` resolved, sent repository-relative by the selector and by the test report's `coverage` block (`CoveragePaths`). With at least one include, the directories of the local Swift packages the graph builds from inside the repository are added (`.package(path:)` in `Tuist/Package.swift`, which loads as an external project outside `.build`, and `Package.local(path:)`): Mix's path dependencies, where the code a project's tests run lives outside its directory. Other generated projects of the workspace aren't added, since a project's own paths usually include them and adding them would undo a narrow include. The client also leaves the files outside the paths out of its `llvm-cov` coverage and out of the bundle's coverage manifest, so a bundle the server reads with `xccov` is scoped too. A locally processed run's evidence is scoped by the server from the coverage block's `paths` on the same request. In remote mode the client uploads the evidence and sends the coverage block with the placeholder run; the processing job carries the block's `paths` to the write once the bundle is parsed. Evidence left in the bundle is scoped by the `paths` the client writes into its coverage manifest. Runs from older clients name none and their evidence is stored whole.
- **It doesn't require this project's runs to upload coverage**: a run that doesn't, or whose coverage is scoped to the run (`.coverage(upload: true, scope: .run)` or `TUIST_TEST_COVERAGE_SCOPE=run`; the loader resolves an unset scope to `.test` under the strategy, `TestCoverageEvidenceService.records(config:)`), selects from what other runs recorded and logs that it records none ([Recording and selecting](#recording-and-selecting)). The run scope leaves out the `TEST_RUNNER_TEST_COVERAGE_ATTRIBUTION_DIR` the run would hand the test processes.
- **Test targets must link [TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.3.0 or later**, which records test-scoped evidence and reads the skip file. The manifest can't check this: a target without it has no test-scoped evidence, so its tests always run (`no_evidence`) and it's only ever skipped whole by its hash.
- **Turning it off** is the existing `--no-selective-testing` (`TUIST_TEST_SELECTIVE_TESTING`): nothing is skipped and no impact run is created. The manifest has no "off" value.
- **Only `tuist test` selects.** `tuist xcodebuild test` doesn't, and `test-without-building` reads the selection a previous build persisted in the run metadata (`RunMetadataStorage.testImpactSkip`).

#### Names in the Xcode client

| Name | Role |
| --- | --- |
| `TestImpactSelector` | Task-local actor (`TestImpactSelector.current`, set by `TestService` for the invocation) that publishes the run's history (through `GitHistoryService`), makes the requests and holds the outcome |
| `TestImpactGraphMapper` | Asks the selector during generation and prunes the modules it returns |
| `TestImpactAffectedModules` | Each changed file's `affected_modules` |
| `TestImpactSkipList` | Turns the skip list into pruning, `-skip-testing` and the skip file |
| `ResolveTestImpactBaselineService`, `CreateTestImpactRunService` | The TuistServer clients. Neither throws: the baseline request has a 2 s timeout and the runs request 30 s, and each maps every failure to default selective testing. |

**Output.** The CLI prints the targets hashing skipped, as today, then coverage's counts (`Coverage-based test selection: N of R tests selected, M skipped by hashing or coverage`, since the counts include the tests in modules skipped by hash) and the modules with nothing selected. A fallback is a completion warning instead, so it shows in the end-of-run summary: `Coverage-based test selection not applied:` with the reason, the matched path and, for a dirty checkout, up to five of its uncommitted files.

### Swift Testing

Under `.coverage()`, Swift Testing tests keep today's target-based behaviour: their target is skipped when its hash matches, and otherwise they run.

- **Test-scoped evidence is XCTest and XCUITest only.** TestCoverageAttribution records no `test` or `suite` scope for Swift Testing (see [Code coverage](code-coverage.md#xcode)), so every Swift Testing test in a target left after hashing is selected by `no_evidence`. Swift Testing tests are therefore never on a skip list TestCoverageAttribution can't honour, and the server needn't know which framework a test uses.
- **Swift Testing runs per target, not per run.** A scheme can list XCTest targets, Swift Testing targets and targets that mix both, even in one file, run in one test process. Target hashes decide first, coverage decides the XCTest tests in the targets left, and Swift Testing tests run whenever their target runs. In a mixed target the listed XCTest tests are removed, and the remaining XCTest tests and every Swift Testing test run.
- **Code that runs outside every test selects nothing.** A host app's launch at process start, before the first test, belongs to no test, so a change to code that runs only then selects no test, as with any file no test executed. A UI test's app launched from a class `setUp` goes to the suite's setup, so its tests are selected.
- **Why not per test.** A Swift Testing trait has no public way to skip a test, it would have to be added to every suite, and Swift Testing runs tests in parallel by default, which leaves overlapping tests without evidence.

### Schemes and destinations

- **The build context is the `xcode` block**: `scheme`, `test_plan` and `destination`, stored in `build_context`. The CLI sends the test targets left after hashing as the modules.
- **A baseline ran the scheme in full.** The requesting scheme must be in the baseline commit's `schemes` and not in `partial_schemes`. Any `-only-testing` or `-skip-testing` narrowing (quarantined tests aside) marks a run `partial`, as described in [Code coverage](code-coverage.md#xcode).
- **Evidence is the union across schemes.** A test run by two schemes at the baseline has the files from both.
- **The platform comes from the destination.** The CLI records an `XcodeGraph.Platform` raw value (`ios`, `macos`, …) read from the `-destination`, simulators and devices folded together, on every coverage upload and sends the same value in the baseline request. It's read from the destination rather than the result bundle's run destinations because the remote-processing path never parses the bundle on the client. Server-processed coverage has an empty platform, so those runs never serve as a baseline for a request that names one.

### Rule inputs on Xcode

- **Test-scoped evidence.** XCTest and XCUITest tests in targets that link TestCoverageAttribution record the files each test executed. Swift Testing tests and targets without the package have none, so `no_evidence` selects them. A UI test's app launched inside a test, or from its class `setUp`, is attributed to that test or suite.
- **Tracked files.** Xcode's `tracked_file_globs` in `GitHistory`: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` and `.xcode-version`, plus `Tuist.swift`'s `trackedFiles`.
- **`project.pbxproj` stays.** In a plain Xcode project with file references it changes whenever a file is added, removed or renamed, so those changes fall back. A project with synchronized folders, the layout Xcode 16 and later create, lists folders instead of files, so the same changes leave it alone and select tests like a generated project. It stays because build settings live there.
- **The diff.** `GitController.changedFiles`. When the baseline commit isn't in the checkout (`git cat-file -e` with `GIT_NO_LAZY_FETCH=1`, so a partial clone doesn't fetch it), the CLI deepens a shallow clone once with `git fetch --no-tags --filter=blob:none --deepen=100 origin <refs>` (`GitController.testImpactDeepenCommits`), through the refs the caller names (the pull request ref and the base branch), within `GitHistoryLimits.deepenBudgetSeconds`. A provider that only names a pull request gets a synthesized `refs/pull/<n>/merge`, which only GitHub serves, and one missing ref fails the whole fetch, so a failed deepen is retried once without it. `TUIST_GIT_UNSHALLOW_ENABLED=false` keeps selection to what the checkout has, as it does the history upload (`GitHistoryService.remoteAccess`). Deepening is preferred to fetching the baseline by SHA (`git fetch --depth=1 origin <sha>`), which is cheaper but relies on reachable-SHA wants that not every Git server allows. After the step 3 retry deepened the clone (`GitController.deepenShallowClone`), the selector passes no refs, so the diff doesn't deepen again. It then runs `git diff --raw -z --no-renames --no-abbrev --ignore-submodules=dirty <baseline> HEAD`, adds the working tree's changes (`git diff … HEAD`) as a second diff, since one diff against the working tree couldn't tell whether staged-only changes make the checkout dirty, and hashes working-tree files with `git hash-object`, dropping any whose content is back to the baseline's. Only trees are read from the object store, never blobs. `dirty` is set when the working tree changed a file Git tracks, and each file the working-tree diff lists is sent with `dirty: true`. Untracked files are left out of both, as the coverage run's `git_dirty` (`GitHistoryService.isDirtyCheckout`, `git status --porcelain --untracked-files=no`) leaves them out: on CI they're mostly what the job wrote, such as build outputs, and counting them made impact runs dirty, so their diff wasn't stored and wasn't reused, and sent them through the `tracked_file_globs` check (one under `Tuist/**` fell back). The cost is that a new source file that isn't committed selects no tests. The selector's own dirty check, which decides whether a cached diff can be reused, is `GitController.uncommittedTrackedFiles`, the same call coverage makes.
- **`affected_modules`.** `TestImpactAffectedModules` lists the test targets that own each changed file, from the generated graph or with XcodeGraphMapper for a plain Xcode project, and nothing for any other file. Paths are compared without macOS's `/private` prefix, which Git reports and XcodeGraphMapper drops; otherwise a new test file in a checkout under `/private/var` or `/private/tmp` would look unowned, and its module could be skipped whole.
- **Hash hits.** Each test target's `selective_testing_hash` and hit are in the command event's `xcode_targets`, which the Modules sub-tab and the tab's visibility check read.

### Applying the selection on Xcode

Selection runs inside project generation. `TestsCacheGraphMapper` tags the test targets whose hash already passed as prunable, as today, and `TestImpactGraphMapper` runs right after it, before anything is pruned. It's registered in the binary cache's graph mapper factory, so it needs a CLI built with the cache. Pruning has to happen there because `xcodebuild test -skip-testing:X` still builds X, and generating again after selection would double generation time.

What each outcome does to the generated graph:

| Outcome | Graph |
| --- | --- |
| `selected` | Modules with a `{module}` entry are pruned too, so they aren't built at all. A run whose diff the server took gets none, so a module with no selected test is built and launched, and the skip file removes its tests |
| A reason, `not_enabled`, a failed or timed-out request | As hashing left it |

`TestImpactSelector.decide` returns the modules to prune, empty for a run with a reason. The impact run's ID goes into `RunMetadataStorage.testImpactRunId`, so every `createTest` of the invocation sends `test_impact_run_id`, including the skipped-run upload of an invocation whose modules hashing all skipped.

A target stores its selective-testing hash once every one of its tests passed or was skipped by coverage: a skipped test is verified at that hash by the evidence that skipped it, so a target some of whose tests the skip file removed is stored when the rest pass, and a target coverage skipped whole (a `{module}` entry, pruned or `-skip-testing`) is stored when the run passes. Otherwise coverage's own narrowing would keep the hash from ever being stored at an unchanged hash, and hashing could skip the target only after a run that executed it in full. A target narrowed by `-only-testing` still stores nothing: what the caller left out was verified by neither. A later run then skips the target by hash, before building it, until its hash changes.

`TestImpactSkipList` turns the skip list into what xcodebuild receives:

| Entry | Unsharded | Sharded |
| --- | --- | --- |
| `{module}` | Pruned from the generated project, so it isn't built or run | `-skip-testing:Module`, appended to the shard's `skip` |
| `{module, suite}` | Never sent | The catch-all shard's list of other shards' suites; already in its `skip`, so ignored |
| `{module, suite, name}` | The skip file | The skip file |

A regular shard runs its suites with `-only-testing`, as today.

**The skip file.** Single tests are removed in the test process. The CLI writes `module/suite/name` lines (`module` the test bundle name, `suite` the XCTest class without its Swift module, `name` as the result bundle names it, `testAdd()`) to a temporary file and sets `TEST_RUNNER_TEST_COVERAGE_ATTRIBUTION_SKIP_FILE` in xcodebuild's environment (`XcodeBuildEnvironment.additionalVariables`, the way `TEST_COVERAGE_ATTRIBUTION_DIR` is passed). xcodebuild forwards `TEST_RUNNER_`-prefixed variables to the test process without the prefix, where TestCoverageAttribution 0.3.0 or later reads `TEST_COVERAGE_ATTRIBUTION_SKIP_FILE` and removes the listed XCTest tests from `+[XCTestCase defaultTestSuite]` before they run.

- It works with `test` and `test-without-building -xctestrun`, hosted unit tests and UI tests, serial and parallel clones, and test plans with their own environment. Every test bundle in the invocation reads the same file and keeps its own entries; lines for tests that don't exist and malformed lines are ignored, and an unreadable file skips nothing. Swift Testing tests are never skipped, even if listed.
- Only targets that link the package can skip single tests, which loses nothing: per-test evidence comes from the package, so a target without it has none and can only be skipped whole.
- Quarantine is unchanged: its skipped tests still go to `-skip-testing`.

#### How a skipped test shows up

A listed test is removed, not marked skipped: it's absent from the result bundle, and a class whose tests were all removed doesn't run its class `setUp`. The run page and the test case pages list skipped tests from the impact run, so nothing is lost. Marking it skipped instead (swapping the test's invocation for one that calls `XCTSkip`) would still run its instance `setUp` and `tearDown`, and ingest would have to tell Tuist's skips apart from the project's own `XCTSkip`.

#### Why not xcodebuild's own options

- **Flags don't scale.** One `-skip-testing` per test hits `ARG_MAX` (1 MiB on macOS, arguments and environment together) at around 15,000 tests, and xcodebuild reads no argument file.
- **The `.xctestrun` doesn't cover everything and changes the command.** Its `SkipTestIdentifiers` can't skip single Swift Testing tests, and using it would split `tuist test` into build-for-testing, an edit, and test-without-building.

### Acceptance tests

`cli/Tests/TuistCoverageSelectionAcceptanceTests` checks selection end to end against a real server. Its test copies the `CoverageTestSelection` fixture, creates a fresh organization and project, records a baseline on `main`, makes changes on branches, runs `tuist test` after each and asserts a few tests each change must or mustn't run.

- **The changes share one baseline.** Recording the baseline is the slowest step, so the source, test file, Swift Testing, merge checkout, app and sharded checkout changes run in one test against one baseline, each on its own branch from the baseline commit. The baseline runs as two shards, so it also covers the server merging shards' evidence; an unsharded baseline is the same run reported once. A decision reads only the baseline's checkpoint and its own branch's newest overlay, so one change's run can't let another skip tests it asserts ran.
- **Baselines run with `--no-selective-testing`**, as a default branch's CI does, since the default branch gets no automatic full run ([Baselines come from runs without selection](#baselines-come-from-runs-without-selection)).
- **Assertions read the CLI's output:** its selection line, which also tells a selection from a run with a reason, and xcodebuild's per-test results. The stored counts are readable since (`selective_testing` on `GET /tests/:id`), but the tests don't assert them.
- **XCTest, not Swift Testing,** so selection can later skip these tests one by one: Swift Testing records no test-scoped evidence ([Swift Testing](#swift-testing)). Not XCUITest either: the tests drive the CLI, and the fixture's own UI tests run through its nested xcodebuild.
- **The CLI runs in process and inherits only `PATH`, `DEVELOPER_DIR` and `TUIST_URL`.** The CLI hands `Environment.current.variables` to the fixture's xcodebuild, so inheriting the whole environment would pass the outer test process's coverage and TestCoverageAttribution variables (`LLVM_PROFILE_FILE`, `TEST_COVERAGE_ATTRIBUTION_DIR`, `TEST_COVERAGE_ATTRIBUTION_SKIP_FILE`) to the fixture when the suite runs with coverage.
- **The fixture's tests run serially, except in the shared baseline.** Parallel testing boots simulator clones on every run, which costs more than it saves for a fixture this size and, on a busy machine, stalls a launch for minutes or fails to launch the UI test runner. The shared baseline keeps clones, capped at two (`-maximum-parallel-testing-workers 2`; one per core saturates the simulator until its services crash under the UI tests), so the evidence of processes in clones Xcode deletes after the run stays covered end to end: only the baseline records the evidence the app change's UI tests are selected by. Serial output names a test's suite on the line that starts the suite rather than on every result line, and the baseline must report all of the fixture's tests, so a misread output can't pass a "didn't run" assertion.
- **Sharded runs plan at module granularity.** A fresh project has no suite timings, and suite granularity would put every suite in the one catch-all shard.
- **A target and scheme of their own, which CI only compiles until canary serves the selection endpoints.** `tuist-project-tests.yml` builds them for testing in a job of its own, which records no test results, selective testing hashes or coverage. The target then joins `TuistAcceptanceTests`, which collects coverage, so these tests record the evidence selection needs to skip them. The test runs the fixture on an iOS simulator nine times, so it stays off the production deploy path. The scheme sets `coverage: false` so `Tuist.swift`'s `coverage` option doesn't turn it on.

Run them locally before pushing any change to coverage-based test selection, on the server, the CLI or both, against a dev server running the change:

```bash
TUIST_EE=1 tuist generate --no-open TuistCoverageSelectionAcceptanceTests
TEST_RUNNER_TUIST_URL=http://127.0.0.1:8080 xcodebuild test -workspace Tuist.xcworkspace \
  -scheme TuistCoverageSelectionAcceptanceTests -destination platform=macOS
```

- **Use the dev server's own port.** A worktree's server listens on `$TUIST_SERVER_PORT`, not always 8080. The suite logs in as the seeded `tuistrocks@tuist.dev`, which `mise run db:seed` creates.
- **`xcode-select` must point at the Xcode the build uses** (`.xcode-version`). The fixture's manifests compile with `/usr/bin/xcrun swift`, and the test harness's mocked environment hands manifest loading no `DEVELOPER_DIR`, so setting it doesn't help: a `ProjectDescription` built by a newer Xcode then fails to parse ("expected '{' in struct").
- **The suite logs in once per run.** A dev server allows 10 logins per IP plus one a minute, so a second run soon after the first fails with `tooManyRequests`: start the server with `TUIST_AUTH_RATE_LIMIT_BUCKET_SIZE=1000`.

## Mix

What only the Mix client (`tuist_ex`) and its evidence do. The client is `TuistEx.Analytics.TestSelection`, called by `mix tuist.test` and `mix tuist.test.build`; the diff is `TuistEx.Git.changed_files/4`, a port of the CLI's `GitController+TestImpact.swift` that must stay in step with it.

### Configuration

```elixir
def project do
  [
    tuist: [
      project: "account/project",
      selective_testing: [strategy: :coverage, tracked_files: ["priv/gettext/**"]]
    ]
  ]
end
```

- **Every run selects, with or without coverage** (`--cover`, `coverage: [enabled: true]` or `TUIST_TEST_COVERAGE=1`), **except a narrowed one**: a run whose own arguments pick its tests (test files or lines, `--only`, `--failed`, `--stale`, `--name-pattern`; `Coverage.narrowed?/1`) runs exactly those and creates no impact run, since selection could skip the test asked for. `--exclude` doesn't narrow. Only a run with coverage scoped to tests (`coverage: [scope: :test]`, `TUIST_TEST_COVERAGE_SCOPE=test`) records evidence, which is the default under the strategy; the run scope (`scope: :run`, `TUIST_TEST_COVERAGE_SCOPE=run`) reports coverage at full concurrency ([Recording and selecting](#recording-and-selecting)). A run without coverage, such as a local `mix test` through the `tuist.test` alias, still publishes the commit's history and files before selecting.
- **Turning it off** is `--no-selective-testing`, on `mix tuist.test` and `mix tuist.test.build`, or `TUIST_TEST_SELECTIVE_TESTING=0`: nothing is skipped and no impact run is created. The run still records evidence, so default-branch runs that pass it are baselines.
- **Not from an umbrella's root**, where each application runs a suite of its own: run inside the application, as for sharding.

### No hashing step

Mix has no module hashing: compiled modules carry no input hash a run can compare, and a test module's dependencies on the project's code are runtime calls Mix doesn't record. So coverage decides every test: the unit is the ExUnit test module, as runs report it; the runs request lists every test module of the suite (each test file parsed without loading it, `TestSelection.index/1`) with `skipped: false`; `skipped_modules` stays empty; and a run with a reason runs everything. The run's skip rate is coverage's alone.

### Evidence

A run that records evidence runs one test module at a time (`--max-cases 1`, appended by `mix tuist.test`), so every ExUnit test records `test` evidence with its lines, its module's `setup_all` included, whether or not its module is `async: true`. Sharding with `mix tuist.test.build` gives back the parallelism. A test that still overlapped something is reported as overlapped and always runs (`no_evidence`). Lines go to disk as each test ends and into the request as it's deflated, so memory doesn't grow with the suite. See [Code coverage](code-coverage.md#mix).

Evidence names more than `.ex` files. A template compiled into a module (a LiveView's `.html.heex`, `embed_templates`, `EEx.function_from_file`) has lines of its own, so a template change selects only the tests that rendered it, not every test of the suite as a file no evidence included did. A module's `@external_resource` files (a Gettext backend's `.po` files, a template, data read at compile time) are in every scope that ran any of the module's code, without lines, so changing one selects the tests that ran its module. A Gettext backend split by locale or domain (`split_module_by:`) compiles each `<locale>/LC_MESSAGES/<domain>.po` into a module of its own (`<Backend>.T_<locale>_<domain>`) that the backend only routes to, so a catalog is in the scopes that looked a message up in its locale and domain, not in every scope that called the backend. Gettext never compiles or reads a `.pot` template, so no evidence names one; the source change it was extracted from is in evidence itself. Both are in the run's `coverage` block too, the resources with no executable lines, since a snapshot keeps only the paths a run's report holds. See [Code coverage](code-coverage.md#mix).

### Scope, platform and build context

- **The `mix` block** holds `scheme` (`mix tuist.test --scheme`, an execution variant such as a database version), which scopes baselines as Xcode's scheme does, and `app`, the OTP application, for display. Both are stored in `build_context`.
- **No platform.** Mix runs record none, so baselines match runs that recorded none.

### Rule inputs on Mix

- **Tracked files.** Mix's `tracked_file_globs` in `GitHistory`: `mix.exs`, `mix.lock`, everything under `config/`, `test_helper.exs`, Ecto's migrations (`priv/repo/migrations/**`: the schema every test's database starts from, which no evidence shows), and the toolchain pins `.tool-versions`, `mise.toml` and `.mise.toml`, at any depth; then the project's `tracked_files`, resolved from its directory, and the `lib/**` and `priv/**` of every path dependency inside the repository, umbrella siblings included (`TestSelection.tracked_files/3`).
- **`affected_modules`** (`TestSelection.owner/4`): a test file lists the modules it defines, any other file none. Each test's evidence names its own test file without lines (ExUnit doesn't compile test files with counters), so an edited test file selects its tests through `test_file_changed`, as Datadog's and selective-elixir-exunit's per-test coverage does; a new test file's module is never skipped whole, so its tests run. A file no test executed at runtime, such as a module only used at compile time, a new module or a `.pot` file, selects nothing unless it's tracked (a template or an external resource is in evidence).
- **The diff and deepening** are the CLI's ([Rule inputs on Xcode](#rule-inputs-on-xcode)), with the same 5,000-file cap, the one deepen by 100 commits through the pull request ref and the base branch, and `TUIST_GIT_UNSHALLOW_ENABLED=false`. The run's Git history goes up before the baseline request (`GitHistory.publish/2`), when the run collects it (on CI or with coverage).
- **Timeouts.** The baseline request has 5 s, since the client's HTTP stack may start with it, and the runs request 30 s; each maps every failure to running everything, with a warning. A run without a project or credentials only logs it with `TUIST_DEBUG=1`, as the quarantine read does.

### Applying the selection on Mix

`SelectionFilter` leaves the skip list out by the identity the formatter reports, `{module, describe or "", name}`, or a whole module. The skip list stays a skip list: a test the server hasn't seen, such as one the change adds, runs because nothing names it.

- **Why not `mix test` filters.** ExUnit's filters each match one tag. `--exclude test:NAME`, which quarantine uses, also matches a same-named test in another module, and `--exclude location:path:line` matches the closest test before the line in every module of the file. Neither can name a test whose name is built at compile time, such as one generated in a `for`.
- **Why not `only_test_ids`.** It's a run list: Mix starts ExUnit's runner, which reads it, before it loads the test files, so a run list has to be known before the tests are, and tests it doesn't name are dropped without being reported. `--failed` also overwrites it.
- **How.** The runner calls `ExUnit.Filters.eval/4` for every test, with its module and name among the tags. `SelectionFilter.install/0` replaces that module for the VM (`ExUnitPatch`, as `Evidence` replaces `ExUnit.OnExitHandler`): ExUnit's own code is compiled from its debug info under another name, and the replacement calls it, then answers `{:excluded, "due to tuist_unselected filter"}` for a listed test ExUnit would have run. A test ExUnit excludes or skips keeps its answer, and one an include filter picks (`--only`, `file:line`, `--include`) runs, as with any exclusion. A whole module's tests are excluded, so its `setup_all` doesn't run.
- **When it can't be installed.** The task installs it before asking the server. An ExUnit whose `ExUnit.Filters` lacks `eval/4` or debug info gets no selection: the run warns and runs every test, without an impact run. Nothing falls back to filters.
- **Excluded, not skipped.** ExUnit reports the tests as excluded, the formatter doesn't record them, and they aren't in `skip_test_identifiers`: the impact run names them. Quarantine keeps its own filters beside them. Tests the project skips in code (`@tag :skip`) or its test helper excludes aren't selection either.
- **The run's coverage is partial** when the skip list holds anything, so its commit isn't a baseline; it still writes evidence for the tests it ran.
- **Retries** apply the same skip list: it's written to a file the retry process reads (`TUIST_EX_RETRY_SELECTION`), and the retry installs the filter too. ExUnit keeps a failure on record until the test passes, so `--failed` would otherwise rerun a test that failed in an earlier run and is skipped now.
- **Shards** apply the run's whole list from the shard read (see [Sharding](#sharding)), which only matches the tests of their files, and report `test_impact_run_id` from it.
- `test_impact_run_id` goes on every run of the invocation, a run with a reason included; an unsigned report strips it, as it strips shard references.

**Output.** `Tuist: coverage-based test selection: N of R tests selected, S skipped`, then the modules with nothing selected, or `Tuist: coverage-based test selection not applied:` with the reason and matched path.

### Tests

- `tuist_ex/test/tuist_ex/analytics/test_selection_test.exs`: the requests and the outcome against a stub server over a real repository (a selection with each changed file's `affected_modules`, a cached diff, a dirty checkout, a server-resolved selection, a server that can't diff the stored files, files that couldn't be stored, every reason the client sends and those the server returns, `not_enabled`, failed requests, an outcome the client doesn't know), and the test index.
- `evidence_test.exs`: attribution in a VM of its own (serial tests, overlapping `async: true` modules and the same modules one at a time, a `setup_all` and its `on_exit`, what ran before any test), the JSON written from disk with and without lines, and the positional counter diff.
- `coverage_test.exs` (`attach_evidence/5`): evidence past the inline threshold, or within it but too large for the report inflated, is uploaded as deflated NDJSON and the run names the key; otherwise, or against a server without evidence uploads, it stays inline; a failed upload is reported.
- `http_test.exs`: a body holding a JSON file is deflated and reads the file into it.
- `selection_filter_test.exs`: in a VM of its own, the filter leaves out exactly the listed tests and modules (a same-named test in another describe or another module of the file, a generated name, and a new test still run; a skipped module's `setup_all` doesn't), keeps ExUnit's reason for `@tag :skip` and other filters, lets an include filter win, and a module that doesn't look as expected isn't replaced.
- `tuist.test_test.exs`: the task applies the selection beside quarantine, reports the impact run, makes coverage partial, runs everything on a fallback, a failure, without `--cover` and with `--no-selective-testing`, and hands the skip list to retries.
- `git_test.exs`: the diff against the working tree, a revert dropping out, untracked files left out of the diff and the dirty check, deepening a shallow clone once.
- Server: `evidence_test.exs` reads uploaded evidence while the run is created (rows, test case states, status) and an unreadable or missing object as `failed`; the Mix cases in `runs_test.exs` (a selection from Mix evidence with an overlapped test selected as `no_evidence`, the `mix` block as `build_context`, scheme scoping, another build system's block ignored, a module-granular shard plan), the controller and the Test Selection page.

### Known limits on Mix

- **Compile-time dependencies.** A changed macro's expansion runs in its callers' lines, so a test that exercises it executes the caller's file, not the macro's. The macro's file selects every test only when no test executed it at runtime.
- **Recording runs modules one at a time**, so a suite that relies on `async: true` takes longer unless it's sharded. A selective run that skips most tests is short either way.
- **Collection costs a read of every counted module once per test** (about 8 ms per 2,000 modules), so only projects that select collect.
- **Large evidence is uploaded** to object storage with its lines (see [Code coverage](code-coverage.md#mix)). Only a server without evidence uploads gets it inline without lines past its body limit (carried coverage then has a gap for the tests a later run skips), or not at all past it even without lines.

## Gradle

What only the Tuist Gradle plugin and its evidence do. The plugin's code is `TuistTestSelection.kt`; sharding and reporting reach it from `TuistTestSharding.kt` and `TuistTestInsights.kt`.

### Configuration on Gradle

The strategy is set in `settings.gradle.kts`, next to the coverage option:

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage" // leave it unset to run every test
        trackedFiles.addAll(listOf("src/test/resources/**", "!**/*.md")) // optional
    }
}
```

- **Tracked files** (`trackedFiles`, empty by default) are globs relative to the root project's directory. The plugin sends them relative to the repository as `tracked_files`, keeping a leading `!`, and drops one that leaves the repository. See [Tracked files](#tracked-files).
- **It doesn't require coverage.** A build with coverage off selects from what other builds recorded, loading the listener's jar for the filter, and one with coverage scoped to the run (`coverage { scope = "run" }` or `TUIST_TEST_COVERAGE_SCOPE=run`; `test` is the default under the strategy) reports its coverage without evidence; both log that they record none ([Recording and selecting](#recording-and-selecting)). An unknown strategy fails configuration.
- **Turning it off** is `TUIST_TEST_SELECTIVE_TESTING=false` (`0` and `no` too), the CLI's variable: nothing is skipped, no request is made and no impact run is created, so the run can be a baseline, as on the default branch. The variable never turns selection on.
- **Every build that runs a `Test` task selects.** `./gradlew test`, `check`, `build` and `:core:test` all do; a build without test tasks makes no request. Stress-test repetitions don't select.
- **It needs every project configured**, since it reads every project's test source sets: with Isolated Projects or configuration on demand it logs that it's off and every test runs.

**Output.** `Tuist: Coverage-based test selection: N of R tests selected, M skipped.`, then the projects with nothing selected, whose test tasks are skipped; or `Tuist: Coverage-based test selection not applied:` with the reason and matched path. A failed request warns that selection is unavailable and runs every test; selection never fails the build.

### Scope on Gradle

- **The build context is the `gradle` block**: `scheme`, the root project's name. Gradle coverage runs record the same name in `coverage_reports.scheme`, so a baseline is a commit whose full runs ran that build whole; a run that ran some projects' test tasks, or that selection narrowed, is `partial` (see [Code coverage](code-coverage.md#gradle)).
- **The modules are the build's test tasks' projects**, named as test insights names them (`:core`, or the root project's name), so they match the evidence's modules. Gradle has no module hashing, so every module is left to decide and none is sent as `skipped`.
- **No platform.** Gradle coverage runs record an empty platform and the requests send none, so a request matches only runs without one: every Gradle run.

### Rule inputs on Gradle

- **Test-scoped evidence.** JUnit Platform tests (JUnit 5, or JUnit 4 through Vintage) record `test` and `suite` evidence through the plugin's listener and JaCoCo; tests that overlapped another under JUnit's parallel execution have none, so `no_evidence` selects them. With Gradle 9.7 or later, a test's evidence also holds what its Gradle TestKit builds ran, so a change to a Gradle plugin's sources selects the TestKit tests that ran it; before 9.7, or with `coverage { testKit = false }`, a project lists those sources in `trackedFiles`. See [Code coverage](code-coverage.md#gradle).
- **Tracked files.** Gradle's `tracked_file_globs` in `GitHistory`: build scripts, `buildSrc` and `build-logic`, version catalogs, `gradle.properties`, dependency locks, the wrapper's properties and the JDK pins, at any depth. The project adds its own in `trackedFiles`.
- **`affected_modules`.** The test modules in scope whose unit test source directories hold the changed file, as the CLI names a test file's owning targets: the Java source sets named after the project's test tasks (`src/test/java`, a JVM test suite's), and AGP's and Kotlin's unit test sets. Any other file, production code and build scripts included, has an empty list: its tests are selected by their evidence, or by a tracked pattern. The server reads it only for added files, so a project that gains a test file is never skipped whole.
- **The diff** is the CLI's, ported: the checked-out commit and its parents, a shallow clone deepened once by 100 commits through named refs within `deepen_budget_seconds`, `ancestor_shas` after `history_unknown`, the files changed since the baseline including the working tree's, at most 5,000. Like the CLI's, it counts only files Git tracks: untracked files are neither changed files nor make the checkout dirty (`git status --porcelain --untracked-files=no`, the coverage run's dirty check), so the server's cached diff is reused when a job only wrote build outputs, and a new test file that isn't committed selects nothing. Each file the working tree changed is sent with `dirty: true`.
- **The history is published once per build**, as the CLI does: selection publishes it before its baseline request, and the run's report reuses that collection and upload instead of publishing again. The two run in the same daemon, so selection hands its publisher over in memory (`GitHistoryHandoff`), named by an id in `.gradle/tuist/test-selection.json` that's new on every invocation; a report that finds no matching publisher, or one collected for another commit, publishes itself.

### Applying the selection on Gradle

`TestSelectionSkips` turns the skip list into each test task's configuration:

| Entry | Becomes |
| --- | --- |
| `{module}` | An `onlyIf` that skips the project's test tasks, which then show as `SKIPPED` |
| `{module, suite, name}` | Left out exactly, by class and name, by `TuistSelectionFilter`, a JUnit Platform `PostDiscoveryFilter` in the coverage listener's jar, which coverage already loads into the test JVM; the task's skipped tests are an input (`SelectionFilterArguments`) |
| `{module, suite}` | Nothing: only the catch-all shard's list has it, for suites its `skip` already excludes |

- **Filters are configured before execution**, so they're part of the test task's build cache key and an unfiltered run's results are never restored for a selected one, or the other way around. An unsharded build decides in a settings `ValueSource` obtained once the task graph is ready; Gradle obtains it again on every build that could reuse the configuration cache, so an unchanged selection reuses it and a changed one configures the build again. The decision is made once per invocation however often Gradle obtains it (`TestSelectionDecision`, cleared by a `FlowScope.always` action), so one invocation records one impact run.
- **The impact run isn't part of the configuration.** It's new on every invocation, so the plugin writes it and the skipped identifiers to `.gradle/tuist/test-selection.json` when it decides, and the run's report reads them: `test_impact_run_id`, and the skipped tests and projects as `skip_test_identifiers`, with coverage `partial`. A test task restored from the build cache or up to date ran no test, so the report also names its project as skipped (see [restored test tasks](code-coverage.md#gradle)) and carries the current invocation's impact run. A build whose selection left no test to run still reports, as the CLI and Mix do: a completed run with no tests, its impact run and skip identifiers, partial; only a build that reached a test task does, since the record outlives the build.
- **A skipped test is left out exactly**, not by a Gradle method pattern, which would also exclude a selected test of the same method name, such as a parameterized overload. **A name that isn't a plain method's isn't filtered**: a parameterized invocation (`adds(int)[1]`) or a display name is made while its test runs, after discovery. Those tests run, which keeps the invariant. JUnit Platform 1.7 and later load the filter; on older ones skipped tests run.
- **A task whose tests selection filtered doesn't fail for having none left**, so a run its caller narrowed (`--tests`) to skipped tests passes with nothing to run.
- **Quarantine is unchanged**: its skipped tests are still excluded by their own filters, and don't make the run partial.

**Sharding.** `tuistPrepareTestShards` decides once, sends `test_impact_run_id` with the plan whatever the outcome, as the CLI does, and plans the selected suites when the outcome is `selected`; a fallback plans as without a selection. Each shard reads `skipped_tests` and `test_impact_run_id` with its shard (`getShard`) in the shard `ValueSource`, applies the skips like an unsharded build, at configuration time, and names the impact run in its report; it makes no selection request.

### Tests on Gradle

`TuistTestSelectionFunctionalTest` runs real Gradle builds with the configuration cache in a real Git checkout against a mock server: a run with selection off (a baseline, no requests), a selected run (which tests and tasks ran, the requests' `gradle` block, modules and changed files, the report's impact run and skip identifiers), a fallback, a project that isn't enabled, an unreachable server, coverage off, quarantine with selection, test tasks up to date and from the build cache with configuration-cache reuse and one impact run per invocation, a shard's skipped tests and the impact run its shard read names, a skipped test beside a selected parameterized overload of its method, a `--tests` run narrowed to skipped tests, a run whose selection skipped every test (reported once, not by a later build without tests), tracked files sent repository-relative, untracked files left out of the dirty check and the diff. `TuistTestSelectionTest` covers the skip list, `affected_modules`, tracked-file paths and the diff against a real repository. No automated test runs the plugin against a real server; it was checked by hand with a dev server on an open-source build over a sequence of commits.

## Cargo

What only the Cargo client (`tuist cargo`, `cli/Sources/TuistCargoCommand`) and its evidence do. The client is `CargoTestImpact`, a port of `TestImpactSelector` that shares its server services and `GitController+TestImpact.swift`'s diff.

### Configuration

```toml
# tuist.toml, or under [workspace.metadata.tuist] in Cargo.toml
[test_insights.coverage]
upload = true

[selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**"]
```

- **`tuist cargo test` and `tuist cargo nextest run` select, with or without coverage.** Only a run with coverage scoped to tests (`[test_insights.coverage] scope = "test"`, `TUIST_TEST_COVERAGE_SCOPE=test`) records evidence, the default under the strategy; the run scope (`scope = "run"`, `TUIST_TEST_COVERAGE_SCOPE=run`) skips the recording runner, so the run collects its coverage alone ([Recording and selecting](#recording-and-selecting)). Nextest runs each test in its own process. Plain `cargo test` runs its libtest binaries through Tuist's test runner, Cargo's target runner, which lists each binary and runs each test as `<binary> --exact <name>`, so every test of both records `test` evidence. Doctests run in rustdoc's processes, record none and are never in scope. A plain run that can't use the runner (a caller's target runner, harness options it doesn't replicate, uncaptured output) asks nothing and runs every test. Plain runs report the scheme `cargo test` and nextest runs theirs, scopes of their own, so neither becomes the other's baseline.
- **Turning it off** is `TUIST_TEST_SELECTIVE_TESTING=0`, the variable behind `tuist test --no-selective-testing`, since `tuist cargo` forwards its arguments to Cargo unchanged. Nothing is skipped and no impact run is created; the run still records evidence.

### No hashing step

As on Mix, coverage decides every test: the unit is the nextest binary ID (`<package>` for a library's unit tests, `<package>::<target>` otherwise), as runs report it; the runs request lists every binary nextest enumerates with `skipped: false`; and a run with a reason runs everything.

### Scope, platform and build context

- **The scope** is the run's scheme: `cargo test` (or `cargo test · <TUIST_SCHEME>`) for plain runs, the nextest scheme (`TUIST_SCHEME`, `nextest` by default) for nextest runs, sent as the generic `scope` in both requests and stored as `build_context`'s `scheme`. There's no `cargo` block.
- **The platform** is the target triple every coverage upload records, so a baseline is a run on the same target.

### Rule inputs on Cargo

- **Tracked files.** Cargo's `tracked_file_globs` in `GitHistory` (manifests, `Cargo.lock`, `build.rs`, Cargo and nextest configuration, toolchain pins), then the project's `tracked_files`, resolved from the workspace root.
- **`affected_modules`** (client diffs only): every binary of the workspace package whose directory holds the changed file, since any file of a package can add tests to its library, binaries or integration tests. The server reads it only for added files, so a binary that gained a file is never skipped whole. A server-diff run names every skipped test instead (`Runs.whole_modules?/1`), so its shard plans hold every binary.
- **The baseline and the diff** are the server's, as on Xcode and Mix ([Server-resolved baselines](#server-resolved-baselines-mix)): before selecting, the client syncs the history with the checked-out commit's files (`GitHistoryService.sync`, then `storeCommitFiles` when that didn't store them) and sends `resolve_baseline` with a dirty checkout's `uncommitted_files`, or `fallback_reason` when the files aren't stored. A shard plan's build does the same before it plans, so its shards and the report never send them again. Only against a server whose files endpoints answer 404 does it ask for the baseline and send its own diff, with the CLI's deepening and timeouts ([Rule inputs on Xcode](#rule-inputs-on-xcode)) and each changed file's `affected_modules`.
- **Evidence** past the server's inline threshold, or past what the report's 50 MB body leaves once the coverage is in, goes up first as DEFLATE-compressed NDJSON through `evidence_upload_url`, and the run names its `storage_key`; a server without that field, or a failed upload, keeps it inline.

### Applying the selection on Cargo

Under plain `cargo test` the skip list goes into the runner's plan file (`TUIST_CARGO_TEST_PLAN`, in the session directory), never Cargo's command line, which a long list would outgrow: a whole binary, a suite (and its sub-suites) or a test, matched after libtest's own filters, and reported as filtered out. Under nextest it becomes a filterset: `binary_id(=<module>)` for a whole binary, `test(=<suite>::<name>)` for a test (a test's suite and name split its Rust path at its last `::`), and `test(/^<suite>::/)` for a suite. `not (…)` of it is intersected with the run's own `-E` filtersets, which nextest unites when repeated, and `--no-tests pass` is added so a selection of nothing passes. A test the server hasn't seen runs because nothing names it.

- **The run's coverage is partial** when the skip list holds anything, so the fold writes an overlay rather than a checkpoint.
- **Shards.** `tuist cargo test --no-run --shard-*` and `tuist cargo test-build` decide once and plans only the binaries with something selected (all of them when nothing is), with `test_impact_run_id`; each shard applies the run's whole list from the shard read to its binaries and reports the run.
- `test_impact_run_id` goes on every test upload of the invocation, a run with a reason included.
- **A selection that leaves nothing to run** (only `#[ignore]` tests selected, or none) starts no instrumented test process: the crate's doctests still run, since selection doesn't filter them, but rustdoc isn't instrumented, so no profile is written and no warning about missing instrumentation is shown. The run sends an empty `partial` `coverage` block, so the server folds its commit with every skipped test carried (see [The outcome on the client](#the-outcome-on-the-client)).

**Output**, on standard error: `Tuist: coverage-based test selection: N of R tests selected, S skipped`, then the binaries with nothing selected. A fallback is a warning when the command completes, as `tuist test` reports it: `Coverage-based test selection not applied:` with the reason and matched path, and up to five of the checkout's uncommitted files (`and N more`) when they aren't only the matched path.

### Tests

- `CargoTestImpactTests`: the filterset (whole binaries, tests with and without a suite, suites, other shards' binaries), its intersection with the run's filtersets, `affected_modules` across nested packages, tracked files resolved to the repository, the dirty files a fallback names, and evidence uploaded past the threshold or the body budget.
- Server: the Cargo cases in `runs_test.exs` (a selection from nextest evidence scoped by scheme and target, plain `cargo test`'s scheme and another target finding no baseline, a `Cargo.lock` fallback, a module-granular shard plan).
