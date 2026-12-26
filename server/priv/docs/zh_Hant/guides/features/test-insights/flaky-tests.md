---
{
  "title": "不穩定測試",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "自動偵測並追蹤 CI 管線中的不穩定測試。"
}
---
# 不穩定測試 {#flaky-tests}

不穩定測試是指在相同程式碼下多次執行時，會產生不同結果（通過或失敗）的測試。它們會侵蝕你對測試套件的信任，並浪費開發人員調查錯誤失敗的時間。Tuist 會自動偵測不穩定測試，並協助你長期追蹤它們。如需了解如何以團隊形式調查並抑制這些測試，請參閱 [不穩定測試](https://tuist.dev/solutions/flaky-tests)。如需了解與工具無關的常見原因說明以及如何衡量不穩定性，請參閱 <.localized_link href="/references/concepts/flaky-test">什麼是不穩定測試？</.localized_link>.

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
