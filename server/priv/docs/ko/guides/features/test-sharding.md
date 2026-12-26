---
{
  "title": "테스트 샤딩",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "Tuist 테스트 샤딩으로 테스트를 여러 CI 러너에 분산하여 테스트 스위트의 실행 속도를 높이세요."
}
---
# 테스트 샤딩 {#test-sharding}

최신 CI 호스트는 일정 수준의 테스트 병렬 처리를 지원하는 멀티코어 환경을 제공합니다. 하지만 동시에 실행할 수 있는 시뮬레이터 수에 제한이 있거나 테스트 스위트가 단일 머신의 처리 능력을 초과하는 등, 단일 호스트가 제공할 수 있는 한계를 넘어야 하는 상황이 있습니다.

이러한 경우 테스트를 여러 CI 러너에 분산하고 결과를 통합된 뷰로 집계하는 시스템이 필요합니다. 테스트 샤딩이 바로 이런 역할을 합니다.

Tuist는 과거 테스트 실행 시간 데이터를 사용하여 [빈 패킹 알고리즘](https://en.wikipedia.org/wiki/Bin_packing_problem), 각 러너가 거의 비슷한 시간에 완료되도록 샤드 간 부하를 지능적으로 균형 있게 분배합니다. 모든 샤드의 결과는 <.localized_link href="/guides/features/test-insights">테스트 인사이트</.localized_link>에 자동으로 집계되어 모든 샤드에 걸친 테스트 스위트의 통합된 뷰를 제공합니다. 샤딩은 실제 경과 시간은 단축하지만 머신 사용 시간은 증가시킬 수 있습니다; [느린 테스트](https://tuist.dev/solutions/slow-tests) 및 [CI 비용](https://tuist.dev/solutions/ci-costs) 에서 두 요소의 균형을 맞추는 방법을 설명합니다.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Shard Xcode tests across parallel CI runners."
    link="/guides/features/test-sharding/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Shard tests in Tuist generated projects across parallel CI runners."
    link="/guides/features/test-sharding/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Shard Gradle tests across parallel CI runners."
    link="/guides/features/test-sharding/gradle"
/>
  <.home_card
    title="Elixir"
    details="Shard the tests of your Elixir project across parallel CI runners."
    link="/guides/features/test-sharding/elixir"
/>
  <.home_card
    title="Rust"
    details="Distribute Cargo test targets across parallel CI workers."
    link="/guides/features/test-sharding/rust"
/>
  <.home_card
    title="Struo"
    details="Distribute discovered Struo test batches across CI workers with a hosted plan and combined results."
    link="/guides/features/test-sharding/struo"
/>
</.home_cards>
