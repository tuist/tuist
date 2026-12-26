---
{
  "title": "Rust 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "使用歷史測試時間，將 Cargo 測試目標分散至 CI 工作者。"
}
---
# Rust 測試分片 {#rust-test-sharding}

Tuist 會使用歷史目標執行時間，將 Cargo 測試目標分散至 CI 工作者。單元測試目標、整合測試目標以及每個函式庫的 doctest 皆為獨立模組。同一目標內的測試會保持在一起。

> [!IMPORTANT]
> **需求**
>
> - 設定 <.localized_link href="/guides/features/test-insights/rust">Rust 測試洞察</.localized_link>，並在規劃作業與工作者上驗證 CLI。
> - 在工作區中使用 `-p <package>` 選取單一套件。不支援多套件分片。
> - 在每個作業中使用相同的修訂版、Rust 工具鏈、套件選取項目、功能與測試篩選條件。

## 建立計畫 {#create-a-plan}

在 `--no-run` 中加入分片數量，以編譯並列舉目標而不執行測試：

```sh
TUIST_SHARD_REFERENCE=my-ci-run tuist cargo test -p store --no-run --shard-max 4
```

該指令會輸出包含 `shard_plan_id` 與從零開始的 `shards` 陣列的 JSON。在 GitHub Actions 中，它也會將 `shard-plan-id` 和 `shards` 寫入 `GITHUB_OUTPUT`。若無明確參考，Tuist 會從支援的 CI 環境中推導出一個。

| 選項 | 說明 |
| --- | --- |
| `--shard-max N` | 最大分片數量 |
| `--shard-min N` | 最小分片數量 |
| `--shard-total N` | 確切數量，最多可達可用目標數 |
| `--shard-max-duration N` | 目標最大分片時間（毫秒） |

單獨使用 `--shard-total` 或結合 `--shard-min` 與 `--shard-max`。若無歷史執行時間，規劃器會使用預設目標估計值。未加上分片選項的一般 `--no-run` 仍為僅建置指令。

## 執行各分片 {#execute-each-shard}

在每個工作者上設定計畫 ID 與分片索引，然後使用相同的 Cargo 測試參數：

```sh
TUIST_SHARD_PLAN_ID=<plan-id> TUIST_SHARD_INDEX=0 tuist cargo test -p store
```

或者，將 `TUIST_SHARD_REFERENCE` 設定為規劃作業的參考，而非傳遞計畫 ID。Tuist 會擷取分配內容，並要求 Cargo 僅執行這些目標。無效或不相容的分配會導致指令失敗，而不會執行所有測試。空分配則不執行任何測試。來自工作者的結果會在「測試洞察」中連結至計畫，且 <.localized_link href="/guides/features/test-insights/flaky-tests/rust#quarantining">隔離</.localized_link> 機制會套用於每個分片內。

## 限制 {#limits}

這是目標層級的分片，而非建置一次的分發。每個工作者都需要原始碼檢出並建置自己的目標；<.localized_link href="/guides/features/cache/rust">Cargo 編譯快取</.localized_link> 可以重複使用符合條件的編譯輸出。Tuist 不會上傳測試執行檔，也不需要其他 Rust 測試執行器。

分片需要選取單一套件。縮小多套件指令的範圍可能會改變 Cargo 的統一相依性功能，因此 Tuist 會拒絕此操作，而不會以不同的功能圖譜執行測試。在支援多套件分片之前，請分別規劃每個套件。

分片需要標準 libtest harness 與擷取的預設輸出。靜音、詳細、替代格式、未擷取輸出以及自訂 harness 指令會被拒絕。如果 Cargo 無法唯一識別目標，請使用 `-p <package>` 選取確切的工作區套件。相依性套件、版本限定選取器、套件/目標名稱萬用字元，以及 Cargo 的 nightly `-C` 選項不支援分片。請在規劃與執行之間保持測試選取項目完全一致。
