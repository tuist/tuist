---
{
  "title": "불안정한 테스트",
  "titleTemplate": ":title · 테스트 인사이트 · 기능 · 가이드 · Tuist",
  "description": "CI 파이프라인에서 불안정한 테스트를 자동으로 감지하고 추적합니다."
}
---
# 불안정한 테스트 {#flaky-tests}

불안정한 테스트는 동일한 코드에서 여러 번 실행할 때마다 결과가 달라지는(통과 또는 실패) 테스트입니다. 테스트 스위트에 대한 신뢰를 떨어뜨리고, 잘못된 실패를 조사하느라 개발 시간을 낭비하게 만듭니다. Tuist는 불안정한 테스트를 자동으로 감지하고 지속적으로 추적할 수 있도록 도와줍니다. 팀 차원에서 이를 조사하고 격리하는 방법은 [불안정한 테스트](https://tuist.dev/solutions/flaky-tests)를 참조하세요. 도구와 무관한 일반적인 원인과 불안정성 측정 방법에 대한 설명은 <.localized_link href="/references/concepts/flaky-test">불안정한 테스트란 무엇인가요?</.localized_link>를 참조하세요..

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
