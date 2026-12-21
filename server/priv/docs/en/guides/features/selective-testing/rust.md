---
{
  "title": "Rust",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the Cargo tests your change can't affect, using the per-test code coverage of earlier runs."
}
---
# Selective testing for Rust {#selective-testing-for-rust}

`tuist cargo test` can skip the tests your change can't affect. It asks Tuist which tests the change since a recent full run can reach, from the code coverage each test recorded on earlier runs, and runs only those.

## Requirements {#requirements}

- The <.localized_link href="/guides/get-started/rust-project">Rust project setup</.localized_link>
- <.localized_link href="/guides/features/test-code-coverage/rust">Code coverage</.localized_link> turned on for your CI runs: the runs that run every test also record the coverage of each test, which is what every run selects by
- Tests on Rust's standard test harness (libtest), with its default captured output
- Your project in a Git repository
- **Full test runs, often enough.** A run of every test becomes a baseline, and a selective run compares against a recent one in its commit's history. With the Tuist CLI 4.221.0-rc.1 or later, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide which CI runs those are: by default, every run on your default branch. With an earlier version, set them up yourself as [Running every test yourself](#running-every-test-yourself) describes.

## Setup {#setup}

Set the coverage strategy in the workspace's root `Cargo.toml`, next to coverage:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

If you configure Tuist in a `tuist.toml` instead, add `[selective_testing]` with `strategy = "coverage"` there.

Then run your tests as usual:

```sh
tuist cargo test --workspace
```

A local run executes every test, as it would without Tuist. To select locally too, add `local = true`:

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
local = true
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL` (`1`/`0`) turns local selection on or off for one run, whatever the configuration says.

### Branch rules on CI {#branch-rules-on-ci}

On CI, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide whether each run selects or runs every test, and whether it records what each test executed, so the same `tuist cargo test` works on every branch. By default, runs on your default branch run every test and record what each executed when that evidence needs refreshing, and every other branch selects. Change the rules in **Project settings → Test selection** on the dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Branch rules</.localized_link> has examples for a team that pushes straight to the default branch, release branches and merge queues.

The rules need the Tuist CLI 4.221.0-rc.1 or later. With an earlier version, every run on CI selects, so run every test yourself as [Running every test yourself](#running-every-test-yourself) describes.

### Tracked files {#tracked-files}

Some files affect tests without showing in coverage, such as fixtures and resources a test reads. List them in `tracked_files`, as globs relative to the workspace root: a change to one runs every test. A pattern that starts with `!` leaves files out, including ones Tuist tracks by default.

```toml
[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
tracked_files = ["tests/fixtures/**", "!**/*.md"]
```

> [!NOTE]
> **Defaults match anywhere, your patterns match in your workspace**
>
> - **Tuist's defaults** match at any depth of the repository: `Cargo.toml`, `Cargo.lock`, build scripts (`build.rs`), Cargo configuration files (`.cargo/config`, `.cargo/config.toml`) and toolchain pins (`rust-toolchain`, `rust-toolchain.toml`, `.tool-versions`, `mise.toml`, `.mise.toml`). `**/Cargo.lock` matches the lockfile of your workspace, of any directory above it and of every other project in the repository.
> - **Your patterns**, exclusions included, are relative to your workspace root. With the workspace at `cli/`, `tests/fixtures/**` tracks `cli/tests/fixtures/**`, and `!**/*.md` stops tracking Markdown files under `cli/` only.
>
> So an exclusion can't stop another project's files from matching a default. Use [coverage paths](#monorepos) for that.

### Monorepos {#monorepos}

The default tracked files match at any depth, so in a repository that holds other projects, a change to another project's `Cargo.lock` or `mise.toml` runs every one of your tests. Name the files that belong to your project with <.localized_link href="/guides/features/test-code-coverage/rust#coverage-paths">coverage paths</.localized_link>:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
paths = ["**", "../shared/**"]

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

Like `tracked_files`, the patterns are relative to your workspace root. Tuist applies them in two steps:

1. **Paths first.** The changed files outside your paths are dropped: they select no test and never run every test.
2. **Tracked files on what's left.** Tracked-file patterns, Tuist's defaults included, are matched against the changed files that remain.

`paths` doesn't turn any default off; it decides which files the defaults see. For a workspace in `cli/` with `paths = ["**"]`, a change to `server/mise.toml` is dropped in the first step, while a change to `cli/Cargo.lock` still matches the default `**/Cargo.lock` and runs every test. To stop tracking one of your own files, add a `!` pattern to [`tracked_files`](#tracked-files).

The `src` directories of your workspace's `path` dependencies inside the repository are added to your paths for you. A test that runs code outside your paths isn't selected when that code changes, so list the shared code your tests run. Without `paths`, the whole repository counts.

### Running every test yourself {#running-every-test-yourself}

> [!WARNING]
> **These settings override the branch rules**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` and a `scope` in your coverage configuration win over what your project's branch rules decide. Use them with a Tuist CLI earlier than 4.221.0-rc.1, which ignores the rules, or to make one job behave differently on purpose.

Turn selection off for the runs that should execute every test, such as your default branch's CI job, with `--no-selective-testing` (or `TUIST_TEST_SELECTIVE_TESTING=0`).

#### Recording what each test executed {#recording-what-each-test-executed}

Tuist selects by which code each test executed, which only runs with coverage scoped to tests record. Without a scope of your own, the branch rules choose it. With an earlier CLI, coverage is scoped to tests by default when the coverage strategy is set, even on runs that turn selection off. Scope it to the run to report the run's coverage alone:

```toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true
scope = "run"
```

Either scope runs each test in a process of its own; the run scope only stops recording what each test executed. `TUIST_TEST_COVERAGE` (`1`/`0`) turns coverage on or off and `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) sets its scope for one run, whatever the configuration says, so your CI can record on the default branch only:

| What the run does | Command |
| --- | --- |
| Runs every test and records what each executed (default branch) | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --no-selective-testing --workspace` |
| Runs every test and reports coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --no-selective-testing --workspace` |
| Selects, reports coverage and records what each test executed | `TUIST_TEST_COVERAGE_SCOPE=test tuist cargo test --workspace` |
| Selects and reports coverage | `TUIST_TEST_COVERAGE_SCOPE=run tuist cargo test --workspace` |
| Selects, without coverage | `TUIST_TEST_COVERAGE=0 tuist cargo test --workspace` |

The commands assume coverage is on in your configuration (`upload = true`); `TUIST_TEST_COVERAGE=1` turns it on for a run when it isn't.

A run that selects without recording says so in its output. It doesn't refresh what Tuist selects by: a test it passes is decided again from the same records next time, and a test added since the last recording run always runs. A run without coverage also leaves no trace for later selections when a test fails. Keep recording runs on your default branch: they refresh the records and catch what a selection missed.

## How it works {#how-it-works}

`tuist cargo test` runs your test binaries through a test runner of its own. With coverage on, or when selection skips some of a binary's tests, it runs each test of that binary in a process of its own, so the coverage it records belongs to that one test. Before running them, it asks Tuist which tests your change can affect, and prints what it decided:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 test binaries: store, store::integration
```

- Tests Tuist didn't select are reported as filtered out, the way Cargo reports tests a name filter left out. The list of skipped tests never goes on Cargo's command line, however long it is.
- New tests, tests that failed last time, tests in a changed test file, and tests without recorded coverage always run.
- Doctests always run: they record no coverage, so Tuist can't tell what they depend on.
- Your test name filters, `--skip`, `--ignored` and `--include-ignored` apply first, as in Cargo. Exit codes, output order and fail-fast behave as with `cargo test`.
- Selection compares against runs of the same target triple. Runs labelled with `TUIST_SCHEME` compare against runs with the same label.
- With <.localized_link href="/guides/features/test-sharding/rust">test sharding</.localized_link>, the planning command (`tuist cargo test --no-run --shard-*`) selects once and plans only the test targets with something selected, and every shard skips the rest.
- <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">Quarantined tests</.localized_link> keep being muted or skipped as before.

Sometimes coverage isn't applied: every test runs, and a warning at the end of the run says why. That happens without a recent baseline, when a file that can affect any test changed, such as a `Cargo.toml`, `Cargo.lock`, a build script or one of your [tracked files](#tracked-files), or when Tuist doesn't have the files of the checked-out commit or the baseline to compare them (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Coverage-based test selection not applied: tracked_file_changed (Cargo.lock). Every test ran.
```

Uncommitted changes in your checkout count as changes too, and when they make every test run, the warning lists up to five of them. A changed file that no test's coverage includes and no pattern tracks selects no tests. Selection never fails your run: if Tuist can't be reached, every test runs, with a warning.

A test run's **Selective Testing** tab on the dashboard shows each test's decision and why, and the changed files.

> [!NOTE]
> **Limitations**
>
> - Selection applies only to commands whose test output Tuist can read: quiet (`-q`), verbose (`-v`), alternate formats (`--format json`, `--message-format`), uncaptured output (`--nocapture`, `--show-output`) and options of the test harness other than filters, `--skip`, `--exact`, `--ignored`, `--include-ignored`, `--test-threads` and `--color` run every test. A target with a custom test harness (`harness = false`) always runs whole.
> - A target runner of your own, set in a Cargo configuration file (`target.<triple>.runner`) or through `CARGO_TARGET_<TRIPLE>_RUNNER`, takes the place of Tuist's, and every test runs.
> - Each test runs in a process of its own when coverage is on or selection skips some of its binary's tests, as it would with `--exact` per test. A test that relies on state another test of the same binary left in its process, such as a static counter, behaves as if it ran alone.
> - Coverage only sees the code a test executes, including programs it starts from your package, such as `CARGO_BIN_EXE_<name>`. A test whose real inputs are fixtures, resources, the network or the environment can break without any covered code changing, which is why full runs on your default branch matter.

> [!TIP]
> **Test coverage**
>
> A selective run's coverage report leaves out the tests it skipped. Tuist's <.localized_link href="/guides/features/test-code-coverage/rust">code coverage</.localized_link> carries their coverage forward from an earlier run instead, so the figure for the commit stays whole.
