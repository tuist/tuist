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

Patch coverage needs no extra setup: Tuist works out the changed lines from the commits it already knows and GitHub's comparison of the two commits. It is measured against the commit the pull request branched from, so commits merged into the base branch afterwards don't count as changes. Only the tests that ran at the commit count toward changed lines: coverage carried from tests that selective testing skipped applies only to files the pull request didn't change.
