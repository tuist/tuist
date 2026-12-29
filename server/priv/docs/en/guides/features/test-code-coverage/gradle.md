---
{
  "title": "Gradle Code Coverage",
  "titleTemplate": ":title · Code Coverage · Features · Guides · Tuist",
  "description": "Upload the code coverage of your Gradle project's tests, measured with JaCoCo, and follow it per file, per project and per commit."
}
---
# Gradle code coverage {#gradle-code-coverage}

Code coverage tells you which lines of your code your tests executed. The Tuist Gradle plugin measures the coverage of your test tasks with JaCoCo and uploads it with each test run, and Tuist folds the runs of a commit into one figure, for the project, each Gradle project and each file. The dashboard's **Code Coverage** page shows it per commit and as a trend for each branch.

> [!IMPORTANT]
> **Requirements**
>
> - The `dev.tuist` Gradle plugin 0.33.0 or later applied, as described in <.localized_link href="/guides/get-started/gradle-project">Get started with a Gradle project</.localized_link>
> - Your project in a Git repository: a run outside one uploads its test results but no coverage

## Setup {#setup}

### Turn coverage on {#turn-coverage-on}

Turn coverage on in the `tuist` block of your `settings.gradle.kts`:

```kotlin
tuist {
    coverage {
        enabled = true
    }
}
```

Or turn it on for one invocation, such as a CI job, with an environment variable, which takes precedence over the setting either way:

```sh
TUIST_TEST_COVERAGE=1 ./gradlew test
```

Test tasks with coverage on and off have separate build cache entries (see [Performance impact](#performance-impact)), so prefer the setting when your CI and local builds share a build cache: turning coverage on only in CI keeps them from reusing each other's test results.

With coverage on, the plugin applies Gradle's `jacoco` plugin to every JVM project. JaCoCo's agent comes from your project's repositories, as it would if you applied the plugin yourself. A project that already configures JaCoCo keeps its settings, and its own reports keep working.

The plugin only reports coverage of your repository's code, so it limits JaCoCo to it: unless a test task sets JaCoCo's `includes` itself, the agent instruments only the packages of the classes your repository compiles. In a package a dependency also has classes in, such as a test stand-in for `android.util.Log`, it instruments only your repository's classes of that package. Dependencies, the Android framework and your test frameworks run uninstrumented, which keeps JaCoCo's data, and the build cache entries of test tasks, small.

When a run's coverage is partial, the plugin logs a warning that says why, such as the projects whose tests the build didn't run. Projects without unit tests, like a JVM library whose `test` task has no test sources or an Android library with only instrumented tests, are never counted as left out.

### Android projects {#android-projects}

The plugin measures the local unit tests of Android projects, such as `testDebugUnitTest`. Instrumented tests that run on a device or emulator aren't measured.

If your unit tests use Robolectric, tell JaCoCo to include the classes Robolectric loads. Robolectric defines your app's classes in its own class loader, and JaCoCo skips such classes by default, so the code those tests run would show as uncovered. In the Android project's `build.gradle.kts`:

```kotlin
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}
```

The block applies only when coverage is on, because that is when the plugin applies `jacoco`.

Android unit tests run on JUnit 4 by default, which records coverage but not [which code each test ran](#per-test-evidence). To record it, run them on the JUnit Platform through JUnit Vintage.

### Coverage paths {#coverage-paths}

By default, Tuist measures every file of your repository that your tests run. When the repository holds other projects too, as a monorepo does, limit coverage and <.localized_link href="/guides/features/selective-testing/gradle#monorepos">coverage-based test selection</.localized_link> to the files that belong to your build with `paths`:

```kotlin
tuist {
    coverage {
        enabled = true
        paths.addAll(listOf("**", "../shared/**", "!app/src/main/java/com/example/generated/**"))
    }
}
```

- **Patterns.** Globs relative to the directory of your `settings.gradle.kts`, the root project's, so `**` is the whole build and `../shared/**` reaches a sibling directory. `*` and `?` stay within a directory, and `**` matches any number of directories. These are the same rules, relative to the same directory, as selective testing's `trackedFiles`.
- **Exclusions.** A pattern starting with `!` leaves out the files it matches, and wins over the other patterns. A list with only exclusions keeps everything else.
- **Included builds and outside projects.** When `paths` has at least one pattern that isn't an exclusion, the directories of your included builds (`includeBuild`) and of projects whose directory is outside the root project's (`project(":shared").projectDir = file("../shared")`) are added for you, when they're inside the repository. Your tests run their code, and `**` can't reach them.

Files outside `paths` are never stored, so they don't appear in any figure, on the file list or in the per-test record that selection reads. Selection drops a changed file outside `paths` before it checks tracked files, so Tuist's default tracked files only match inside your paths (see <.localized_link href="/guides/features/selective-testing/gradle#monorepos">Monorepos</.localized_link>). When you leave `paths` out, nothing is filtered.

Changing `paths` doesn't make a commit incomplete or force a full run. Files you add start counting from the next run that measures them.

### Sharded runs {#sharded-runs}

When you <.localized_link href="/guides/features/test-sharding/gradle">shard your tests</.localized_link>, every shard that runs with coverage on reports the coverage of the tests it ran, and Tuist merges the shards of a run into one figure. A shard runs part of the suite on purpose, so it doesn't make the commit's coverage incomplete.

### Complete each commit on CI {#complete-each-commit}

A commit's coverage often comes from several jobs, such as one per shard. Tuist can't tell when the last of them has reported, so tell it. Once every test job for a commit has finished, run this in a job that depends on all of them:

```sh
./gradlew tuistCoverageComplete
```

On GitHub Actions, for example:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: ubuntu-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: ./gradlew tuistCoverageComplete
```

By default, a job is skipped when one it depends on failed or was skipped. `!cancelled()` runs it anyway: failed tests still reported their coverage. Prefer it to `always()`, which also completes the commit of a cancelled workflow before all of its tests ran. On other CI providers, set the job to run whatever the result of the test jobs.

When a single job runs all of a commit's tests, run the task as a step after the tests instead, including when tests fail: a run with failing tests still reported its coverage.

The task reads the commit from the checkout's `HEAD`, the commit your tests ran on; pass `-Ptuist.coverage.commit=<sha>` to name another one. It prints the commit's coverage as the dashboard shows it, and says when that figure is partial, so the actual coverage may be higher. Until a commit is complete, its coverage shows as **In progress** and stays out of its branch's trend.

Complete the commit your tests ran on. On GitHub's `pull_request` event, that's the merge commit `actions/checkout` checks out, not the pull request's head, so don't pass `github.event.pull_request.head.sha` to `-Ptuist.coverage.commit` unless your test jobs check it out too.

If nothing completes a commit, Tuist completes it two hours after its last upload. Coverage that arrives later still counts. When a scheme your recent commits all had is missing by then, the commit is **Incomplete**.

## How it works {#how-it-works}

### What Tuist measures {#what-tuist-measures}

- **Projects.** Each Gradle project is a module on the dashboard, with its own coverage.
- **Product code only.** Classes compiled from test source sets are test code. Tuist stores them but leaves them out of every figure.
- **Your repository's files.** A class counts for the source file it was compiled from, under its path in your repository. Generated sources and files Git ignores aren't reported.
- **Whether each line ran.** JaCoCo records whether code ran, not how many times, so the dashboard's execution counts are 0 or 1.

### Which code each test ran {#per-test-evidence}

For tests that run on the JUnit Platform (JUnit 5, or JUnit 4 through JUnit Vintage), a build with coverage scoped to tests (`coverage { scope = "test" }`, or `TUIST_TEST_COVERAGE_SCOPE=test`) also records which code each test ran, and what each test class ran outside its tests, such as in `@BeforeAll`. That is what lets Tuist carry forward the coverage of tests a run leaves out (see [Skipped tests](#skipped-tests)). Nothing needs to be added to your tests.

This works when each test JVM runs one test at a time, which is how Gradle runs tests unless you turn on JUnit's parallel execution. Running test classes in several JVMs with `maxParallelForks` is fine. Tests that run at the same time in one JVM still count in the coverage, but not one by one.

### Tests that run Gradle builds {#testkit}

Tests that run builds with Gradle TestKit's `GradleRunner`, as Gradle plugins test themselves, run the code under test in a separate Gradle daemon. With Gradle 9.7 or later, the plugin gives those daemons the JaCoCo agent too, so the code a test's builds run, including your plugin's classes from `withPluginClasspath()`, counts as that test's coverage. Nothing needs to be added to your tests.

- **Gradle version.** TestKit builds run the Gradle that runs your tests unless a test picks another with `withGradleVersion`. Before 9.7, Gradle fails a TestKit build that has a Java agent and uses the configuration cache, so the plugin leaves TestKit builds out when the build that runs your tests uses an older Gradle. A test that picks a version older than 9.7 and passes `--configuration-cache` fails with the agent, so leave its test task out (see below).
- **Daemon JVM arguments.** The plugin passes the agent through the test JVM's `org.gradle.jvmargs`, which Gradle reads instead of the one a TestKit build's own `gradle.properties` sets. So when your tests set `org.gradle.jvmargs` for their builds, the plugin leaves those builds without the agent, and logs a warning with the arguments it found. To record them, set those arguments on the test task instead, and the agent is added to them:

  ```kotlin
  tasks.withType<Test>().configureEach {
      systemProperty("org.gradle.jvmargs", "-Xmx1g")
  }
  ```

- **Memory.** Gradle normally reuses its TestKit daemons across test JVMs. With the agent, each test JVM starts daemons of its own, so `maxParallelForks` multiplies the daemons your tests keep running.
- **Leaving TestKit builds out.** Turn it off for every test task with `coverage { testKit = false }` in `settings.gradle.kts`, or for one test task with `systemProperty("tuist.coverage.testkit", "false")`. The tests' own code still counts, but not what their builds run. With <.localized_link href="/guides/features/selective-testing/gradle">coverage-based test selection</.localized_link>, list your plugin's sources in `trackedFiles` then, so a change to them runs every test.

### The build cache {#build-cache}

A test task Gradle restores from the build cache, or that is up to date, runs no tests, so its tests are left out of the run as if you had excluded the task with `-x`, and the run's coverage is partial. The JaCoCo data restored with the task isn't measured. Instead, the project's coverage is filled in from earlier runs as long as the code its tests ran is unchanged (see [Skipped tests](#skipped-tests)). A build whose test tasks were all restored still reports to Tuist, as a partial run that measured nothing.

### Skipped tests {#skipped-tests}

When a run leaves tests out, Tuist fills in what they covered from an earlier run, as long as the code they ran is unchanged. When it can't, the commit's coverage is **Incomplete**. What a run leaves out:

- **A project's test task excluded** with `-x :app:test`. Its tests are carried forward from the last run of them whose code is unchanged.
- **A test task restored from the build cache, or up to date** (see [The build cache](#build-cache)). Its tests are carried forward like those of an excluded test task.
- **Tests that <.localized_link href="/guides/features/selective-testing/gradle">coverage-based test selection</.localized_link> skips**, whether a project's whole test task or single tests. They're carried forward the same way.
- **Some projects' tests** with `./gradlew :core:test`, or **some tests** with `--tests`. The run covers only what you asked for, so the commit is incomplete unless another run of the commit ran everything.
- **A test task that stopped at its first failure** (`failFast`).

Some tests are left out on purpose and don't make a commit incomplete:

- **Filters in your build script**, such as `filter { excludeTestsMatching(...) }`, which define what your suite runs.
- **Test tasks your build script turns off**, with `enabled = false` or an `onlyIf` that skips them.
- **Tests that <.localized_link href="/guides/features/test-insights/flaky-tests/gradle">quarantine</.localized_link> skips.** They're left out as if they had been removed, so the lines only they covered count as uncovered.
- **The tests of other shards**, when you [shard your tests](#sharded-runs).

### Complete and incomplete commits {#commit-status}

| Status | Meaning |
| --- | --- |
| In progress | Runs have reported coverage, but `tuistCoverageComplete` hasn't run for the commit yet, and its last upload was less than two hours ago. |
| Complete | Every test of the commit's runs ran, was carried forward, or was left out on purpose. |
| Incomplete | Some coverage couldn't be determined, so the figure is a lower bound. |
| Not measured | No run reported coverage for the commit. |

A branch's trend only includes complete commits.

## Performance impact {#performance-impact}

JaCoCo instruments classes as the test JVM loads them, so your compiled classes and the build cache entries of compilation tasks stay the same with coverage on or off. Tasks that read every dependency configuration, such as SBOM generators, also see JaCoCo's agent, so their outputs change when you turn coverage on. Tests run a bit slower, and the plugin reads JaCoCo's data once the test tasks finish. Test tasks with coverage on and off have separate build cache entries, so the first run with coverage on executes the tests even when their results without coverage are cached.

## Limitations {#limitations}

- **Isolated Projects and configuration on demand.** These builds don't configure every project, so the plugin can't tell which projects' tests a run left out, and a run of some projects' tests counts as complete.
- **No coverage from pull requests from forks.** Coverage is uploaded only by runs that authenticate with Tuist, and CI usually withholds secrets and identity tokens from pull requests opened from forks.

## Querying coverage {#querying}

The dashboard's **Code Coverage** page shows each commit's figure, its modules and its files, with the lines each run covered. The same data is available to agents through the <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link>.
