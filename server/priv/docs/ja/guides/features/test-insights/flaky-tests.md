---
{
  "title": "不安定なテスト",
  "titleTemplate": ":title · テストインサイト · 機能 · ガイド · Tuist",
  "description": "CIパイプライン内の不安定なテストを自動で検出し、追跡します。"
}
---
# 不安定なテスト {#flaky-tests}

不安定なテストとは、同じコードで複数回実行しても結果（合格または不合格）が異なるテストのことです。テストスイートへの信頼を損ない、誤った失敗の調査に開発者の時間を浪費させます。Tuistは不安定なテストを自動で検出し、経時的な追跡を支援します。チームとしてこれらを調査し、封じ込める方法については、 [不安定なテスト](https://tuist.dev/solutions/flaky-tests)を参照してください。ツールに依存しない一般的な原因の説明と不安定さの測定方法については、<.localized_link href="/references/concepts/flaky-test">不安定なテストとは？</.localized_link>.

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
