---
{
  "title": "Test Insights",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Test Insights 識別 Xcode、Gradle、Bazel、Elixir、Rust 同 Struo 專案入面嘅不穩定測試同慢速測試。"
}
---
# Test Insights {#test-insights}

使用 Test Insights 監控測試套件嘅健康狀況，識別慢速測試、追蹤不穩定測試，同快速了解失敗嘅 CI 執行。目前支援 Xcode、Gradle、Bazel、Elixir、Rust 同 Struo。可用結果同時間取決於你嘅 runner。要追蹤測試喺支援嘅建構系統入面執行咗邊啲代碼，請參閱<.localized_link href="/guides/features/test-code-coverage">代碼覆蓋率</.localized_link>。如需關於 [慢速測試](https://tuist.dev/solutions/slow-tests) 同 [不穩定測試](https://tuist.dev/solutions/flaky-tests)，請參閱解決方案指南。

使用 <.localized_link href="/guides/features/automations">自動化</.localized_link> 通知你嘅團隊有失敗嘅測試執行、標記速度慢嘅測試，或隔離不穩定測試。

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
