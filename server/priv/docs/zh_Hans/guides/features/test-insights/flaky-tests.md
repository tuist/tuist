---
{
  "title": "不稳定测试",
  "titleTemplate": ":title · 测试洞察 · 功能 · 指南 · Tuist",
  "description": "自动检测并跟踪 CI 流水线中的不稳定测试。"
}
---
# 不稳定测试 {#flaky-tests}

不稳定测试是指在相同代码下多次运行会产生不同结果（通过或失败）的测试。这会削弱团队对测试套件的信任，并浪费开发者排查误报失败的时间。Tuist 会自动检测不稳定测试并协助你进行长期跟踪。如需了解如何以团队为单位排查和遏制这些问题，请参阅 [不稳定测试](https://tuist.dev/solutions/flaky-tests)。关于常见原因的通用解释以及如何衡量测试的不稳定性，请参阅 <.localized_link href="/references/concepts/flaky-test">什么是不稳定测试？</.localized_link>.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Detect, manage, and quarantine flaky tests in Xcode projects via tuist xcodebuild test."
    link="/guides/features/test-insights/flaky-tests/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Detect, manage, and quarantine flaky tests in Tuist generated projects via tuist test."
    link="/guides/features/test-insights/flaky-tests/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Detect and manage flaky tests in Gradle projects."
    link="/guides/features/test-insights/flaky-tests/gradle"
/>
  <.home_card
    title="Bazel"
    details="Detect, mute, and skip flaky Bazel test cases through tuist bazel test."
    link="/guides/features/test-insights/flaky-tests/bazel"
/>
  <.home_card
    title="Elixir"
    details="Detect and manage flaky tests in Elixir projects with test retries."
    link="/guides/features/test-insights/flaky-tests/elixir"
/>
  <.home_card
    title="Rust"
    details="Detect and investigate flaky Cargo tests using results across CI runs."
    link="/guides/features/test-insights/flaky-tests/rust"
/>
  <.home_card
    title="Struo"
    details="Investigate inconsistent test results through reported retry attempts and CI history."
    link="/guides/features/test-insights/flaky-tests/struo"
/>
</.home_cards>
