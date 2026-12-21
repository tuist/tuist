---
{
  "title": "Struo",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the Struo tests your change can't affect, using the per-test code coverage of earlier runs."
}
---
# Selective testing for Struo {#selective-testing-for-struo}

Struo already selects tests from its build graph: a change runs the test targets that depend on it. With Tuist, `struo test --coverage-selection` narrows that further. It asks Tuist which of each selected target's tests the change since a recent full run can reach, from the code coverage each test recorded, and runs only those.

## Requirements {#requirements}

- <.localized_link href="/guides/features/test-code-coverage/struo">Code coverage</.localized_link> turned on for the test targets you want to narrow (`coverage_per_test = true`)
- Test targets whose runner accepts one exact test at a time, which every target kind that supports per-test coverage does
- Your workspace in a Git repository with an `origin` remote, and Struo run from the workspace root on a clean checkout. The workspace can be a subdirectory of the repository, such as one product of a monorepo
- **Full test runs, often enough.** A run of every test becomes a baseline, and a selective run compares against the nearest one in its commit's history, running every graph-selected test without one. With Struo 4.1.0 or later, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide which CI runs those are: by default, every run on your default branch. With an earlier version, run them yourself with `--coverage-report`, as below.

## Setup {#setup}

Run the same command on every branch:

```sh
struo test --all --coverage-selection
```

Your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide whether each run narrows its targets or runs each of them whole, and whether it records what each test executed, which makes the run a baseline.

With a Struo earlier than 4.1.0, record a full run on your default branch yourself, and select on every other commit:

```sh
# Default branch: run every test and record a baseline
struo test --all --coverage-report

# Pull requests and other branches: run only the affected tests
struo test --all --coverage-selection
```

> [!WARNING]
> **`--coverage-report` overrides the branch rules**
>
> A `--coverage-report` run always runs every test and records a baseline, whatever your project's branch rules say. Use it with an earlier Struo, which ignores the rules, or to make one job behave differently on purpose.

With `--all`, the change is everything since the baseline: Struo selects targets from its graph, then asks Tuist about the tests of each one. With `--changed-path`, the paths you pass must be that whole change, since Struo checks them against its own diff:

```sh
struo test --changed-path crates/core/src/palette.rs --coverage-selection
```

A target without `coverage_per_test` isn't narrowed: when the graph selects it, it runs whole, as it always does.

### Portable plans {#portable-plans}

To decide on one machine and run elsewhere, export a plan instead. A portable plan only removes whole targets, since its scopes must cover each target's complete discovery:

```sh
struo query test-plan --changed-path lib/source.go --coverage-selection --format json > plan.json
struo test --plan plan.json
```

Keep plan files outside tracked inputs or in a gitignored directory. Add `--shards <count>` to plan a <.localized_link href="/guides/features/test-sharding/struo">hosted sharded run</.localized_link> of only the targets with something left to run.

## How it works {#how-it-works}

Before it decides, Struo uploads the commits Tuist doesn't have yet, the checked-out branch's head and the commit's files, as Git's raw diff from a commit Tuist already knows. Tuist then finds the nearest baseline in the commit's history, diffs the two commits itself and decides each target. Because the diff happens on Tuist, a shallow clone works as long as Tuist has seen the history. Struo prints what it decided on standard error:

```text
Struo: coverage-based test selection: 5 of 231 tests selected, 226 skipped
```

- **Exact batches.** Struo runs the remaining tests of a target one exact test per batch, and drops a target whose every test was skipped. Its graph selection still decides which targets are candidates.
- **What always runs.** New tests, tests that failed last time, and tests without recorded coverage always run. A changed test file runs the suites whose tests executed it, not its whole target. A Rust test's suite is its module path, as in `tuist cargo test`: `theme::tests::palette` is test `palette` in suite `theme::tests`.
- **Scopes.** Each target is decided against runs of the same scope: its collector, toolchain and test configuration. A change to any of them starts from scratch, but editing your sources or adding tests doesn't.
- **Reporting.** Each decided target is reported as its own test run, linked to its decision, so a run's **Selective Testing** tab shows each test's decision and why, and the project's **Test Selection** page shows the skip rate over time. A target skipped whole is reported as a run without tests.

Sometimes coverage isn't applied: the target's graph-selected tests all run, and Struo says why. That happens without a recent baseline, when a tracked file changed, or when Tuist doesn't have the files of the checked-out commit or the baseline to compare them (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Struo: coverage-based test selection not applied to cargo_core_unit_tests: tracked_file_changed (Cargo.lock)
```

Selection never fails your run: if Tuist can't be reached or the checkout has uncommitted changes, every graph-selected test runs, with a warning.

### Tracked files {#tracked-files}

Some files affect tests without showing in coverage. A change to one runs every test of the targets it concerns:

- **Workspace-wide**: the files Struo read to load the graph, such as `struo.toml` files, your Starlark modules and the manifests the target kinds read (for a Cargo workspace, `Cargo.toml` and `Cargo.lock`), and the workspace files a target kind declares, such as `rust-toolchain.toml` and `.cargo/config.toml`.
- **Per target**: the target's inputs outside its `coverage_sources`, such as manifests, data files and Rust files without functions, which coverage records nothing for. A target's test files aren't tracked: each test's coverage names the test files it ran.

To keep a file from making every test run, move it out of the target's inputs or into its `coverage_sources`, or exclude it in the root `struo.toml`. The same table adds files of your own:

```toml
[test_selection]
# Changing these runs every test, on top of the files Struo tracks.
# A leading "!" excludes files, Struo's included.
tracked_files = ["crates/core/migrations/**", "!docs/**"]
```

Patterns are relative to the workspace root and use `*`, `**`, `?` and `[...]`. In a workspace below the repository root, Struo prefixes them with the workspace's directory, so Tuist matches them against the repository's paths.

### Coverage paths {#coverage-paths}

In a repository that holds more than one product, `[coverage] paths` in the root `struo.toml` limits selection to the files that concern this workspace. A changed file outside them selects no test and never matches a tracked file, so editing another product's `mise.toml` doesn't make your tests run:

```toml
[coverage]
paths = ["crates/**", "Cargo.toml", "Cargo.lock", "!crates/*/tests/fixtures/**"]
```

A leading `!` excludes, and excludes win. Without `paths`, every file of the repository counts. The same patterns limit the files stored with your <.localized_link href="/guides/features/test-code-coverage/struo">code coverage</.localized_link>.

Tuist takes at most 1,000 patterns for each list in a run. For tracked files, that count includes the target inputs Struo adds. When a list reaches 1,000, Struo prints a warning, keeps your configured patterns first, and drops the rest; the run's **Config** tab shows the same warning. Changes to the files the dropped patterns matched no longer make every test run.

> [!NOTE]
> **Limitations**
>
> - Selection is approximate. Coverage only sees the code a test executes: a test whose real inputs are fixtures, resources, the network or the environment can break without any covered code changing, which is why full runs on your default branch matter.
> - A Rust test file only reaches a test's evidence through code the test ran. A test file holding only constants or `mod` declarations reaches none, so a change to it selects nothing; track it with `[test_selection] tracked_files` if it matters.
> - Each test runs in a process of its own, as with an exact filter per test. A test that relies on state another test left in its process behaves as if it ran alone.
> - A selective run never becomes a baseline and reports no coverage of its own. Tuist's <.localized_link href="/guides/features/test-code-coverage/struo">code coverage</.localized_link> carries the skipped tests' coverage forward from the baseline, so the commit's figure stays whole.
> - **Est. time saved** on the Test Selection page stays at zero for Struo runs, which don't report per-test durations yet.
