---
{
  "title": "Struo Code Coverage",
  "titleTemplate": ":title · Code Coverage · Features · Guides · Tuist",
  "description": "Upload the line coverage of your Struo test targets, with which code each test executed, and follow it per file, per target and per commit."
}
---
# Struo code coverage {#struo-code-coverage}

Code coverage tells you which lines of your code your tests executed. Struo measures each test of a target in isolation, uploads the coverage of every target it ran, and Tuist folds the runs of a commit into one figure, for the project, each target and each file. The dashboard's **Code Coverage** page shows it per commit and as a trend for each branch.

> [!IMPORTANT]
> **Requirements**
>
> - Complete <.localized_link href="/guides/get-started/struo-project">Get started with Struo</.localized_link>, with a Tuist project in `[infrastructures]`
> - Struo 4.2.0 or later. A workspace with several hundred dependencies may need 4.3.0: earlier versions can stop `struo test --all` with `internal test snapshot exceeds size limit`
> - A test target kind that supports per-test coverage (see [supported targets](#supported-targets))
> - Your workspace in a Git repository with an `origin` remote, and Struo run from the workspace root, which can be a subdirectory of the repository

## Setup {#setup}

### Turn coverage on for a target {#turn-coverage-on}

Set `coverage_per_test = true` on the test targets you want to measure, and list the product sources their coverage counts in `coverage_sources`:

```toml
[[target]]
name = "Crates"
kind = "cargo_workspace"
srcs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml", "crates/*/src/**/*"]

[target.attrs]
manifest = "Cargo.toml"
lockfile = "Cargo.lock"
coverage_per_test = true
coverage_sources = ["crates/*/src/**/*.rs"]
```

Workspace kinds such as Cargo, SwiftPM, Xcode, Nx and Turborepo forward the opt-in to the test targets they generate. A Cargo workspace forwards to each generated test only the `coverage_sources` its test binary compiles, so one list can describe the whole workspace.

`coverage_sources` is the universe a target's coverage is measured against: files outside it are never uploaded and never let selection skip a test. Leave test code out of it.

To keep the files of other products in the same repository out of the stored coverage, list this workspace's files under `[coverage] paths` in the root `struo.toml`. Patterns are relative to the workspace root, and a leading `!` excludes. Tuist names files from the repository root, so a workspace in `luft/` reports `luft/crates/core/src/lib.rs`:

```toml
[coverage]
paths = ["crates/**", "!crates/*/tests/fixtures/**"]
```

### Report a full run {#report-a-full-run}

Run every test and report its coverage:

```sh
struo test --all --coverage-report
```

Struo runs each test of a measured target in a process of its own, collects its coverage with the target's native collector, and publishes one run per target to Tuist with its coverage and the code each test executed. With `--all`, it then marks the commit's coverage complete, as `tuist coverage complete` does for the other build systems, so the commit appears on the **Code Coverage** page. Your tests' output and exit code don't change; a reporting problem prints a warning and never fails the run.

Run it on every commit of your default branch. These full runs are also the baselines <.localized_link href="/guides/features/selective-testing/struo">coverage-based test selection</.localized_link> compares against.

## Supported targets {#supported-targets}

`coverage_per_test` is available on Go, pytest, RSpec, Minitest, Jest, Vitest, Rust libtest, JVM and Android host tests, ExUnit, CTest, Zig, Bazel, ShellSpec and Apple host test bundles. Each kind's reference in [Struo's documentation](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-code-coverage#coverage-assisted-selection) lists its collector and prerequisites. Rust tests, for example, need the toolchain's `llvm-tools` component and, on Linux, `strace`.

## How it works {#how-it-works}

### What Tuist stores {#what-tuist-stores}

- **Targets.** Each Struo test target is a target on the dashboard, with its own coverage. Its run's scheme is a versioned scope (`struo.coverage.v2.<digest>`) that identifies the target's collector and configuration, so runs only compare with runs measured the same way.
- **Lines.** Each file's executable lines and how many times each ran, with the file's Git blob at the measured commit.
- **Functions.** For LLVM-based collectors (Rust), each file's functions with their first line, call count and covered lines. Names are demangled and a generic function counts once however many types it was instantiated with, as in `tuist cargo test`. A function no test called still appears, at 0%.
- **Per-test evidence.** Which files each test executed, which <.localized_link href="/guides/features/selective-testing/struo">test selection</.localized_link> decides from. For Rust, that includes the test files it ran (`tests.rs`, `src/**/tests/`, `tests/`, `benches/`, `examples/`). They're stored as test code, without lines, and left out of the coverage figures, as `tuist cargo test` does.

Large reports go to object storage: coverage or evidence above the server's inline threshold is uploaded compressed to a URL Tuist signs, and the run names the upload instead of carrying it.

### Git history {#git-history}

Each reporting run uploads the commits within Tuist's history window, the checked-out branch's head and the commit's files. The files go as Git's raw diff from a commit Tuist already knows, or as the whole tree for the first commit, so a commit costs a few kilobytes. This is what places the commit on its branch and lets Tuist compare commits for selection.

### When coverage isn't reported {#when-coverage-isnt-reported}

Struo reports coverage only from runs that measured whole targets on a clean commit:

- **Failed tests.** A run with failures doesn't publish coverage.
- **Uncommitted changes.** A checkout with uncommitted changes to tracked files measured code that isn't the commit's, so nothing is reported.
- **Partial runs.** A run narrowed to some tests reports nothing for the targets it narrowed.
- **Selective runs.** `--coverage-selection` runs report their tests and decision, but no coverage: Tuist carries the coverage of the tests they skipped forward from the baseline.

A test that is ignored, or that starts processes Struo can't follow, has no coverage of its own. The rest of its target is still reported, but the lines only that test runs don't count as covered, and <.localized_link href="/guides/features/selective-testing/struo">test selection</.localized_link> always runs it. Struo prints how many tests that applies to. A target where no test could be measured reports nothing.

## Querying coverage {#querying}

The dashboard's **Code Coverage** page shows each commit's figure, its targets and its files, with the functions each file holds. The same data is available to agents through the <.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol server</.localized_link>.
