---
{
  "title": "Generated Xcode project",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Run only the Xcode and generated-project tests affected by your latest changes with Tuist Selective Testing, so continuous integration lands feedback in seconds."
}
---
# Generated Xcode project {#generated-xcode-project}

As a project grows, running every test on every push stops scaling. Tuist's selective testing runs only the tests whose targets changed since the last successful test run, based on Tuist's <.localized_link href="/guides/features/projects/hashing">hashing algorithm</.localized_link>.

To run tests selectively with your <.localized_link href="/guides/features/projects">generated project</.localized_link>, use the `tuist test` command. The command <.localized_link href="/guides/features/projects/hashing">hashes</.localized_link> your project the same way it does for the <.localized_link href="/guides/features/cache/module-cache">module cache</.localized_link>, and on success, it persists the hashes to determine what has changed in future runs. In future runs, `tuist test` transparently uses the hashes to filter down the tests and run only the ones that have changed since the last successful test run.

`tuist test` integrates directly with the <.localized_link href="/guides/features/cache/module-cache">module cache</.localized_link> to use as many binaries from your local or remote storage to improve the build time when running your test suite. The combination of selective testing with module caching can dramatically reduce the time it takes to run tests on your CI.

If your test runs only target simulators, pass `--destination simulator` so `tuist test` uses and downloads only the simulator slices of cached binaries. See <.localized_link href="/guides/features/cache/module-cache#destination-selection">destination selection</.localized_link>. Selective-testing hashes are the same for every `--destination` value.

## Separate build and test jobs {#separate-build-and-test-jobs}

Selective testing supports separate build and test jobs. Run `tuist test --build-only` in the build job so Tuist can persist a `selective-testing-graph.json` file alongside the products the build emits. That graph carries the hashes selective testing needs, so the test job doesn't have to regenerate the project or resolve Swift Package dependencies to figure out which targets to run.

Tuist writes the graph in two places during `--build-only`:

- Inside the `.xctestproducts` bundle when you pass `-testProductsPath`.
- Next to every `.xctestrun` file under the derived data's `Build/Products/` directory.

Cache either output alongside the built products and hand the same path to `--without-building` in the test job. Both forms work:

```sh
# Build job — writes an .xctestproducts bundle with the graph inside it.
tuist test MyScheme \
  --build-only \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'

# Test job — restores the same bundle.
tuist test MyScheme \
  --without-building \
  -- \
  -testProductsPath artifacts/MyScheme.xctestproducts \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER'
```

```sh
# Build job — writes the graph as a sibling of each xctestrun in derived data.
tuist test MyScheme \
  --build-only \
  -- \
  -derivedDataPath artifacts/derived-data

# Test job — points --without-building at any of those xctestrun files.
tuist test MyScheme \
  --without-building \
  -- \
  -derivedDataPath artifacts/derived-data \
  -destination 'platform=iOS Simulator,id=SIMULATOR_IDENTIFIER' \
  -xctestrun artifacts/derived-data/Build/Products/MyScheme_iphonesimulator.xctestrun
```

When Tuist can't find that graph next to the input (for example, when the build job used plain `xcodebuild build-for-testing` instead of `tuist test --build-only`), it falls back to regenerating the project so it can still compute the affected targets. That fallback needs Swift Package dependencies to be resolved on the test job, so run `tuist install` first or cache `Tuist/.build` between jobs.

The graph reflects the source tree as it was at build time. Run the test job against the same commit as the build job — if the source drifts between the two, the hashes no longer match the source and selective testing can skip tests that would actually fail against the newer source.

### Which flag should I use? {#which-flag-should-i-use}

`.xctestrun` and `.xctestproducts` are two different Xcode output formats, and they trade off portability against pipeline convenience:

- **`-testProductsPath` (`.xctestproducts`) — recommended for new pipelines.** It's a self-contained directory: the built `.xctest` binaries and their `.xctestrun` files live inside it with paths made relative to the bundle root, so it stays valid wherever it ends up.
- **`-xctestrun` (raw `.xctestrun`) — use it if you already have a pipeline built around derived data.** `xcodebuild build-for-testing` writes an `.xctestrun` at the top of `<derivedData>/Build/Products/` by default and points it at test bundles that live elsewhere in that tree. Reusing it in another job means keeping the paths in `Build/Products/` intact.

If you're starting fresh, prefer `-testProductsPath`. If you're wiring Tuist into an existing pipeline that already caches derived data, `-xctestrun` gets the same fast path as long as the build job runs through `tuist test --build-only`.

Either input mode is mutually exclusive with `-workspace`/`-project`/`-scheme`, so Tuist skips those flags when the passthrough arguments include `-xctestrun` or `-testProductsPath`, and forwards the selected targets through `-only-testing`.

> [!WARNING]
> **Module vs file-level granularity**
>
> Due to the impossibility of detecting the in-code dependencies between tests and sources, the maximum granularity of the default selective testing is at the target level. The [coverage strategy](#coverage-based-test-selection) narrows it down to single tests. Therefore, we recommend keeping your targets small and focused to maximize the benefits of selective testing.


## Coverage-based test selection {#coverage-based-test-selection}

By default, selective testing skips whole test targets whose hash already passed. The `.coverage()` strategy goes further: in the test targets left, it also skips the tests whose code coverage on an earlier run includes none of the files your change touched. It works with XCTest and XCUITest tests, and with [Swift Testing](#swift-testing) tests in suites set up for it. Enable it in `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

A local `tuist test` runs every test in scope, as with the default strategy. To select locally too, pass `local: true`:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(local: true))
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) turns local selection on or off for one run, whatever the manifest says.

The strategy requires:

- **Coverage uploads on your CI runs.** Tuist selects tests by the per-test coverage the runs of every test uploaded. Every run selects, including runs that don't upload coverage: see [Recording what each test executed](#recording-what-each-test-executed).
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 or later** [linked by your test targets](#linking-testcoverageattribution). It records which files each test executes and skips the tests Tuist didn't select. A target without it is only ever skipped whole, as with the default.
- **macOS or a simulator.** Tuist records what each test executed on macOS and on the iOS, tvOS, watchOS and visionOS simulators, not on devices. The tvOS, watchOS and visionOS simulators need the Tuist CLI 4.221.0-rc.4 or later.
- **Full test runs, often enough.** A run of every test becomes a baseline and records what each test executed. A selective run compares against a recent one in its commit's history on the same platform, and applies no coverage without one. With the Tuist CLI 4.221.0-rc.1 or later, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide which CI runs those are: by default, every run on your default branch. A full run the rules decide also runs the targets whose hash already passed, as `--no-selective-testing` does. With an earlier version, run them yourself as [Recording what each test executed](#recording-what-each-test-executed) describes.

With the strategy on, `tuist test` skips the targets whose hash already passed, then asks Tuist which tests of the remaining targets your change can affect. Targets with no affected test aren't built. New tests, tests that failed last time, tests in a changed test file, and tests without recorded coverage always run.

Sometimes coverage isn't applied, and the output says why: every test of the targets whose hash didn't pass runs, as with the default selective testing. That happens without a recent baseline on the same platform, when the change touches more than 5,000 files, or when a file that can affect any test changed, such as `Package.resolved`, `Project.swift`, or an `.xcconfig`. To run every test, pass `--no-selective-testing`.

### Branch rules on CI {#branch-rules-on-ci}

On CI, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide whether each run selects or runs every test, and whether it records what each test executed, so the same `tuist test` works on every branch. By default, runs on your default branch run every test and record what each executed when that evidence needs refreshing, and every other branch selects. Change the rules in **Project settings → Test selection** on the dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Branch rules</.localized_link> has examples for a team that pushes straight to the default branch, release branches and merge queues.

The rules need the Tuist CLI 4.221.0-rc.1 or later. With an earlier version, every run on CI selects, so run every test yourself as [Running every test yourself](#recording-what-each-test-executed) describes.

### Tracked files {#tracked-files}

A changed file that no test's coverage includes, such as a README, selects no test. Some files can still affect tests without showing up in their coverage: a fixture a test reads, a resource loaded at runtime, or a generated file. List them as tracked files, glob patterns relative to the directory of `Tuist.swift`, and a change to any of them runs every test of the targets whose hash didn't pass:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
    "!**/project.pbxproj",
]))
```

Your patterns add to Tuist's defaults: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` and `.xcode-version`. A pattern starting with `!` excludes the files it matches, Tuist's defaults included.

> [!NOTE]
> **Defaults match anywhere, your patterns match in your project**
>
> - **Tuist's defaults** match at any depth of the repository, so `Package.resolved` is tracked in your project, in any directory above it and in every other project in the repository. The exception is `.xcode-version`, which is tracked only at the repository's root.
> - **Your patterns**, exclusions included, are relative to the directory of `Tuist.swift`. With `Tuist.swift` in `ios/`, `Tests/Fixtures/**` tracks `ios/Tests/Fixtures/**`, and `!**/project.pbxproj` stops tracking the `project.pbxproj` files under `ios/` only.

The Config tab of a run's Selective Testing tab lists every pattern the run used, Tuist's defaults included, and marks the one a changed file matched.

> [!NOTE]
> **Test coverage**
>
> Coverage tools that read a single run's report, Xcode's included, assume the whole test suite ran, so a selective run's report leaves out the tests it skipped. Tuist's <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">code coverage</.localized_link> carries the coverage of skipped test targets forward from an earlier run instead, using the <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#target-level-coverage">target-level coverage</.localized_link> it records on every run.

### Monorepos {#monorepos}

The default tracked files match at any depth, so in a repository that holds other projects, a change to another project's `Package.resolved` or `.xcconfig` runs every one of your tests. Name the files that belong to your project with <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">coverage paths</.localized_link>:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .tuist()
)
```

Tuist applies them in two steps:

1. **Paths first.** The changed files outside your paths are dropped: they select no test and never run every test.
2. **Tracked files on what's left.** Tracked-file patterns, Tuist's defaults included, are matched against the changed files that remain.

`paths` doesn't turn any default off; it decides which files the defaults see. For a project in `ios/` with `paths: ["**"]`, a change to `backend/Package.resolved` is dropped in the first step, while a change to `ios/Package.resolved` still matches the default and runs every test. To stop tracking one of your own files, add a `!` pattern to [`trackedFiles`](#tracked-files).

The local Swift packages your project builds from inside the repository are added to your paths for you. A test that runs code outside your paths isn't selected when that code changes, so list the shared code your tests run. Without `paths`, the whole repository counts.

### Linking TestCoverageAttribution {#linking-testcoverageattribution}

Add the package to `Tuist/Package.swift`, pinned to its minor version, since a 0.x minor release can change what it records:

```swift
import PackageDescription

let package = Package(
    name: "MyApp",
    dependencies: [
        .package(
            url: "https://github.com/tuist/TestCoverageAttribution",
            .upToNextMinor(from: "0.6.0")
        ),
    ]
)
```

Then add it to your test targets, and never to an app target:

```swift
.target(
    name: "CheckoutTests",
    destinations: .iOS,
    product: .unitTests,
    bundleId: "dev.tuist.CheckoutTests",
    sources: ["CheckoutTests/**"],
    dependencies: [
        .target(name: "Checkout"),
        .external(name: "TestCoverageAttribution"),
    ]
)
```

Tuist links packages as static frameworks by default. An XCTest-only target references nothing in the package, so the linker drops it, and with it the recording and the skipping. Either add `-ObjC` to the test target's `OTHER_LDFLAGS`, or link the package dynamically in `Tuist/Package.swift`:

```swift
#if TUIST
    import ProjectDescription

    let packageSettings = PackageSettings(
        productTypes: ["TestCoverageAttribution": .framework]
    )
#endif
```

### Swift Testing {#swift-testing}

Swift Testing has no observation API a library can join, so its tests need TestCoverageAttribution's `.coverageAttribution` trait on their suite. The trait applies to the suites nested in the one that has it. Tests in suites without it record no per-test coverage, so they run whenever their target runs.

```swift
import TestCoverageAttribution
import Testing

@Suite(.coverageAttribution)
struct DiscountTests {
    @Test func appliesDiscount() { … }
}
```

- **Tests must not overlap.** Swift Testing runs a process's tests in parallel by default, and coverage counters can't tell tests that run at the same time apart, so those tests record no coverage of their own and always run. `.serialized` only orders a suite's own tests, so it's enough only when the target has a single suite. XCTest needs nothing: parallel testing runs each test clone in its own process.
- **Turn parallelization off per test target.** Xcode applies the setting to each test target, so you can turn it off only for the targets you want selected test by test, and the scheme's other targets keep running in parallel. No separate scheme is needed. Set it on the testable target, `.testableTarget(target: "CheckoutTests", parallelization: .disabled)`, which also runs that target's XCTest tests without clones. Schemes Tuist generates take it from the project's `testingOptions`, off unless they include `.parallelizable` or `.swiftTestingOnlyParallelizable`. Passing `-parallel-testing-enabled YES` or `NO` to `tuist test` overrides every target's setting for that run.
- **Skipping needs Swift 6.3 (Xcode 26.4) or later.** The trait cancels the tests Tuist didn't select and reports them as skipped. With earlier versions, the tests still record coverage, but the ones Tuist didn't select run anyway.

### Tests that always run {#tests-that-always-run}

Coverage only sees the code a test executes. A test whose real inputs are fixtures, resources, the network, or the environment can break without any covered code changing. Mark it unskippable and it runs even when Tuist doesn't select it:

```swift
// Swift Testing: on a test or a suite.
// `.skippable` opts a nested test or suite back in.
@Suite(.coverageAttribution, .unskippable)
struct FixtureTests {
    @Test func parsesTheFixtures() { … }
}

// XCTest: list the class's tests, or set `isUnskippable` for all of them.
final class NetworkTests: XCTestCase {
    @objc static let unskippableTests = ["testParsesTheFixtures"]
}
```

It only applies in test targets that run. A target whose hash already passed, or none of whose tests Tuist selected, is skipped whole and never starts, so its unskippable tests don't run either.

See the [TestCoverageAttribution README](https://github.com/tuist/TestCoverageAttribution#unskippable-tests) for every option.

### Inspecting a selection {#inspecting-a-selection}

The test run's Selective Testing tab shows what coverage selected and why. The same data is available from the CLI, with `--json` for scripting, and to agents through the <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link>:

```sh
tuist test list --selective-testing coverage           # the runs coverage-based selection decided
tuist test show <test-run-id>                          # a run's strategy, baseline and test counts
tuist test selective-testing list <test-run-id>        # each test selected or skipped, with its reason and the file that matched
tuist test selective-testing changed-files <test-run-id>  # the files that changed since the baseline
tuist test case run show <test-case-run-id>            # why a test ran
```

When coverage isn't applied, the tests still count as a coverage-based selection: their reason says why coverage couldn't decide, such as `tracked_file_changed`.

### Recording what each test executed {#recording-what-each-test-executed}

> [!WARNING]
> **These settings override the branch rules**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` and a `scope` in `Tuist.swift` win over what your project's branch rules decide. Use them with a Tuist CLI earlier than 4.221.0-rc.1, which ignores the rules, or to make one job behave differently on purpose.

Tuist selects by which files each test executed, which only runs that upload coverage scoped to tests record. Without a scope of your own, the branch rules choose it. With an earlier CLI, coverage is scoped to tests by default when the coverage strategy is set, even on runs that turn selection off. Scope it to the run to upload the run's coverage alone:

```swift
coverage: .coverage(upload: true, scope: .run)
```

Recording needs TestCoverageAttribution in your test processes and, for Swift Testing, tests that [don't overlap](#swift-testing). A run scoped to the run needs neither, so you can keep Swift Testing's parallelism on it. `TUIST_TEST_COVERAGE` (`1`/`0`) turns coverage upload on or off and `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) sets its scope for one run, whatever `Tuist.swift` says, so your CI can record on the default branch only:

| What the run does | Command |
| --- | --- |
| Runs every test and records what each executed (default branch) | `TUIST_TEST_COVERAGE_SCOPE=test tuist test --no-selective-testing` |
| Runs every test and uploads coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist test --no-selective-testing` |
| Selects, uploads coverage and records what each test executed | `TUIST_TEST_COVERAGE_SCOPE=test tuist test` |
| Selects and uploads coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist test` |
| Selects, without coverage | `TUIST_TEST_COVERAGE=0 tuist test` |

The commands assume `upload: true` in `Tuist.swift`. `TUIST_COVERAGE_UPLOAD` still works and wins over `TUIST_TEST_COVERAGE`, and `TUIST_TEST_SELECTIVE_TESTING=0` turns selection off like `--no-selective-testing`.

A run that selects without recording says so in its output. It doesn't refresh what Tuist selects by: a test it passes is decided again from the same records next time, and a test added since the last recording run always runs. A run without coverage also leaves no trace for later selections when a test fails. Keep recording runs on your default branch: they refresh the records and catch what a selection missed.

## Pull/merge request comments {#pullmerge-request-comments}

> [!WARNING]
> **Git forge integration required**
>
> To get automatic pull/merge request comments, integrate your <.localized_link href="/guides/server/accounts-and-projects">Tuist project</.localized_link> with a Git forge: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, or <.localized_link href="/guides/integrations/gitforge/entire">Entire</.localized_link>.


Once your Tuist project is connected with your Git platform such as [GitHub](https://github.com), and you start using `tuist test` as part of your CI workflow, Tuist will post a comment directly in your pull/merge requests, including which tests were run and which skipped:
![GitHub app comment with a Tuist Preview link](/images/guides/features/selective-testing/github-app-comment.png)


## Investigating misses on the dashboard {#investigating-misses-on-the-dashboard}

When a previously cached test target shows up as a miss, the **Selective Testing** tab on a test run page lets you drill into the inputs that produced the hash. Expanding a row reveals the per-component subhashes — sources, dependencies, environment variables, project and target settings, Info.plist, entitlements, headers, and so on — so you can pinpoint the input that drifted between runs.

Use the **Copy as JSON** button at the top of the Selective Testing card to export every selective testing target with its hash and subhashes. Comparing the JSON between two runs is the fastest way to confirm which input changed when the test target's hash drifted.
