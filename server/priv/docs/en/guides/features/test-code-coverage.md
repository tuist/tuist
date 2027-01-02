---
{
  "title": "Code Coverage",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Track the line coverage of every file and commit from your test runs."
}
---
# Code Coverage {#code-coverage}

Code coverage tells you which lines of your code your tests executed. Tuist uploads the coverage of every test run and folds the runs of a commit into one figure, per file and for the whole project, so you can follow it on the dashboard commit after commit.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Upload the code coverage of Xcode projects tested with tuist xcodebuild test."
    link="/guides/features/test-code-coverage/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Measure code coverage in Tuist generated projects with tuist test, the binary cache, and selective testing."
    link="/guides/features/test-code-coverage/generated-xcode-project"
/>
  <.home_card
    title="Elixir"
    details="Upload the line coverage of Elixir projects tested with mix test --cover."
    link="/guides/features/test-code-coverage/elixir"
/>
  <.home_card
    title="Rust"
    details="Upload the line coverage of Rust projects tested with cargo test."
    link="/guides/features/test-code-coverage/rust"
/>
  <.home_card
    title="Gradle"
    details="Upload the code coverage of Gradle projects, with which files each test executed."
    link="/guides/features/test-code-coverage/gradle"
/>
  <.home_card
    title="Struo"
    details="Upload the per-test line coverage of Struo test targets with struo test --coverage-report."
    link="/guides/features/test-code-coverage/struo"
/>
</.home_cards>

## Branches {#branches}

The **Code Coverage** page opens on your default branch. Its branch dropdown also lists the branches with coverage that never had a pull request, and your project's long-lived branches, whether or not they have one.

To keep a branch in the list, such as a release branch you open pull requests from, add it in **Project settings → Test selection → Long-lived branches**, by name (`develop`) or with a pattern (`release/**`). Patterns match branches as <.localized_link href="/guides/features/selective-testing#branch-rules">branch rules</.localized_link> do: `*` and `?` stay between slashes and `**` crosses them.

The dropdown lists up to 100 branches: the default branch, then the long-lived ones, then the others, each group the most recently measured first. Coverage on every other branch is still collected and shows on its commits and pull requests.

## Pull request comments {#pull-request-comments}

When a project is connected to <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, Tuist's run report comment on a pull request has a Coverage section. It appears once every test run of the pull request's latest commit has reported and your pipeline signals completion, for example with `tuist coverage complete` or `mix tuist.coverage.complete`, as each build system's guide describes. Until then, the section says coverage is still being collected.

![The Coverage section of a pull request comment, showing total and patch coverage and the changed lines no test covers](/images/guides/features/test-code-coverage/pull-request-patch-coverage.png)

The section shows:

- **Total**: the project's coverage at the commit and its change from the pull request's base commit. If the base commit has no complete coverage, Tuist compares with the nearest commit before it on the base branch that has, and says which one.
- **Patch**: the coverage of the lines the pull request adds or modifies. Only executable code counts: comments, blank lines and removed lines are left out. When no changed line is executable, the row says so.
- **Modules**: each module's coverage, its change, and its share of the changed lines, for projects with more than one module. A file compiled into several modules counts toward each.
- **Changed lines no test covers**: each changed file with uncovered changed lines and the line numbers to look at.
- **Files whose coverage changed most**: files whose coverage moved, including files the pull request didn't touch.

Patch coverage needs no extra setup: Tuist works out the changed lines from the commits it already knows and GitHub's comparison of the two commits. It is measured against the commit the pull request branched from, so commits merged into the base branch afterwards don't count as changes. When selective testing skips tests an earlier push of the pull request ran, the changed lines those tests cover still count as covered.

## Coverage Gate Rules {#coverage-gate-rules}

Coverage gate rules turn those figures into a `tuist/coverage` check on each pull request, which you can make a [required status check](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging) in GitHub. Turn on **Code coverage gate** in **Project settings → Code coverage**, then set the rules. A project with it off, or without rules, gets no check. The check is only available for repositories on GitHub.

Each rule applies to **the project** or to **one module**, by its name as shown in Code Coverage, in upper or lower case. An Xcode module's name works with or without its extension, so a rule for `Core` covers `Core.framework`. The project and each module can have one rule. A rule checks any of these:

| Check | What it compares |
| --- | --- |
| **Minimum coverage** | The coverage of the project or the module |
| **Coverage drop** | The percentage points the project or the module lost from the base commit |
| **Minimum patch coverage** | The coverage of the lines the pull request changes there |

Patch coverage is skipped when the pull request changes fewer executable lines there than the minimum size you set, so one uncovered line in a tiny change doesn't fail it.

Each check has a value that fails the pull request and one that only warns, and you can leave either empty. A warning doesn't block the merge. For example, a project rule with a minimum that fails below 75% and warns below 90%, and a drop that warns above 0 points, blocks only pull requests that leave the project under 75%.

A module's rule applies when the pull request touches the module, which means it changes one of the module's files. When the pull request changes tests, the modules whose coverage moved are touched too, so deleting tests is checked. Modules without a rule are never checked on their own. If the check says the commit has no coverage for a module, compare the name in the rule with the one in Code Coverage.

Turning **Code coverage gate** off keeps your rules for later. If the check is required in GitHub, remove that requirement first: a required check that never reports blocks the merge.

The check reports once your pipeline signals completion, as the comment does, or after two hours without new reports if it never does. When a rule can't be decided, for example because the commit's coverage is incomplete or no base commit has complete coverage, the check says so and doesn't block the merge. The same happens when the pipeline signals completion and no test run reported coverage.

To merge despite a failed rule, press **Accept** on the check in GitHub. Anyone with write access to the repository can, or only the GitHub users you select in the settings. It applies to that commit: the next push is checked again.

When several Tuist projects are connected to one repository, the first to set up its gate reports as `tuist/coverage` and the others as `tuist/coverage (project)`. The settings page shows the name to require.

In a private repository, the check and patch coverage need the Tuist GitHub App to have read-only access to **Contents**. If the App was installed before it asked for that permission, an owner of the GitHub organization has to accept it in the App's installation settings. While the gate is on, the settings page warns you when it is missing. Once it's accepted, the next commit gets the check.
