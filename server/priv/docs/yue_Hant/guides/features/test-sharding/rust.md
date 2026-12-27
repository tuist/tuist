---
{
  "title": "Rust 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "利用歷史測試時間，將 Cargo 測試目標分配到 CI 工作節點。"
}
---
# Rust 測試分片 {#rust-test-sharding}

Tuist 利用歷史目標執行時間，將 Cargo 測試目標分配到 CI 工作節點。單元測試目標、整合測試目標以及每個程式庫的 doctests 都是獨立模組。同一目標內的測試會保持在一起。

> [!IMPORTANT]
> **前提條件**
>
> - 設定 <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link>，並在規劃作業和工作節點上驗證 CLI。
> - 在 workspace 中使用 `-p <package>` 選擇單一套件。不支援多套件分片。
> - 在每個作業中使用相同的修訂版本、Rust toolchain、套件選擇、features 和測試過濾器。

## 建立計劃 {#create-a-plan}

在 `--no-run` 加上分片數量，以編譯並列舉目標而不執行測試：

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

該命令會輸出包含 `shard_plan_id` 和從零開始的 `shards` 陣列的 JSON。在 GitHub Actions 中，它還會將 `shard-plan-id` 和 `shards` 寫入 `GITHUB_OUTPUT`。如果沒有明確的參考，Tuist 會從支援的 CI 環境中推導出一個。

| 選項 | 說明 |
| --- | --- |
| `--shard-max N` | 最大分片數量 |
| `--shard-min N` | 最小分片數量 |
| `--shard-total N` | 確切數量，最多可達可用目標數 |
| `--shard-max-duration N` | 目標最大分片時間（毫秒） |

單獨使用 `--shard-total` 或結合 `--shard-min` 和 `--shard-max`。如果沒有歷史時間，規劃器會使用預設目標估計值。不帶分片選項的普通 `--no-run` 仍然是僅編譯命令。

## 執行每個分片 {#execute-each-shard}

在每個工作節點上設定計劃 ID 和分片索引，然後使用相同的 Cargo 測試參數：

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

或者，將 `TUIST_SHARD_REFERENCE` 設定為規劃作業的參考，而不是傳遞計劃 ID。Tuist 會獲取分配並要求 Cargo 僅執行這些目標。無效或不相容的分配會導致命令失敗，而不是執行所有測試。空分配不會執行任何測試。來自工作節點的結果會在 Test Insights 中連結到計劃，並且 <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔離</.localized_link> 會應用於每個分片內。

## 限制 {#limits}

這是目標級別的分片，而非單次編譯分發。每個工作節點需要原始碼檢出並編譯自己的目標；<.localized_link href="/guides/features/cache/rust">Cargo 編譯快取</.localized_link> 可以重複使用符合條件的編譯輸出。Tuist 不會上傳測試執行檔，也不需要其他 Rust 測試執行器。

分片需要選擇單一套件。縮小多套件命令的範圍可能會改變 Cargo 的統一相依性 features，因此 Tuist 會拒絕它，而不是使用不同的 feature graph 執行測試。在支援多套件分片之前，請分別規劃每個套件。

分片需要標準的 libtest harness 和捕獲的預設輸出。靜音、詳細、替代格式、未捕獲輸出和自訂 harness 命令會被拒絕。如果 Cargo 無法唯一識別目標，請使用 `-p <package>` 選擇確切的 workspace 套件。相依套件、版本限定選擇器、套件/目標名稱萬用字元以及 Cargo 的 nightly `-C` 選項不支援分片。在規劃和執行之間保持測試選擇完全相同。
