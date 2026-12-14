---
{
  "title": "Xcode",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the tests a change can't affect in Xcode projects Tuist doesn't generate, with the coverage each test recorded under tuist xcodebuild test."
}
---
# Selective testing for Xcode {#selective-testing-for-xcode}

> [!NOTE]
> **Early access**
>
> Coverage-based test selection is in early access. Contact us to enable it for your account. Until it's enabled, `tuist xcodebuild test` runs every test.

In an Xcode project Tuist doesn't generate, `tuist xcodebuild test` records which files each test executed on earlier runs and, on later runs, skips the tests whose code your change didn't touch. It works with XCTest and XCUITest tests.

> [!TIP]
> If you generate your project with Tuist, follow the <.localized_link href="/guides/features/selective-testing/generated-xcode-project">generated project guide</.localized_link> instead: it also skips whole test targets whose hash already passed, before anything is built.

## Requirements {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/xcode">Code coverage</.localized_link> uploaded on some of your runs, such as your default branch's. Those runs record which files each test executed.
- **[TestCoverageAttribution](https://github.com/tuist/TestCoverageAttribution) 0.5.1 or later** linked by your test targets. In Xcode, add the package and add `TestCoverageAttribution` to each test target's *Link Binary With Libraries* phase. Never link it to an app target. A target without it always runs.
- **Full test runs, often enough.** A run with `--no-selective-testing` executes every test and becomes a baseline. A selective run compares against a recent one in its commit's history, on the same scheme and platform, and runs every test without one. We recommend running them on every commit of your default branch.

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

Then run your tests through `tuist xcodebuild` with a scheme:

```sh
# Default branch: runs every test and records what each executed
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests: runs only the tests the change can affect
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

Every run on CI selects. A local run runs every test unless you pass `.coverage(local: true)` or set `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1`. `--no-selective-testing`, or `TUIST_TEST_SELECTIVE_TESTING=0`, runs every test.

Tuist selects among the test targets of the scheme's test plan (`-testPlan`, else the default one) or, without test plans, its test action, narrowed by your `-only-testing` and `-skip-testing`. Test targets with no selected test are skipped with `-skip-testing`, so xcodebuild still builds them; single tests are skipped by TestCoverageAttribution in the test process. The output says how many tests were selected, or why every test runs. When every test is skipped, xcodebuild doesn't run and Tuist reports an empty, passed run.

`TUIST_TEST_COVERAGE` and `TUIST_TEST_COVERAGE_SCOPE` work as in the <.localized_link href="/guides/features/selective-testing/generated-xcode-project#recording-what-each-test-executed">generated project guide</.localized_link>, and so do <.localized_link href="/guides/features/selective-testing/generated-xcode-project#tracked-files">tracked files</.localized_link>.

> [!NOTE]
> **`project.pbxproj` is a tracked file**
>
> A change to it runs every test, because build settings live there. In a project with file references it changes whenever a file is added, removed or renamed. Projects with synchronized folders, the layout Xcode 16 and later create, change it far less often.

## Separate build and test jobs {#separate-build-and-test-jobs}

`tuist xcodebuild build-for-testing` decides before it builds and stores the selection with the test products, so `tuist xcodebuild test-without-building` on the same products applies it:

```sh
tuist xcodebuild build-for-testing -scheme MyScheme -enableCodeCoverage YES -testProductsPath MyScheme.xctestproducts
tuist xcodebuild test-without-building -testProductsPath MyScheme.xctestproducts
```

With <.localized_link href="/guides/features/test-sharding">test sharding</.localized_link>, each shard skips its own share of the selection.
