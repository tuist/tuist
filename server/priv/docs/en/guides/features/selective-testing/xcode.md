---
{
  "title": "Xcode",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the tests a change can't affect in Xcode projects Tuist doesn't generate, with the coverage each test recorded under tuist xcodebuild test."
}
---
# Selective testing for Xcode {#selective-testing-for-xcode}

In an Xcode project Tuist doesn't generate, `tuist xcodebuild test` records which files each test executed on earlier runs and, on later runs, skips the tests whose code your change didn't touch. It works with XCTest and XCUITest tests.

> [!TIP]
> If you generate your project with Tuist, follow the <.localized_link href="/guides/features/selective-testing/generated-xcode-project">generated project guide</.localized_link> instead: it also skips whole test targets whose hash already passed, before anything is built.

## Requirements {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">Code coverage</.localized_link> uploaded on your CI runs. The runs that run every test record which files each test executed.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.6.0 or later** linked by your test targets. In Xcode, add the package and add `TestCoverageAttribution` to each test target's *Link Binary With Libraries* phase. Never link it to an app target. A target without it always runs.
- **macOS or a simulator.** Tuist records what each test executed on macOS and on the iOS, tvOS, watchOS and visionOS simulators, not on devices. The tvOS, watchOS and visionOS simulators need the Tuist CLI 4.222.0-rc.1 or later.
- **Full test runs, often enough.** A run of every test becomes a baseline, and a selective run compares against a recent one in its commit's history, on the same scheme and platform. With the Tuist CLI 4.221.0-rc.1 or later, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide which CI runs those are: by default, every run on your default branch. With an earlier version, run them yourself with `--no-selective-testing`, as below.

## Setup {#setup}

Set the coverage strategy in `Tuist.swift`, next to the coverage upload:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Then run your tests through `tuist xcodebuild` with a scheme, with the same command on every branch:

```sh
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

A local run runs every test unless you pass `.coverage(local: true)` or set `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`.

Tuist selects among the test targets of the scheme's test plan (`-testPlan`, else the default one) or, without test plans, its test action, narrowed by your `-only-testing` and `-skip-testing`. Test targets with no selected test are skipped with `-skip-testing`, so xcodebuild still builds them; single tests are skipped by TestCoverageAttribution in the test process. The output says how many tests were selected, or why every test runs. When every test is skipped, xcodebuild doesn't run and Tuist reports an empty, passed run.

### Branch rules on CI {#branch-rules-on-ci}

On CI, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide whether each run selects or runs every test, and whether it records what each test executed, so the same `tuist xcodebuild test` works on every branch. By default, runs on your default branch run every test and record what each executed when that evidence needs refreshing, and every other branch selects. Change the rules in **Project settings → Test selection** on the dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Branch rules</.localized_link> has examples for a team that pushes straight to the default branch, release branches and merge queues.

The rules need the Tuist CLI 4.221.0-rc.1 or later. With an earlier version, every run on CI selects, so run every test yourself as [Running every test yourself](#running-every-test-yourself) describes.

### Tracked files {#tracked-files}

A changed file that no test's coverage includes, such as a README, selects no test. Some files can still affect tests without showing up in their coverage: a fixture a test reads, a resource loaded at runtime, or a generated file. List them as tracked files, glob patterns relative to the directory of `Tuist.swift`, and a change to any of them runs every test:

```swift
selectiveTesting: .selectiveTesting(strategy: .coverage(trackedFiles: [
    "Tests/Fixtures/**",
]))
```

Your patterns add to Tuist's defaults: `Package.resolved`, `Package.swift`, `Project.swift`, `Workspace.swift`, `Tuist.swift`, `Tuist/**`, `*.xcconfig`, `*.xctestplan`, `project.pbxproj`, `Podfile.lock`, `Cartfile.resolved` and `.xcode-version`. A pattern starting with `!` excludes the files it matches, Tuist's defaults included.

> [!NOTE]
> **`project.pbxproj` is a tracked file**
>
> A change to it runs every test, because build settings live there. In a project with file references it changes whenever a file is added, removed or renamed. Projects with synchronized folders, the layout Xcode 16 and later create, change it far less often.

> [!NOTE]
> **Defaults match anywhere, your patterns match in your project**
>
> - **Tuist's defaults** match at any depth of the repository, so `Package.resolved` is tracked in your project, in any directory above it and in every other project in the repository. The exception is `.xcode-version`, which is tracked only at the repository's root.
> - **Your patterns**, exclusions included, are relative to the directory of `Tuist.swift`. With `Tuist.swift` in `ios/`, `Tests/Fixtures/**` tracks `ios/Tests/Fixtures/**`, and `!**/project.pbxproj` stops tracking the `project.pbxproj` files under `ios/` only.

The Config tab of a run's Selective Testing tab lists every pattern the run used, Tuist's defaults included, and marks the one a changed file matched.

### Monorepos {#monorepos}

The default tracked files match at any depth, so in a repository that holds other projects, a change to another project's `Package.resolved` or `.xcconfig` runs every one of your tests. Name the files that belong to your project with <.localized_link href="/guides/features/test-code-coverage/xcode#coverage-paths">coverage paths</.localized_link>:

```swift
let tuist = Tuist(
    fullHandle: "{account-handle}/{project-handle}",
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**"]),
        selectiveTesting: .selectiveTesting(strategy: .coverage())
    ),
    project: .xcode()
)
```

Tuist applies them in two steps:

1. **Paths first.** The changed files outside your paths are dropped: they select no test and never run every test.
2. **Tracked files on what's left.** Tracked-file patterns, Tuist's defaults included, are matched against the changed files that remain.

`paths` doesn't turn any default off; it decides which files the defaults see. For a project in `ios/` with `paths: ["**"]`, a change to `backend/Package.resolved` is dropped in the first step, while a change to `ios/Package.resolved` still matches the default and runs every test. To stop tracking one of your own files, add a `!` pattern to [`trackedFiles`](#tracked-files).

The local Swift packages your project references from inside the repository are added to your paths for you. A test that runs code outside your paths isn't selected when that code changes, so list the shared code your tests run. Without `paths`, the whole repository counts.

### Running every test yourself {#running-every-test-yourself}

With a Tuist CLI earlier than 4.221.0-rc.1, every run on CI selects, so run every test yourself where the baselines should come from, such as your default branch:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

> [!WARNING]
> **These settings override the branch rules**
>
> `--no-selective-testing`, `TUIST_TEST_SELECTIVE_TESTING=0`, `TUIST_TEST_COVERAGE_SCOPE` and a `scope` in `Tuist.swift` win over what your project's branch rules decide. Use them with a Tuist CLI earlier than 4.221.0-rc.1, which ignores the rules, or to make one job behave differently on purpose.

`TUIST_TEST_COVERAGE` and `TUIST_TEST_COVERAGE_SCOPE` work as in the <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">generated project guide</.localized_link>.

## Separate build and test jobs {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` decides before it builds and stores the selection with the test products, so `tuist xcodebuild test-without-building` on the same products applies it:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

With <.localized_link href="/guides/features/test-sharding">test sharding</.localized_link>, each shard skips its own share of the selection.
