---
{
  "title": "測試分片",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片功能，將測試分散至多個 CI runner 以加速測試套件執行。"
}
---
# 測試分片 {#test-sharding}

現代 CI 主機提供多核心環境，可實現一定程度的測試平行處理。然而，在某些情境下，你需要突破單一主機的效能限制，例如受限於可同時執行的模擬器數量，或是測試套件規模已超出單一機器的負荷。

在這些情況下，你需要一個能將測試分散至多個 CI runner，並將結果彙總為統一視圖的系統。這就是測試分片的功能。

Tuist 會利用歷史測試時間資料，透過 [裝箱演算法](https://en.wikipedia.org/wiki/Bin_packing_problem)，讓每個 runner 大約在同一時間完成。所有分片的結果會自動彙總至<.localized_link href="/guides/features/test-insights">測試洞察</.localized_link>，提供跨所有分片的測試套件統一視圖。分片能縮短總耗時，但可能會增加機器時間； [緩慢測試](https://tuist.dev/solutions/slow-tests) 與 [CI 成本](https://tuist.dev/solutions/ci-costs) 說明了如何權衡兩者。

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
