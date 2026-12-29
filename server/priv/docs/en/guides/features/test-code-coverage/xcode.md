---
{
  "title": "Xcode Code Coverage",
  "titleTemplate": ":title · Code Coverage · Features · Guides · Tuist",
  "description": "Upload the code coverage of Xcode projects to Tuist and follow it per file and per commit."
}
---
# Xcode code coverage {#xcode-code-coverage}

Code coverage tells you which lines of your code your tests executed. Tuist uploads the line coverage of every test run and folds the runs of a commit into one figure, for the project, each target and each file. The dashboard's **Code Coverage** page shows it per commit and as a trend for each branch.

<!-- @snippet: ./_xcode-requirements -->

> [!TIP]
> If you generate your project with Tuist, follow the <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">generated project guide</.localized_link> instead: it measures the code that comes from the binary cache and carries forward the coverage of the test targets selective testing skips.

## Setup {#setup}

### Collect coverage {#collect-coverage}

Turn the coverage upload on in your `Tuist.swift`. It's off by default:

```swift
import ProjectDescription

let tuist = Tuist(
    fullHandle: "my-account/my-project",
    testInsights: .testInsights(coverage: .coverage(upload: true)),
    project: .xcode()
)
```

The `TUIST_COVERAGE_UPLOAD` environment variable (`1` or `0`) takes precedence over the option, for example to turn the upload off in jobs that run pull requests from forks.

Then turn on **Code Coverage** in your scheme's test action (**Edit Scheme › Test › Options**), or pass `-enableCodeCoverage YES` to the run, and run your tests through `tuist xcodebuild test`:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -enableCodeCoverage YES
```

Tuist uploads the coverage the run collected along with its test results.

### Complete each commit on CI {#complete-each-commit}

A commit's coverage often comes from several jobs: one per scheme, per shard, or per platform. Tuist can't tell when the last of them has reported, so tell it. Once every test job for a commit has finished, run this in a job that depends on all of them:

```sh
tuist coverage complete
```

On GitHub Actions, for example:

```yaml
coverage:
  needs: [unit-tests, ui-tests]
  if: ${{ !cancelled() }}
  runs-on: macos-latest
  steps:
    - uses: actions/checkout@v4
    # Install and authenticate as in your test jobs.
    - run: tuist coverage complete
```

By default, a job is skipped when one it depends on failed or was skipped. `!cancelled()` runs it anyway: failed tests still reported their coverage. Prefer it to `always()`, which also completes the commit of a cancelled workflow before all of its tests ran. On other CI providers, set the job to run whatever the result of the test jobs.

The command reads the commit from the checkout's `HEAD`, the commit your tests ran on; pass `--commit <sha>` to name another one. Until a commit is complete, its coverage shows as **In progress** and stays out of its branch's trend. The <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project#commit-status">generated project guide</.localized_link> describes each status.

Complete the commit your tests ran on. On GitHub's `pull_request` event, that's the merge commit `actions/checkout` checks out, not the pull request's head, so don't pass `github.event.pull_request.head.sha` to `--commit` unless your test jobs check it out too.

If nothing completes a commit, Tuist completes it two hours after its last upload. Coverage that arrives later still counts. When a scheme your recent commits all had is missing by then, the commit is **Incomplete**.

### Coverage paths {#coverage-paths}

By default, Tuist measures every file of your repository that your tests run. When the repository holds other projects too, as a monorepo does, limit coverage and <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">coverage-based test selection</.localized_link> to the files that belong to your project with `paths`:

```swift
let tuist = Tuist(
    testInsights: .testInsights(
        coverage: .coverage(upload: true, paths: ["**", "../Shared/**", "!Sources/Generated/**"])
    ),
    project: .xcode()
)
```

- **Patterns.** Globs relative to the directory of your `Tuist.swift`, so `**` is the whole project and `../Shared/**` reaches a sibling directory. `*` and `?` stay within a directory, and `**` matches any number of directories.
- **Exclusions.** A pattern starting with `!` leaves out the files it matches, and wins over the other patterns. A list with only exclusions keeps everything else.
- **Local Swift packages.** In a project Tuist generates, when `paths` has at least one pattern that isn't an exclusion, the directories of the local Swift packages the project builds from inside the repository are added for you: `.package(path:)` dependencies in `Tuist/Package.swift` and `.local(path:)` packages of your projects.

Files outside `paths` are never stored, so they don't appear in any figure, on the file list or in the per-test record that selection reads. Selection drops a changed file outside `paths` before it checks tracked files, so Tuist's default tracked files only match inside your paths (see <.localized_link href="/guides/features/selective-testing/generated-xcode-project#monorepos">Monorepos</.localized_link>). When you leave `paths` out, nothing is filtered.

Changing `paths` doesn't make a commit incomplete or force a full run. Files you add start counting from the next run that measures them.

## Skipped tests {#skipped-tests}

When a run skips tests with `-skip-testing`, it measures less than the commit's tests cover, and Tuist can't carry those tests forward from an earlier run. The commit's coverage is **Incomplete**, unless another run at the commit ran them. To keep a commit complete, run every test in at least one run per commit.

Tests that quarantine skips aren't part of the coverage at all, so they never make a commit **Incomplete**.

## Performance impact {#performance-impact}

Collecting coverage adds overhead, mostly after the tests finish, while Xcode writes its coverage report and Tuist exports the coverage. Building and running the tests take about as long as without it.

## Querying coverage {#querying}

The `tuist coverage` commands read what the dashboard shows. Without `--commit`, they read the latest complete commit of `--branch`, or of your default branch:

```sh
tuist coverage show                          # the project's coverage and its targets
tuist coverage files --commit <sha>          # files, least covered first
tuist coverage file Sources/Cart.swift --lines  # a file's functions, with per-line counts
tuist coverage targets                       # targets, least covered first, then those taken from the binary cache without coverage
tuist coverage commits --branch main         # a branch's commits with their status and change, newest first
tuist coverage runs --commit <sha>           # the test runs behind a commit, marked full, partial or discarded
tuist coverage branches                      # the branches with coverage
```

A test run's own coverage shows in `tuist test show <test-run-id>`.

All of them accept `--json` for scripting.
