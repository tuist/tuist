---
title: "Coverage-based test selection: run only affected tests in CI"
category: "product"
tags: ["product", "testing", "ci", "coverage", "test selection", "test impact analysis"]
excerpt: "Tuist now uses per-test code coverage to run only the tests your change affects in CI, for Xcode, Elixir, Gradle, Rust, and Struo projects."
author: pepicrft
cta_title: "Run fewer tests on each push."
live: true
---

In conversations with teams about how they keep their CI bill down, we've been surprised by how many have built their own test selection tools. Over the past few weeks we've been working on an approach that doesn't depend on how you organized your code. It uses the coverage data test runners already produce, and you can now use **coverage-based test selection**, also known as test impact analysis, with Xcode, Elixir, Gradle, Rust, and Struo. In our own CI, it took a typical unit test run from three to five minutes down to **under 40 seconds**.

## Unit tests in under 40 seconds in our own CI

The Tuist CLI is a generated Xcode project split into dozens of modules, so it has used [test selection by module hash](/blog/2025/02/18/selective-testing-for-xcode-projects) for a long time: when a test target and everything it depends on are unchanged since a run that passed, Tuist skips the whole target. For Xcode projects, coverage now runs on top of that. Once hashing has ruled out the modules you didn't touch, Tuist looks at the tests left in the modules you did change and runs only the ones whose coverage includes the files you edited. Over the past week, Tuist skipped about two thirds of the tests in our CI runs: hashing accounted for roughly 45% and coverage for another 20% on top. The difference shows most in our unit tests. When hashing alone decides, a run still executes over 5,000 of them and takes three to five minutes. When coverage narrows what's left, a typical run executes around 450 tests and finishes in **under 40 seconds**.

<img src="/marketing/images/blog/2026/12/17/test-selection/results.svg" alt="Over the last 7 days of Tuist CLI CI runs, module hashing skipped 45% of tests, coverage skipped another 20%, and 35% ran. Unit test runs went from over 5,000 tests in 3 to 5 minutes with module hashing alone to about 450 tests in under 40 seconds with coverage." style="display: block; width: 100%; max-width: 600px; margin: 24px auto;" />

## How teams select tests today

The most common approach is **graph-based selection**. It starts from `git diff`: you work out which modules the changed files belong to, follow the dependency graph to every module that depends on them, and test only those. That's how we built [test selection for generated Xcode projects](/blog/2025/02/18/selective-testing-for-xcode-projects), since we already had the graph to generate the project. It works, but only as far as your code is split into modules: the finer the graph, the more you get to skip. A codebase made of small, well-defined modules is a good thing to aim for, but many don't look like that, some toolchains have no module boundaries to begin with, and a change to a large module still runs every test in it.

Another is **file-access tracing**, which records the files a command reads and writes while it runs and uses that as the map. If each module's tests run as their own command, that gives you a reasonable mapping. Many test suites don't work that way, though. When a single `xcodebuild test` or `mix test` invocation runs everything, the test runner decides what runs, and from the outside all you learn is that one 20-minute command touched thousands of files. Change any of them and the whole command runs again.

Some teams rely on **history-based selection** instead. They track how often changes to a file have made a run fail and skip the checks that rarely catch anything for changes like that. It can save a lot of time, but it's a bet: the skipped tests aren't skipped because the change can't affect them, only because they didn't fail in the past. And then there's **rule-based selection**: static rules like skipping unit tests when a pull request only touches documentation, or running UI tests only at night. They're easy to understand and quick to set up, but someone has to keep them in sync with the code, and they're only as precise as whoever wrote them.

We don't think any one of these works for every codebase. Each toolchain and language draws its build and test boundaries differently: some give you a module graph to follow, some run the whole suite through one command, and some have no modules at all. So we believe the answer is picking the right strategy for each project, and combining several when that helps, based on how the code is built and tested. That's why we built test selection into the platform, and coverage is the first strategy we're adding to it, because it connects a change to individual tests whatever the shape of the codebase.

## How coverage-based test selection works

Most test runners can tell you which lines of your code ran during your tests. That's code coverage, and teams usually collect it to put a single percentage on a dashboard. If you collect it **for each test**, though, it becomes far more useful: you can see that one test went through the pricing code and the receipts code while another one only touched address validation. Put those records together across the whole suite and you get a map that connects every source file to the tests that run it, whichever module or crate those tests live in.

Tuist builds that map from your full runs on `main`. When you push a branch, it looks up the files you changed and runs only the tests the map ties to them, along with any new tests it hasn't seen yet. Every run adds to the map, so it keeps up as your code changes. Some changes don't show up in coverage at all, like bumping a dependency, changing a build setting, or editing a fixture a test reads. Tuist tracks the common ones for each toolchain and lets you add your own, and a change to any of them runs the whole suite rather than risk skipping a test that matters. We're also working on APIs so you can plug your own selection rules into the same decision.

<img src="/marketing/images/blog/2026/12/17/test-selection/coverage-map.svg" alt="Coverage links rounding.rs to the checkout total and receipt tests. Changing it selects both and skips the delivery address test, which only covered address.rs." style="display: block; width: 100%; max-width: 540px; margin: 24px auto;" />

The data behind each selection, from which tests ran and which were skipped to why, is available everywhere Tuist is: the dashboard, the CLI, our [REST API](/api/docs), and [MCP](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp), so your coding agent can dig into it too.

![Test Selection for tuist/server showing how many tests Mix ran and skipped on seven commits to main](/marketing/images/blog/2026/12/17/test-selection/selection.webp)

## Code coverage reports on your pull requests

Once we had [coverage](https://tuist.dev/en/docs/guides/features/test-code-coverage), it felt natural to bring it closer to where developers _still_ spend their time, so Tuist now posts a [coverage report](https://tuist.dev/en/docs/guides/features/test-code-coverage#pull-request-comments) on your pull requests in [GitHub](https://tuist.dev/en/docs/guides/integrations/gitforge/github).

<img src="/marketing/images/blog/2026/12/17/test-selection/github.webp" alt="Example GitHub comment showing 84.3% overall coverage and 40% patch coverage, with lines 11, 14 and 15 of rounding.rs untested" style="display: block; width: 100%; max-width: 620px; margin: 24px auto;" />

You can also use [automations](https://tuist.dev/en/docs/guides/features/automations) to get a Slack notification when tests fail or start taking longer. If CI slows down, the same automation can [trigger your agent through a webhook](https://tuist.dev/en/docs/guides/integrations/webhooks#automation-events) to check whether Tuist is skipping fewer tests and find out why.

## Get started

Each toolchain has [its own setup](https://tuist.dev/en/docs/guides/features/selective-testing): a bit of configuration, plus either a Tuist integration for your test runner or a wrapper around the command you already use to run your tests. Tuist selects tests on your pull requests based on coverage from `main`, so you'll need to keep running the full suite there. Wherever we own the command, you do that with the same `--no-selective-testing` flag. Gradle's built-in `test` task can't take new options, so there you set `TUIST_TEST_SELECTIVE_TESTING=0` instead, and Struo records its full run with `--coverage-report`.

<div id="test-selection-setup" phx-hook="CodeGroup">
<div class="code-group">
<div data-part="header">
<div data-part="tabs" role="tablist" aria-label="Test toolchain">
<button data-part="tab" data-index="0" data-selected="true">Rust</button>
<button data-part="tab" data-index="1">Elixir</button>
<button data-part="tab" data-index="2">Gradle</button>
<button data-part="tab" data-index="3">Xcode</button>
<button data-part="tab" data-index="4">Generated Xcode</button>
<button data-part="tab" data-index="5">Struo</button>
</div>
<button data-part="copy" class="noora-ghost-button" data-variant="secondary" data-size="large" aria-label="Copy code"><span data-part="copy-icon"><Noora.Icon.copy /></span><span data-part="copy-check-icon"><Noora.Icon.check /></span></button>
</div>
<div data-part="panels">
<div data-part="panel" data-index="0" role="tabpanel">
<template data-part="copy-source"># Cargo.toml&#10;[workspace.metadata.tuist.test_insights.coverage]&#10;upload = true&#10;&#10;[workspace.metadata.tuist.selective_testing]&#10;strategy = &quot;coverage&quot;&#10;&#10;# main&#10;tuist cargo test --no-selective-testing --workspace&#10;&#10;# Pull requests&#10;tuist cargo test --workspace</template>

```toml
# Cargo.toml
[workspace.metadata.tuist.test_insights.coverage]
upload = true

[workspace.metadata.tuist.selective_testing]
strategy = "coverage"
```

```bash
# main
tuist cargo test --no-selective-testing --workspace

# Pull requests
tuist cargo test --workspace
```

</div>
<div data-part="panel" data-index="1" role="tabpanel" data-hidden="true">
<template data-part="copy-source"># mix.exs, inside project/0&#10;tuist: [selective_testing: [strategy: :coverage]]&#10;&#10;# main&#10;mix test --no-selective-testing&#10;&#10;# Pull requests&#10;mix test</template>

```elixir
# mix.exs, inside project/0
tuist: [selective_testing: [strategy: :coverage]]
```

```bash
# main
mix test --no-selective-testing

# Pull requests
mix test
```

</div>
<div data-part="panel" data-index="2" role="tabpanel" data-hidden="true">
<template data-part="copy-source">// settings.gradle.kts&#10;tuist &#123;&#10;    coverage &#123; enabled = true &#125;&#10;    selectiveTesting &#123; strategy = &quot;coverage&quot; &#125;&#10;&#125;&#10;&#10;# main&#10;TUIST_TEST_SELECTIVE_TESTING=0 ./gradlew test&#10;&#10;# Pull requests&#10;./gradlew test</template>

```kotlin
// settings.gradle.kts
tuist {
    coverage { enabled = true }
    selectiveTesting { strategy = "coverage" }
}
```

```bash
# main
TUIST_TEST_SELECTIVE_TESTING=0 ./gradlew test

# Pull requests
./gradlew test
```

</div>
<div data-part="panel" data-index="3" role="tabpanel" data-hidden="true">
<template data-part="copy-source">// Tuist.swift&#10;testInsights: .testInsights(&#10;    coverage: .coverage(upload: true),&#10;    selectiveTesting: .selectiveTesting(strategy: .coverage())&#10;)&#10;&#10;# main&#10;tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES&#10;&#10;# Pull requests&#10;tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES</template>

```swift
// Tuist.swift
testInsights: .testInsights(
    coverage: .coverage(upload: true),
    selectiveTesting: .selectiveTesting(strategy: .coverage())
)
```

```bash
# main
tuist xcodebuild test --no-selective-testing -scheme MyScheme -enableCodeCoverage YES

# Pull requests
tuist xcodebuild test -scheme MyScheme -enableCodeCoverage YES
```

</div>
<div data-part="panel" data-index="4" role="tabpanel" data-hidden="true">
<template data-part="copy-source">// Tuist.swift&#10;testInsights: .testInsights(&#10;    coverage: .coverage(upload: true),&#10;    selectiveTesting: .selectiveTesting(strategy: .coverage())&#10;)&#10;&#10;# main&#10;tuist test MyScheme --no-selective-testing&#10;&#10;# Pull requests&#10;tuist test MyScheme</template>

```swift
// Tuist.swift
testInsights: .testInsights(
    coverage: .coverage(upload: true),
    selectiveTesting: .selectiveTesting(strategy: .coverage())
)
```

```bash
# main
tuist test MyScheme --no-selective-testing

# Pull requests
tuist test MyScheme
```

</div>
<div data-part="panel" data-index="5" role="tabpanel" data-hidden="true">
<template data-part="copy-source"># struo.toml, on your test targets&#10;[target.attrs]&#10;coverage_per_test = true&#10;coverage_sources = [&quot;crates/*/src/**/*.rs&quot;]&#10;&#10;# main&#10;struo test --all --coverage-report&#10;&#10;# Pull requests&#10;struo test --all --coverage-selection</template>

```toml
# struo.toml, on your test targets
[target.attrs]
coverage_per_test = true
coverage_sources = ["crates/*/src/**/*.rs"]
```

```bash
# main
struo test --all --coverage-report

# Pull requests
struo test --all --coverage-selection
```

</div>
</div>
</div>
</div>

## How do you decide what to test?

If you've written your own rules for selecting tests, chances are some of them capture things about your project that we'd never pick up from code coverage. We'd like you to be able to keep those rules without having to maintain a test selection tool of your own. Thanks to the customers already using test selection in CI who've shared examples with us. They're helping us design the APIs for adding your own rules.

The map doesn't have to come from coverage alone, and it doesn't have to come from our integrations either. Every integration talks to Tuist through the same [public API](/api/docs): it uploads what each test touched, asks which tests a change affects, and gets back the list to skip. That API also lets a test claim files coverage can't see, which is how our Elixir integration ties translation files to the tests that read them. So if your test runner isn't on our list yet, or you know things about your project that coverage doesn't, you can plug them in today. Over the next few weeks we'll write guides for doing exactly that and keep adding toolchains. We're also exploring whether models have a role to play in selecting tests, and how Tuist could use what it knows about your builds and tests to help you decide when a change is ready to land in `main`.

We'd love to hear how your team decides what to run on every push and when you prefer to run the full suite. If you're up for it, [let's jump on a call](https://cal.tuist.dev/team/tuist/tuist).
