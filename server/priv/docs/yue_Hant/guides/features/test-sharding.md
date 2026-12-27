---
{
  "title": "測試分片",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 測試分片功能，將測試分發到多個 CI 執行器，加快測試套件速度。"
}
---
# 測試分片 {#test-sharding}

現代 CI 主機提供多核環境，可以實現一定程度的測試平行處理。不過，有時你需要突破單一主機的局限——例如，當你受限於可同時運行的模擬器數量，或者測試套件規模已經超出單一機器的負荷。

遇到這些情況時，你需要一個系統將測試分發到多個 CI 執行器，並將結果整合成統一的視圖。這就是測試分片的作用。

Tuist 會利用歷史測試時間數據，透過 [裝箱演算法](https://en.wikipedia.org/wiki/Bin_packing_problem)，令每個執行器大致在同一時間完成。所有分片的結果會自動整合至<.localized_link href="/guides/features/test-insights">測試洞察</.localized_link>，讓你跨所有分片獲得測試套件的統一視圖。分片能縮短實際執行時間，但可能會增加機器時間； [慢速測試](https://tuist.dev/solutions/slow-tests) 同 [CI 成本](https://tuist.dev/solutions/ci-costs) 解釋如何權衡兩者。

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
