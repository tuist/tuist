---
{
  "title": "测试洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 测试洞察识别 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo 项目中的不稳定测试和缓慢测试。"
}
---
# 测试洞察 {#test-insights}

使用测试洞察监控测试套件的健康状况，识别缓慢测试、跟踪不稳定测试，并快速了解失败的 CI 运行。它目前支持 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo。可用的结果和耗时取决于你的运行器。要跟踪测试在受支持的构建系统上执行了哪些代码，请参阅<.localized_link href="/guides/features/test-code-coverage">代码覆盖率</.localized_link>。如需了解关于 [缓慢测试](https://tuist.dev/solutions/slow-tests) 和 [不稳定测试](https://tuist.dev/solutions/flaky-tests)，请参阅解决方案指南。

使用 <.localized_link href="/guides/features/automations">自动化</.localized_link> 通知团队测试运行失败、标记耗时测试或隔离不稳定测试。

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
