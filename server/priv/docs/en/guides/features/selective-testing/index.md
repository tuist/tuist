---
{
  "title": "Selective testing",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Run only the tests affected by your latest changes with Tuist Selective Testing, so continuous integration lands feedback in seconds."
}
---
# Selective testing {#selective-testing}

As projects grow, running every test on every push stops being viable. Tuist Selective Testing runs only the tests your change can affect, so continuous integration lands feedback in seconds. For other ways to cut test time, such as sharding and fixing slow tests, see [Slow tests](https://tuist.dev/solutions/slow-tests).

Tuist decides what a change can affect in one of two ways:

- **By hashing.** In generated Xcode projects, Tuist hashes each test target and its dependencies with our <.localized_link href="/guides/features/projects/hashing">hashing algorithm</.localized_link>, and skips the targets whose hash already passed.
- **By coverage.** Tuist records which files each test executed on earlier runs, and runs only the tests whose code the change since a recent full run touched. A changed file no test executed, such as a README, selects no test.

<.home_cards>
  <.home_card
    title="Xcode projects"
    details="Select tests by coverage in Xcode projects Tuist doesn't generate, with tuist xcodebuild test."
    link="/guides/features/selective-testing/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Skip test targets whose hash already passed, or select tests by coverage, in Tuist generated projects with tuist test."
    link="/guides/features/selective-testing/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Run only the tests a change can affect in Elixir projects tested with mix test --cover."
    link="/guides/features/selective-testing/elixir"
/>
  <.home_card
    title="Gradle"
    details="Skip the tests a change can't affect in Gradle projects, with the coverage each test recorded."
    link="/guides/features/selective-testing/gradle"
/>
  <.home_card
    title="Rust"
    details="Skip the Cargo tests a change can't affect, with the coverage each test recorded under tuist cargo test."
    link="/guides/features/selective-testing/rust"
/>
  <.home_card
    title="Struo"
    details="Narrow Struo's graph-selected tests to the ones a change can affect, with struo test --coverage-selection."
    link="/guides/features/selective-testing/struo"
/>
</.home_cards>

## Branch rules {#branch-rules}

Coverage-based selection needs full runs: a run of every test becomes the baseline that later runs compare against, and it records what each test executed. Branch rules let Tuist decide, on every CI run, whether the run selects tests or runs all of them and records that evidence. You set them once per project, in **Project settings → Test selection** on the dashboard, and your CI runs the same command on every branch.

> [!IMPORTANT]
> **Branch rules need a recent client**
>
> Runs follow the project's branch rules from these versions:
>
> | Client | Version |
> | --- | --- |
> | Tuist CLI (`tuist test`, `tuist xcodebuild test`, `tuist cargo test`) | 4.221.0-rc.1 or later |
> | Hex package (`tuist_ex`) | 1.8.0 or later |
> | Gradle plugin | 0.33.0 or later |
> | Struo | 4.1.0 or later |
>
> In Xcode projects, Swift Testing suites record what each test executed with the `.coverageAttribution` trait of TestCoverageAttribution 0.6.0 or later. An older client doesn't fully follow the rules: it ignores the coverage level they choose and, in a generated Xcode project, keeps skipping the targets whose hash already passed even when the rules ask for a full run. Such a run's **Selective Testing** tab says "Set to run every test, but skipped unchanged modules". Update the client, or set up full runs yourself as each project type's guide describes under its manual setup.

### How rules decide {#how-rules-decide}

Each rule matches branches by pattern and picks one mode. The first rule that matches a run's branch decides. The last rule, **All other branches**, matches every branch, always stays last and can't be deleted.

| Mode | What the run does |
| --- | --- |
| **Run all tests** | Every test runs, with basic coverage per source file. Nothing is recorded per test. |
| **Run all tests, record evidence when needed** | Every test runs. When the evidence selection uses needs refreshing, the run also records what each test executed. |
| **Select tests** | Only the tests the change can affect run, with basic coverage per source file. |
| **Let Tuist decide** | When the evidence needs refreshing, every test runs and records what it executed. Otherwise only the affected tests run. |

Tuist refreshes evidence when any of these holds for the tests the run covers, such as an Xcode scheme on one platform:

- There is no baseline yet.
- A tracked file changed since the baseline.
- More than 10% of the files the baseline measured changed since it. Files outside them, such as another project's in a monorepo, don't count.
- No run recorded what each test executed in the last 24 hours.
- One changed file was executed by more than 25% of the baseline's tests, so every selective run would run those tests again.

These thresholds are Tuist's. They aren't configurable and can change. Coverage itself follows your project's configuration: the rules only decide whether a run with coverage on records per test or per source file, and a run with coverage off records nothing.

Patterns are globs: `**` crosses slashes, while `*` and `?` stay within one segment of the branch name. Two tokens stand for branches Tuist knows:

- `{default_branch}` is the project's default branch.
- `{long_lived_branches}` is any of the project's long-lived branches.

**Long-lived branches** behave like the default branch for Git history, code coverage and test selection: their runs become baselines and other branches can select against them. The default branch is always one of them.

Type a branch name in **Check a branch** to see which rule decides its runs and what they do.

### Default setup {#default-setup}

Without any change, the default branch runs every test and records evidence when it's needed, and every other branch selects. This fits a team that merges pull requests into one default branch.

![Branch rules with the default branch set to run all tests and record evidence when needed, and every other branch selecting tests](/images/guides/features/selective-testing/branch-rules-default.png)

### A team that pushes straight to the default branch {#push-to-default-branch-setup}

A team that pushes commits straight to the default branch, without pull requests, gets fast feedback there too with **Let Tuist decide**. Most pushes select, and Tuist runs every test and records when the evidence needs refreshing. In a monorepo, commits to other projects of the repository don't count toward the 10% threshold, so they don't trigger full runs.

![Branch rules with the default branch set to let Tuist decide, and every other branch selecting tests](/images/guides/features/selective-testing/branch-rules-push-to-default.png)

### Release branches {#release-branches-setup}

Add `release/**` as a long-lived branch so release branches keep baselines of their own, then point a rule at `{long_lived_branches}`. One rule covers the default branch and every release branch.

![Branch rules with release/** as a long-lived branch, one rule running all tests and recording evidence on every long-lived branch, and Check a branch showing that release/6.2 matches it](/images/guides/features/selective-testing/branch-rules-release-branches.png)

### Merge queue {#merge-queue-setup}

A merge queue tests each change before it lands, so its runs should run every test. Its branches are short-lived, so they don't need to record evidence or become long-lived. For GitHub's merge queue, add a rule for `gh-readonly-queue/**` set to **Run all tests**:

![Branch rules with a gh-readonly-queue/** rule set to run all tests, and Check a branch showing that a merge queue branch matches it](/images/guides/features/selective-testing/branch-rules-merge-queue.png)

### What a run decided {#what-a-run-decided}

A run says in its output when the rules decide it, such as "Every test runs, as the project's branch rules decide for this branch." On the dashboard, a test run's **Selective Testing** tab says what the rules decided and why, below the run's selection figures:

![A test run's Selective Testing tab saying the run ran every test and recorded what each one executed, because a tracked file changed since the baseline, with a View branch rule button](/images/guides/features/selective-testing/run-decision.png)

**View branch rule** opens the tab's **Config** section, which lists the rules as they were when the run asked, with the one that matched its branch marked:

![The Config section of a test run's Selective Testing tab, listing the branch rules with the default branch rule marked as matched](/images/guides/features/selective-testing/run-config.png)

### Overriding the rules {#overriding-the-rules}

> [!WARNING]
> **Explicit settings win over the branch rules**
>
> Turning selection off for a run (`--no-selective-testing` or `TUIST_TEST_SELECTIVE_TESTING=0`) runs every test, whatever the rules say. Setting a coverage scope yourself, with `TUIST_TEST_COVERAGE_SCOPE` or a `scope` in your project's configuration, keeps that scope. Leave both unset to let the rules decide.

Each project type's guide describes these settings, which are also how you set up full runs with a client older than the versions above.
