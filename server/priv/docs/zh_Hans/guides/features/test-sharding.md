---
{
  "title": "测试分片",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 测试分片将测试分配到多个 CI 运行器，从而加快测试套件执行速度。"
}
---
# 测试分片 {#test-sharding}

现代 CI 主机提供多核环境，支持一定程度的测试并行化。但在某些场景下，你需要突破单台主机的限制——例如，受限于可同时运行的模拟器数量，或者测试套件规模已经超出了单台机器的处理能力。

在这些情况下，你需要一个系统来将测试分配到多个 CI 运行器，并将结果汇总为统一的视图。这正是测试分片的作用。

Tuist 利用历史测试耗时数据，通过 [装箱算法](https://en.wikipedia.org/wiki/Bin_packing_problem)，让每个运行器大致在同一时间完成。所有分片的结果会自动汇总到<.localized_link href="/guides/features/test-insights">测试洞察</.localized_link>中，为你提供跨所有分片的测试套件统一视图。分片能缩短实际耗时，但可能会增加机器运行时间； [缓慢的测试](https://tuist.dev/solutions/slow-tests) 和 [CI 成本](https://tuist.dev/solutions/ci-costs) 介绍了如何权衡这两者。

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
