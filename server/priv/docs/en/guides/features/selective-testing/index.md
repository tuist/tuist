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
