---
{
  "title": "テストシャーディング",
  "titleTemplate": ":title · 機能 · ガイド · Tuist",
  "description": "Tuistのテストシャーディングを使用して、複数のCIランナーにテストを分散し、テストスイートの高速化を図ります。"
}
---
# テストシャーディング {#test-sharding}

最新のCIホストはマルチコア環境を提供し、ある程度のテスト並列化を可能にします。しかし、単一のホストの能力を超える必要があるシナリオもあります。例えば、同時に実行できるシミュレータの数に制限がある場合や、テストスイートが単一のマシンでは処理しきれなくなった場合などです。

そのような場合、テストを複数のCIランナーに分散し、結果を統合されたビューに集約するシステムが必要です。それがテストシャーディングの役割です。

Tuistは過去のテスト実行時間データを使用して、 [ビンパッキングアルゴリズム](https://en.wikipedia.org/wiki/Bin_packing_problem)により、各ランナーがほぼ同時に完了するように負荷をインテリジェントに分散します。すべてのシャードの結果は<.localized_link href="/guides/features/test-insights">Test Insights</.localized_link>に自動的に集約され、全シャードにまたがるテストスイートの統合ビューを提供します。シャーディングは経過時間を短縮しますが、マシン時間を増加させる場合もあります。 [遅いテスト](https://tuist.dev/solutions/slow-tests) と [CIコスト](https://tuist.dev/solutions/ci-costs) の両者のバランスを考慮する方法について説明します。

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
