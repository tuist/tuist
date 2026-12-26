---
{
  "title": "Test Insights",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuist Test Insightsで、Xcode、Gradle、Bazel、Elixir、Rust、Struoプロジェクトの不安定なテストと遅いテストを特定します。"
}
---
# Test Insights {#test-insights}

Test Insightsを使うと、遅いテストの特定、不安定なテストの追跡、失敗したCI実行の迅速な把握を通じて、テストスイートの健全性を監視できます。現在はXcode、Gradle、Bazel、Elixir、Rust、Struoに対応しています。利用可能な結果と計測時間はランナーによって異なります。対応ビルドシステムでテストが実行するコードを追跡するには、<.localized_link href="/guides/features/test-code-coverage">コードカバレッジ</.localized_link>を参照してください。ガイダンスについては [遅いテスト](https://tuist.dev/solutions/slow-tests) と [不安定なテスト](https://tuist.dev/solutions/flaky-tests)については、ソリューションガイドを参照してください。

<.localized_link href="/guides/features/automations">Automations</.localized_link> を使用すると、失敗したテスト実行をチームに通知したり、遅いテストをマークしたり、不安定なテストを隔離したりできます。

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
