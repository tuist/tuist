---
{
  "title": "Gradle",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the tests your change can't affect in a Gradle project, using the per-test code coverage of earlier runs."
}
---
# Selective testing for Gradle {#selective-testing-for-gradle}

The Tuist Gradle plugin can skip the tests your change can't affect. It asks Tuist which tests the change since a recent full run can reach, from the code coverage each test recorded on earlier runs, and runs only those.

> [!IMPORTANT]
> **Early access**
>
> Coverage-based test selection is in early access. Contact us to enable it for your account. Until it's enabled, every test runs.

## Requirements {#requirements}

- The `dev.tuist` Gradle plugin applied, as described in <.localized_link href="/guides/get-started/gradle-project">Get started with a Gradle project</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/gradle">Code coverage</.localized_link> turned on for some of your builds, such as your default branch's: Tuist selects tests by the coverage each test recorded on them, in every build
- Tests on the JUnit Platform (JUnit 5, or JUnit 4 through Vintage), which record which files each test executes
- Your project in a Git repository
- **Full test runs, often enough.** A run with selection turned off executes every test and becomes a baseline. A selective run compares against a recent one in its commit's history, and applies no coverage without one. We recommend running them on every commit of your default branch: a full run there also catches, before a change ships, what coverage can't see, such as a fixture or a service a test depends on.

## Setup {#setup}

Set the coverage strategy in the `tuist` block of your `settings.gradle.kts`, next to coverage:

```kotlin
tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Every build on CI selects, with or without coverage. A local build, from the command line or your IDE, runs every test, as it would without Tuist. To select locally too, set `local = true`:

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        local = true
    }
}
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` turns local selection on for one build, and `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` turns it off, whatever the configuration says. A build that skips tests says how many in its output.

Turn selection off for the builds that should execute every test, such as your default branch's CI job, with `TUIST_TEST_SELECTIVE_TESTING=0`.

### Recording what each test executed {#recording-what-each-test-executed}

Tuist selects by which code each test executed, which only builds with coverage scoped to tests record. With the coverage strategy set, coverage is scoped to tests by default, even on builds that turn selection off. Scope it to the build to report the build's coverage alone:

```kotlin
tuist {
    coverage {
        enabled = true
        scope = "run"
    }
}
```

Either scope reports the same coverage figures. `TUIST_TEST_COVERAGE` (`1`/`0`) turns coverage on or off and `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) sets its scope for one build, whatever the configuration says, so your CI can record on the default branch only:

| What the build does | Command |
| --- | --- |
| Runs every test and records what each executed (default branch) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Runs every test and reports coverage | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Selects, reports coverage and records what each test executed | `TUIST_TEST_COVERAGE_SCOPE=test ./gradlew test` |
| Selects and reports coverage | `TUIST_TEST_COVERAGE_SCOPE=run ./gradlew test` |
| Selects, without coverage | `TUIST_TEST_COVERAGE=0 ./gradlew test` |

The commands assume coverage is on in your configuration (`coverage { enabled = true }`); `TUIST_TEST_COVERAGE=1` turns it on for a build when it isn't.

A build that selects without recording says so in its output. It doesn't refresh what Tuist selects by: a test it passes is decided again from the same records next time, and a test added since the last recording build always runs. A build without coverage also leaves no trace for later selections when a test fails. Keep recording builds on your default branch: they refresh the records and catch what a selection missed.

### Tracked files {#tracked-files}

Some files affect tests without showing in coverage, such as fixtures and resources a test reads. List them in `trackedFiles`, as globs relative to your root project: a change to one runs every test. A pattern that starts with `!` leaves files out, including ones Tuist tracks by default.

```kotlin
tuist {
    selectiveTesting {
        strategy = "coverage"
        trackedFiles.addAll(listOf("app/src/test/resources/**", "!**/*.md"))
    }
}
```

> [!NOTE]
> **Defaults match anywhere, your patterns match in your build**
>
> - **Tuist's defaults** match at any depth of the repository: build scripts (`*.gradle`, `*.gradle.kts`), `gradle.properties`, version catalogs, `gradle.lockfile`, the Gradle wrapper's properties, `buildSrc/**`, `build-logic/**` and toolchain pins (`.java-version`, `.sdkmanrc`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/gradle.properties` matches the file in your build, in any directory above it and in every other project in the repository.
> - **Your patterns**, exclusions included, are relative to your root project's directory. With the root project at `android/`, `app/src/test/resources/**` tracks `android/app/src/test/resources/**`, and `!**/*.md` stops tracking Markdown files under `android/` only.
>
> So an exclusion can't stop another project's files from matching a default. Use [coverage paths](#monorepos) for that.

### Monorepos {#monorepos}

The default tracked files match at any depth, so in a repository that holds other projects, a change to another project's `gradle.properties` or `mise.toml` runs every one of your tests. Name the files that belong to your build with <.localized_link href="/guides/features/test-code-coverage/gradle#coverage-paths">coverage paths</.localized_link>:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**"))
    }
    selectiveTesting {
        strategy = "coverage"
    }
}
```

Tuist applies them in two steps:

1. **Paths first.** The changed files outside your paths are dropped: they select no test and never run every test.
2. **Tracked files on what's left.** Tracked-file patterns, Tuist's defaults included, are matched against the changed files that remain.

`paths` doesn't turn any default off; it decides which files the defaults see. For a root project in `android/` with `paths` set to `**`, a change to `server/mise.toml` is dropped in the first step, while a change to `android/gradle.properties` still matches the default `**/gradle.properties` and runs every test. To stop tracking one of your own files, add a `!` pattern to [`trackedFiles`](#tracked-files).

The directories of your included builds and of projects outside your root project's directory, when they're inside the repository, are added to your paths for you. A test that runs code outside your paths isn't selected when that code changes, so list the shared code your tests run. Without `paths`, the whole repository counts.

## How it works {#how-it-works}

Every build that runs test tasks, such as `./gradlew test`, `check` or `build`, asks Tuist which tests your change can affect before it runs them, and prints what it decided:

```text
Tuist: Coverage-based test selection: 12 of 340 tests selected, 328 skipped.
Tuist: No test selected in :feature:settings, so their test tasks are skipped.
```

- A project with no selected test has its test tasks skipped. Inside the other projects, the tests Tuist didn't select are excluded with test filters.
- New tests, tests that failed last time, tests in a changed test file, and tests without recorded coverage always run. A parameterized test runs whole whenever its method runs.
- The filters are part of each test task's build cache key, so a selective run never reuses the results of a run that selected other tests. An unchanged selection keeps the configuration cache.
- With <.localized_link href="/guides/features/test-sharding/gradle">test sharding</.localized_link>, `tuistPrepareTestShards` selects once and plans only the selected tests, and every shard skips the rest.
- Quarantined tests keep being skipped as before.

Sometimes coverage isn't applied, and the output says why: every test runs. That happens without a recent baseline, when a file that can affect any test changed, such as a build script, a version catalog, `gradle.properties`, the Gradle wrapper or one of your [tracked files](#tracked-files), or when Tuist doesn't have the files of the checked-out commit or the baseline to compare them (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: Coverage-based test selection not applied: tracked_file_changed (gradle/libs.versions.toml); every test runs.
```

Uncommitted changes to files Git tracks count as changes too, and when they make every test run, the warning lists up to five of them. Untracked files, such as what a CI job wrote, don't count. A changed file that no test's coverage includes and no pattern tracks selects no tests. Selection never fails your build: if Tuist can't be reached, every test runs.

> [!NOTE]
> **Limitations**
>
> Selection reads every project's configuration, so it's off in builds with Isolated Projects or configuration on demand. Tests that run Gradle builds with TestKit, as Gradle plugins' tests do, are selected by the code their builds run only with Gradle 9.7 or later (see <.localized_link href="/guides/features/test-code-coverage/gradle#testkit">Tests that run Gradle builds</.localized_link>); with an older Gradle, list the plugin's sources in `trackedFiles`. Coverage only sees the code a test executes: a test whose real inputs are fixtures, resources, the network or the environment can break without any covered code changing, which is why full runs on your default branch matter.

> [!TIP]
> **Test coverage**
>
> A selective run's coverage report leaves out the tests it skipped. Tuist's <.localized_link href="/guides/features/test-code-coverage/gradle">code coverage</.localized_link> carries their coverage forward from an earlier run instead, so the figure for the commit stays whole.
