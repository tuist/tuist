---
{
  "title": "Struo 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 規劃 Struo 測試批次，將其分散至 CI 工作節點，並檢視合併的測試執行結果。"
}
---
# Struo 測試分片 {#struo-test-sharding}

<a id="once-test-sharding"></a>

當你的測試套件超過單台機器的負荷時，Struo 可以要求 Tuist 將發現的測試批次分散至多個 CI 工作節點。工作節點透過 Struo 執行分配的任務，而 Tuist 會將它們的報告合併為一次測試執行。

> [!IMPORTANT]
> **必要條件**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">Struo 入門指南</.localized_link>.
> - 使用 [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) 或更新版本，並包含 `struo query test-plan --shards` 與 `struo test --shard-plan`.
> - 確保已完整探索選取的測試目標，並在工作節點上提供相同的簽出與測試環境。

不需要 Tuist CLI 封裝。Struo 使用其原生的 Tuist 提供者與憑證。

## 探索你的測試 {#discover-your-tests}

在規劃前，執行選取的測試以建立探索結果：

```bash
struo test MyTests --format json
```

可用的批次粒度取決於執行器。部分測試目標支援檔案或案例批次；其他則仍維持目標層級。請參閱 [Struo 的測試指南](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) 以了解探索與批次功能。

## 建立託管計畫 {#create-a-hosted-plan}

在規劃作業中，使用此次 CI 執行所共用的參考：

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

回應會包含託管計畫 ID 與實際的工作節點索引：

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

請根據 `shards` 來建置你的 CI 矩陣，而不是假設它包含四個項目。空的計畫會傳回空的 ID 與陣列，因此不需要啟動任何工作節點。傳遞 `--target` 以縮小計畫範圍，或重複傳遞 `--changed-path` 以使用 Struo 的圖形選取功能。

參考預設為 `TUIST_SHARD_REFERENCE` 或偵測到的 CI 執行。當環境沒有支援的 CI 識別碼時，請明確傳遞此參考。

## 執行每個分片 {#execute-each-shard}

為每個工作節點提供傳回的計畫 ID 及其專屬索引：

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

或者，設定 `TUIST_SHARD_PLAN_ID` 與 `TUIST_SHARD_INDEX`。工作節點會下載精確綁定 UUID 的計畫，並僅執行分配的批次。空的分配不會執行任何項目；遺失的結果、失敗的處理程序與中斷的工作無法通過分區驗證。

這會分散測試計畫，而非預先編譯的測試建置封存。請在工作節點上準備所需的來源、工具與探索結果；共用快取可避免重複執行符合條件的建置工作。

## 重新執行與結果 {#reruns-and-results}

若要重新執行，請增加 `--shard-attempt` 或設定 `TUIST_SHARD_ATTEMPT`。否則 Struo 會使用 GitHub 執行嘗試次數，預設為 1。`--shard-report-revision` 預設為 0，在同一嘗試中修正報告時可以增加。這些計數器與測試的重試次數是分開的。

開啟 **測試 → 分片** 以檢視計畫、負載平衡與已回報的工作節點，然後開啟合併的測試執行以查看個別結果。Struo 的排程單位標示為 **批次**; 案例保留其原生的目標、套件與測試名稱。

請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link> 以了解報告詳細資訊與涵蓋範圍限制。
