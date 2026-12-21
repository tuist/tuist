---
{
  "title": "Elixir",
  "titleTemplate": ":title · Selective testing · Features · Guides · Tuist",
  "description": "Skip the tests your change can't affect in an Elixir project, using the code each test executed on earlier mix test --cover runs."
}
---
# Selective testing for Elixir {#selective-testing-for-elixir}

The Hex package can skip the tests your change can't affect. Before `mix test` runs, it asks Tuist which tests the change since a recent full run can reach, from the code each test executed on earlier runs, and runs only those.

## Requirements {#requirements}

- The <.localized_link href="/guides/get-started/elixir-project">shared Elixir setup</.localized_link>, which routes `mix test` through the package
- <.localized_link href="/guides/features/test-code-coverage/elixir">Code coverage</.localized_link> on your CI runs, with `--cover` or `coverage: [enabled: true]`: the runs that run every test also record which code each test executed, which is what every run selects by
- Your project in a Git repository
- **Full test runs, often enough.** A run of every test becomes a baseline, and a selective run compares against a recent one in its commit's history. With the Hex package 1.8.0 or later, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide which CI runs those are: by default, every run on your default branch. With an earlier version, set them up yourself as [Running every test yourself](#running-every-test-yourself) describes.

## Setup {#setup}

Set the coverage strategy and turn coverage on in the `tuist` options of your `mix.exs`:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true]
    ]
  ]
end
```

Then run your tests:

```sh
mix test
```

A local `mix test` runs every test, as it would without Tuist. To select locally too, set `local: true`:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, local: true],
      coverage: [enabled: true]
    ]
  ]
end
```

`TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` turns local selection on for one run, and `TUIST_TEST_SELECTIVE_TESTING_LOCAL=0` turns it off, whatever the project says. A run that skips tests says how many in its output.

### Branch rules on CI {#branch-rules-on-ci}

On CI, your project's <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> decide whether each run selects or runs every test, and whether it records what each test executed, so the same `mix test` works on every branch. By default, runs on your default branch run every test and record what each executed when that evidence needs refreshing, and every other branch selects. Change the rules in **Project settings → Test selection** on the dashboard. <.localized_link href="/guides/features/selective-testing#branch-rules">Branch rules</.localized_link> has examples for a team that pushes straight to the default branch, release branches and merge queues.

The rules need the Hex package 1.8.0 or later. With an earlier version, every run on CI selects, so run every test yourself as [Running every test yourself](#running-every-test-yourself) describes.

### Tracked files {#tracked-files}

Some files affect tests without showing in coverage, such as fixtures a test reads. A change to a tracked file runs every test. Tuist tracks these by default, at any depth of the repository:

- `mix.exs` and `mix.lock`
- `config/**` and `test_helper.exs`
- `priv/repo/migrations/**`, since a migration changes the schema every database test runs against
- `.tool-versions`, `mise.toml` and `.mise.toml`

Add your own in `tracked_files`, as globs relative to your `mix.exs`. A pattern that starts with `!` leaves files out, including ones Tuist tracks by default:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage, tracked_files: ["test/fixtures/**", "!config/dev.exs"]],
      coverage: [enabled: true]
    ]
  ]
end
```

> [!NOTE]
> **Defaults match anywhere, your patterns match in your project**
>
> - **Tuist's defaults** match at any depth of the repository: `**/mix.lock` matches the `mix.lock` of your project, of any directory above it and of every other project in the repository.
> - **Your patterns**, exclusions included, are relative to the directory of your `mix.exs`. In a project at `server/`, `test/fixtures/**` tracks `server/test/fixtures/**`, and `!**/mise.toml` stops tracking the `mise.toml` files under `server/` only.
>
> So an exclusion can't stop another project's files from matching a default. Use [coverage paths](#monorepos) for that.

### Monorepos {#monorepos}

The default tracked files match at any depth, so in a repository that holds other projects, a change to another project's `mix.lock` or `mise.toml` runs every one of your tests. Name the files that belong to your project with <.localized_link href="/guides/features/test-code-coverage/elixir#coverage-paths">coverage paths</.localized_link>:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, paths: ["**", "../shared/**"]]
    ]
  ]
end
```

Tuist applies them in two steps:

1. **Paths first.** The changed files outside your paths are dropped: they select no test and never run every test.
2. **Tracked files on what's left.** Tracked-file patterns, Tuist's defaults included, are matched against the changed files that remain.

`paths` doesn't turn any default off; it decides which files the defaults see. For a project in `server/` with `paths: ["**"]`, a change to `atlas/mise.toml` is dropped in the first step, while a change to `server/mise.toml` still matches the default `**/mise.toml` and runs every test. To stop tracking one of your own files, add a `!` pattern to [`tracked_files`](#tracked-files).

The `lib` and `priv` directories of your path dependencies inside the repository are added to your paths for you. A test that runs code outside your paths isn't selected when that code changes, so list the shared code your tests run. Without `paths`, the whole repository counts.

### Running every test yourself {#running-every-test-yourself}

> [!WARNING]
> **These settings override the branch rules**
>
> `TUIST_TEST_SELECTIVE_TESTING=0`, `--no-selective-testing`, `TUIST_TEST_COVERAGE_SCOPE` and a `scope` in `coverage` win over what your project's branch rules decide. Use them with a Hex package earlier than 1.8.0, which ignores the rules, or to make one job behave differently on purpose.

Turn selection off for the runs that should execute every test, such as your default branch's CI job, with `TUIST_TEST_SELECTIVE_TESTING=0`.

#### Recording what each test executed {#recording-what-each-test-executed}

Tuist selects by which code each test executed, which only runs with coverage scoped to tests record. Without a scope of your own, the branch rules choose it. With an earlier Hex package, coverage is scoped to tests by default when the coverage strategy is set, even on runs that turn selection off. Scope it to the run to report the run's coverage alone:

```elixir
def project do
  [
    tuist: [
      selective_testing: [strategy: :coverage],
      coverage: [enabled: true, scope: :run]
    ]
  ]
end
```

Recording runs your test modules one at a time, so a run that records takes longer unless you shard it; a run scoped to the run keeps your suite's concurrency. `TUIST_TEST_COVERAGE` (`1`/`0`) turns coverage on or off and `TUIST_TEST_COVERAGE_SCOPE` (`test`/`run`) sets its scope for one run, whatever the configuration says, so your CI can record on the default branch only:

| What the run does | Command |
| --- | --- |
| Runs every test and records what each executed (default branch) | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Runs every test and reports coverage | `TUIST_TEST_SELECTIVE_TESTING=0 TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Selects, reports coverage and records what each test executed | `TUIST_TEST_COVERAGE_SCOPE=test mix test` |
| Selects and reports coverage | `TUIST_TEST_COVERAGE_SCOPE=run mix test` |
| Selects, without coverage | `TUIST_TEST_COVERAGE=0 mix test` |

The commands assume coverage is on in your configuration (`coverage: [enabled: true]`, or pass `--cover`); an explicit `--cover` always collects coverage.

A run that selects without recording says so in its output. It doesn't refresh what Tuist selects by: a test it passes is decided again from the same records next time, and a test added since the last recording run always runs. A run without coverage also leaves no trace for later selections when a test fails. Keep recording runs on your default branch: they refresh the records and catch what a selection missed.

## How it works {#how-it-works}

Every `mix test` run asks Tuist which tests your change can affect before it runs them, and prints what it decided:

```text
Tuist: coverage-based test selection: 12 of 340 tests selected, 328 skipped
  Nothing selected in 2 modules: MyApp.BillingTest, MyApp.MailerTest
```

- Test modules with no selected test are left out of the run. Inside the other modules, the tests Tuist didn't select are left out with filters.
- New tests, tests that failed last time, tests in a changed test file, and tests without recorded coverage always run.
- With <.localized_link href="/guides/features/test-sharding/elixir">test sharding</.localized_link>, `mix tuist.test.build` selects once and plans only the selected tests, and every shard runs only those.
- Quarantined tests keep being skipped as before.
- Umbrella roots aren't selected: run selection inside each application.

Sometimes coverage isn't applied, and the output says why: every test runs. That happens without a recent baseline, when one of your [tracked files](#tracked-files) changed, or when Tuist doesn't have the files of the checked-out commit or the baseline to compare them (`commit_files_pending`, `commit_files_unavailable`, `diff_unavailable`):

```text
Tuist: coverage-based test selection not applied: tracked_file_changed (mix.lock), so every test runs.
```

A changed file that no test's coverage includes and no pattern tracks selects no tests. Selection never fails your run: if Tuist can't be reached, every test runs, with a warning.

A test run's **Selective Testing** tab on the dashboard shows each test's decision and why, the changed files, and in its **Config** tab every tracked-file pattern the run used.

> [!NOTE]
> **Limitations**
>
> Coverage only sees the code a test executes: a test whose real inputs are fixtures, the database, the network or the environment can break without any covered code changing, which is why full runs on your default branch matter.

> [!TIP]
> **Test coverage**
>
> A selective run leaves out the tests it skipped. Tuist's <.localized_link href="/guides/features/test-code-coverage/elixir">code coverage</.localized_link> carries their coverage forward from an earlier run instead, so the figure for the commit stays whole.
