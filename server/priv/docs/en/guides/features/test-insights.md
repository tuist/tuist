---
{
  "title": "Test Insights",
  "titleTemplate": ":title · Features · Guides · Tuist",
  "description": "Identify flaky and slow tests in Xcode, Gradle, Bazel, Elixir, Rust, and Struo projects with Tuist Test Insights."
}
---
# Test Insights {#test-insights}

Use Test Insights to monitor your test suite's health by identifying slow tests, tracking flaky tests, and quickly understanding failed CI runs. It currently supports Xcode, Gradle, Bazel, Elixir, Rust, and Struo. Available results and timings depend on your runner. To follow which code your tests execute on supported build systems, see <.localized_link href="/guides/features/test-code-coverage">Code Coverage</.localized_link>. For guidance on [slow tests](https://tuist.dev/solutions/slow-tests) and [flaky tests](https://tuist.dev/solutions/flaky-tests), see the solution guides.

Use <.localized_link href="/guides/features/automations">Automations</.localized_link> to notify your team about failed test runs, flag slow tests or quarantine flaky ones.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Track Xcode test analytics using scheme post-actions and the Tuist CLI."
    link="/guides/features/test-insights/xcode"
/>
  <.home_card
    title="Gradle"
    details="Track Gradle test analytics with the Tuist Gradle plugin."
    link="/guides/features/test-insights/gradle"
/>
  <.home_card
    title="Bazel"
    details="Track Bazel test analytics by running tests through tuist bazel test."
    link="/guides/features/test-insights/bazel"
/>
  <.home_card
    title="Elixir"
    details="Track the tests of your Elixir project with the Tuist Hex package."
    link="/guides/features/test-insights/elixir"
/>
  <.home_card
    title="Rust"
    details="Track Cargo test outcomes, suite durations, and doctests with your usual test command."
    link="/guides/features/test-insights/rust"
/>
  <.home_card
    title="Struo"
    details="Track reported test targets, suites, cases, failures, and retry attempts through Struo's native integration."
    link="/guides/features/test-insights/struo"
/>
</.home_cards>
