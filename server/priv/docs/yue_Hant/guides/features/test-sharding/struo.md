---
{
  "title": "Struo 測試分片",
  "titleTemplate": ":title · 測試分片 · 功能 · 指南 · Tuist",
  "description": "透過 Tuist 規劃 Struo 測試批次，分發到 CI workers，並檢查合併後嘅測試執行。"
}
---
# Struo 測試分片 {#struo-test-sharding}

<a id="once-test-sharding"></a>

當你嘅測試套件大到一部機器處理唔到時，Struo 可以要求 Tuist 將發現嘅測試批次分發到 CI workers。Workers 會透過 Struo 執行分配嘅工作，而 Tuist 會將佢哋嘅報告合併成一個測試執行。

> [!IMPORTANT]
> **要求**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">Struo 入門</.localized_link>.
> - 使用 [Struo 1.0.0](https://github.com/tuist/struo/releases/tag/1.0.0) 或更新版本，配合 `struo query test-plan --shards` 同 `struo test --shard-plan`.
> - 確保所選測試目標有完整嘅探索，並且 workers 上有相同嘅 checkout 同測試環境。

唔需要 Tuist CLI 包裝器。Struo 使用佢原生嘅 Tuist provider 同憑證。

## 探索你嘅測試 {#discover-your-tests}

喺規劃前執行所選測試以建立探索：

```bash
struo test MyTests --format json
```

可用嘅批次粒度取決於 runner。有啲測試目標支援檔案或案例批次；其他則保持喺目標層級。請跟隨 [Struo 嘅測試指南](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-sharding) 了解探索同批次功能。

## 建立託管計劃 {#create-a-hosted-plan}

喺規劃工作中，使用此 CI 執行共用嘅參考：

```bash
struo query test-plan --shards 4 --reference "$CI_EXECUTION_ID" --format json
```

回應包含託管計劃 ID 同實際嘅 worker 索引：

```json
{"shard_plan_id":"<UUID>","shards":[0,1,2,3]}
```

從 `shards` 建立你嘅 CI matrix，而唔係假設佢包含四個項目。空計劃會返回空 ID 同陣列，因此唔需要啟動任何 workers。傳遞 `--target` 以縮小計劃範圍，或重複 `--changed-path` 以使用 Struo 基於圖形嘅選擇。

參考預設為 `TUIST_SHARD_REFERENCE` 或偵測到嘅 CI 執行。當環境冇支援嘅 CI 識別碼時，請明確傳遞佢。

## 執行每個分片 {#execute-each-shard}

將返回嘅計劃 ID 同佢自己嘅索引提供給每個 worker：

```bash
struo test --shard-plan "$SHARD_PLAN_ID" --shard-index "$SHARD_INDEX" --jobs 4
```

或者，設定 `TUIST_SHARD_PLAN_ID` 同 `TUIST_SHARD_INDEX`。Workers 會下載精確綁定 UUID 嘅計劃，並只執行分配畀佢哋嘅批次。空分配唔會執行任何嘢；缺少結果、失敗嘅程序同中斷嘅工作無法通過分區。

呢個係分發測試計劃，而唔係預編譯嘅測試建置封存。喺 workers 上準備所需嘅原始碼、工具同探索；共用快取可以避免重複符合資格嘅建置工作。

## 重新執行同結果 {#reruns-and-results}

對於重新執行，增加 `--shard-attempt`，或設定 `TUIST_SHARD_ATTEMPT`。否則 Struo 會使用 GitHub 執行嘗試次數，然後預設為 1。`--shard-report-revision` 預設為 0，並可以喺同一嘗試中修正報告時增加。呢啲計數器同測試嘅重試分開。

開啟 **測試 → 分片** 以檢查計劃、平衡同已報告嘅 workers，然後開啟合併後嘅測試執行以查看個別結果。Struo 嘅排程單位標記為 **批次**; 案例保留佢哋原生嘅目標、套件同測試名稱。

請參閱 <.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link> 了解報告詳情同覆蓋範圍限制。
