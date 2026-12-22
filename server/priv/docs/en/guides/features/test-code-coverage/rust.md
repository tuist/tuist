---
{
  "title": "Rust Code Coverage",
  "titleTemplate": ":title · Code Coverage · Features · Guides · Tuist",
  "description": "Upload the line coverage of your Rust project's Cargo tests and follow it per file, per package and per commit."
}
---
# Rust code coverage {#rust-code-coverage}

Code coverage tells you which lines of your code your tests executed. Tuist measures the line coverage of every `cargo test` run with LLVM's source-based coverage and folds the runs of a commit into one figure, for the project, each package and each file. The dashboard's **Code Coverage** page shows it per commit and as a trend for each branch.

> [!IMPORTANT]
> **Requirements**
>
> - Follow the <.localized_link href="/guides/get-started/rust-project">Rust project setup</.localized_link>
> - Tuist 4.221.0-rc.1 or later
> - The LLVM tools of your Rust toolchain (`llvm-tools`). Tuist installs them on a toolchain rustup manages.
> - Your project in a Git repository

## Setup {#setup}

### Turn coverage on {#turn-coverage-on}

Add this to the workspace's root `Cargo.toml`:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
```

If you configure Tuist in a `tuist.toml` instead, add `[test_insights.coverage]` with `upload = true` there.

Then run your tests as usual:

```sh
tuist cargo test --workspace
```

Tuist builds your repository's crates with `-C instrument-coverage`, runs the tests, and uploads their coverage along with the run's test results. Your tests' output and exit code don't change. To override the setting for a single run, set `TUIST_COVERAGE_UPLOAD=1` or `TUIST_COVERAGE_UPLOAD=0`.

Coverage relies on the Git history Tuist uploads with each run that collects it, which places the commit on its branch. A run outside a Git repository uploads its test results but no coverage. A run from a checkout of a commit rather than a branch has no branch and doesn't place its commit on one; on a CI system Tuist doesn't recognize, name the branch with `TUIST_GIT_BRANCH`, as <.localized_link href="/guides/features/test-insights/rust#continuous-integration">continuous integration</.localized_link> describes.

### Coverage paths {#coverage-paths}

By default, Tuist measures every file of your repository that your tests run. When the repository holds other projects too, as a monorepo does, limit coverage and <.localized_link href="/guides/features/selective-testing/rust#monorepos">coverage-based test selection</.localized_link> to the files that belong to your project with `paths`:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**", "!crates/generated/**"]
```

In a `tuist.toml`, add `paths` to `[test_insights.coverage]`.

- **Patterns.** Globs relative to your workspace root, the directory of the root `Cargo.toml`, as <.localized_link href="/guides/features/selective-testing/rust#tracked-files">tracked files</.localized_link> are. So `**` is the whole workspace and `../shared/**` reaches a sibling directory. `*` and `?` stay within a directory, and `**` matches any number of directories.
- **Exclusions.** A pattern starting with `!` leaves out the files it matches, and wins over the other patterns. A list with only exclusions keeps everything else.
- **Path dependencies.** When `paths` has at least one pattern that isn't an exclusion, the `src` directory of every `path` dependency of your workspace's crates that is inside the repository and isn't a workspace member is added for you. Workspace members aren't added: they're the project your patterns describe.

Files outside `paths` are never uploaded or stored, so they don't appear in any figure, on the file list or in the per-test record that selection reads. Selection drops a changed file outside `paths` before it checks tracked files, so Tuist's default tracked files only match inside your paths (see <.localized_link href="/guides/features/selective-testing/rust#monorepos">Monorepos</.localized_link>). When you leave `paths` out, nothing is filtered.

Changing `paths` doesn't make a commit incomplete or force a full run. Files you add start counting from the next run that measures them.

### Sharded runs {#sharded-runs}

When you <.localized_link href="/guides/features/test-sharding/rust">shard your tests</.localized_link>, every shard that runs with coverage on reports the coverage of its own targets, and Tuist merges the shards of a run into one figure. A shard runs part of the suite on purpose, so it doesn't make the commit's coverage incomplete.

### Complete each commit on CI {#complete-each-commit}

A commit's coverage often comes from several jobs: one per shard or per feature set. Tuist can't tell when the last of them has reported, so tell it. Once every test job for a commit has finished, run this in a job that depends on all of them:

```sh
tuist coverage complete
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
    - run: tuist coverage complete
```

By default, a job is skipped when one it depends on failed or was skipped. `!cancelled()` runs it anyway: failed tests still reported their coverage. Prefer it to `always()`, which also completes the commit of a cancelled workflow before all of its tests ran. On other CI providers, set the job to run whatever the result of the test jobs.

The command reads the commit from the checkout's `HEAD`, the commit your tests ran on; pass `--commit <sha>` to name another one. Until a commit is complete, its coverage shows as **In progress** and stays out of its branch's trend.

Complete the commit your tests ran on. On GitHub's `pull_request` event, that's the merge commit `actions/checkout` checks out, not the pull request's head, so don't pass `github.event.pull_request.head.sha` to `--commit` unless your test jobs check it out too.

If nothing completes a commit, Tuist completes it two hours after its last upload. Coverage that arrives later still counts. When a scheme your recent commits all had is missing by then, the commit is **Incomplete**.

## How it works {#how-it-works}

### What Tuist measures {#what-tuist-measures}

- **Packages.** Each Cargo package is a target on the dashboard, with its own coverage.
- **Product code only.** Integration tests, benchmarks and examples (the `tests/`, `benches/` and `examples/` directories, and targets of those kinds) are test code. Tuist stores them but leaves them out of every figure. Unit tests in a `#[cfg(test)]` module are part of their source file, so their lines count with it, as in `cargo llvm-cov`.
- **Functions.** Each line belongs to the function that starts closest above it. A generic function counts once, however many types it was instantiated with.
- **Doctests** run as usual but aren't measured.

With coverage scoped to tests (`scope = "test"` under `[test_insights.coverage]`, or `TUIST_TEST_COVERAGE_SCOPE=test`), Tuist also records which code each test executed, for <.localized_link href="/guides/features/selective-testing/rust">coverage-based test selection</.localized_link>. To tell tests apart, such a run starts each test of a test binary in a process of its own, as `cargo test -- --exact <name>` would, and code a test runs in a program it starts from your package (`CARGO_BIN_EXE_<name>`) counts for that test. Tests still run in parallel, up to one per CPU or `--test-threads`.

### Skipped tests {#skipped-tests}

Tests that <.localized_link href="/guides/features/selective-testing/rust">coverage-based test selection</.localized_link> skips are carried forward: Tuist fills in what they covered from the earlier run whose coverage decided to skip them, so the commit's figure stays whole.

When a run's own arguments leave tests out, such as a test name filter, `--skip`, `--ignored`, `-p`, `--exclude`, `--lib` or `--test`, the commit's coverage is **Incomplete**, unless another run of the commit that left nothing out ran too. A failure that stops `cargo test` before every test binary ran has the same effect. Add `--no-fail-fast` to keep running the remaining binaries.

Some tests are left out on purpose and don't make a commit incomplete:

- **Tests that <.localized_link href="/guides/features/test-insights/flaky-tests/rust">quarantine</.localized_link> skips.** They're left out as if they had been removed, so the lines only they covered count as uncovered.
- **The other shards' targets**, when you shard your tests.
- **Ignored tests** (`#[ignore]`), which don't run by default.

### Uncommitted changes {#uncommitted-changes}

A run from a checkout whose tracked files have uncommitted changes measured code that isn't the commit's, so its coverage doesn't count toward the commit. The run warns and lists the changed files. Files your CI job writes next to the sources, such as build outputs or coverage reports, don't count as changes as long as Git doesn't track them. When only such runs measured a commit, its coverage is **Incomplete**, and `tuist coverage complete` says why.

### Complete and incomplete commits {#commit-status}

Each commit on the dashboard has a status:

| Status | Meaning |
| --- | --- |
| In progress | Runs have reported coverage, but `tuist coverage complete` hasn't run for the commit yet, and its last upload was less than two hours ago. |
| Complete | Every test of the commit's runs ran, or was left out on purpose. |
| Incomplete | Some coverage couldn't be determined, so the figure is a lower bound. |
| Not measured | No run reported coverage for the commit. |

A branch's trend only includes complete commits.

## Performance impact {#performance-impact}

Instrumented code runs a bit slower, and starting a process per test adds a little to each test. Tuist instruments only your repository's crates: dependencies build exactly as in your regular builds and keep coming from the cache. Tuist keeps both variants of your own crates in the target directory, so switching between runs with and without coverage doesn't rebuild them unless their code changed.

## Limitations {#limitations}

- **Custom `rustc-wrapper` with target-specific `rustflags`.** When your project sets its own `rustc-wrapper`, Tuist adds `-C instrument-coverage` to Cargo's `build.rustflags` instead. A `target.<triple>.rustflags` entry in a Cargo configuration file replaces them, so add the flag there yourself. A run whose tests wrote no coverage says so.
- **Configured target runners.** Tuist starts the test binaries through a runner of its own. A `target.<triple>.runner` in a Cargo configuration file takes its place: the run's coverage is still uploaded, but Tuist can't tell which test binary executed what. A runner set through the `CARGO_TARGET_<TRIPLE>_RUNNER` environment variable keeps the coverage of each test binary, but not of each test, so such a run records nothing for test selection.
- **No coverage from pull requests from forks.** Coverage is uploaded only by runs that authenticate with Tuist, and CI usually withholds secrets and identity tokens from pull requests opened from forks.

## Querying coverage {#querying}

The dashboard's **Code Coverage** page shows each commit's figure, its packages and its files, with the functions each file holds. The same data is available to agents through the <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link>.
