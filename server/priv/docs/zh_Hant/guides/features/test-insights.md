---
{
  "title": "測試洞察",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試洞察，找出 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo 專案中的不穩定測試與緩慢測試。"
}
---
# 測試洞察 {#test-insights}

使用測試洞察監控測試套件的運作狀況，找出緩慢測試、追蹤不穩定測試，並快速了解失敗的 CI 執行。目前支援 Xcode、Gradle、Bazel、Elixir、Rust 和 Struo。可用的結果與時間取決於你的執行器。若要追蹤測試在支援的建置系統上執行了哪些程式碼，請參閱<.localized_link href="/guides/features/test-code-coverage">程式碼覆蓋率</.localized_link>。若需了解 [緩慢測試](https://tuist.dev/solutions/slow-tests) 和 [不穩定測試](https://tuist.dev/solutions/flaky-tests)，請參閱解決方案指南。

使用 <.localized_link href="/guides/features/automations">自動化</.localized_link> 通知團隊測試執行失敗、標記緩慢的測試，或隔離不穩定測試。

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
