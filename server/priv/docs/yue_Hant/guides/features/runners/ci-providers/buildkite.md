---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Runners 執行你首個 Buildkite job：連接你嘅 cluster，用 Tuist profile 命名 queue，然後喺 step 度指向佢。"
}
---
# Buildkite {#buildkite}

Tuist 會監察你 Buildkite cluster 入面嘅 self-hosted queues，並喺 fleet 上執行搵到嘅 jobs。你嘅 pipelines 會繼續喺 Buildkite 運行，只有運算資源會改變。喺 fleet 上執行 job 需要三個改動：連接你嘅 cluster、用 Tuist <.localized_link href="/guides/features/runners/profiles">profile</.localized_link> 命名 queue，然後喺 step 度指向佢。

1. **連接你嘅 cluster。** 喺 Buildkite，打開你嘅 cluster，前往 **Agent Tokens**, 建立一個 token；佢會以 `bkct_` 開頭。喺你嘅 Tuist dashboard，前往 **設定 → 整合**, 選擇 **連接** 喺 Buildkite 卡片上，輸入你嘅 organization slug 同 token。Token 會加密儲存，之後唔會再顯示。之後若要更改 organization 或輪換 token，請編輯卡片上嘅欄位並選擇 **儲存變更**. Tuist 會喺一分鐘內開始監察 cluster。
2. **用 Tuist profile 命名 queue。** 每個啟用嘅帳戶都有兩個即用嘅 <.localized_link href="/guides/features/runners/profiles">profiles</.localized_link>, `linux` 同 `macos`，當 job 嘅 queue key 匹配 profile 嘅 label 時就會被接取。喺你嘅 cluster 建立以 `tuist-linux` 同 `tuist-macos` 為 key 嘅 self-hosted queues，然後喺 step 度指向其中一個：

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **Push 並監察。** Job 會排隊、由 runner 接取，並串流返去 **Runners** Tuist dashboard 嘅部分，你可以喺嗰度追蹤佢嘅 logs、steps 同機器指標。Runner 會喺 job 內部使用僅限該 job 嘅憑證傳送 log，因此唔需要 Buildkite API token。

## 暫停同斷開連接 {#pausing-and-disconnecting}

暫停 Buildkite queue 嘅 dispatch 會阻止 Tuist 從中接取新 jobs。已經運行緊嘅 jobs 不受影響。

喺 Buildkite 卡片上斷開 cluster 連接，位於 **設定 → 整合** 會令 Tuist 完全停止監察佢。

## 快取磁碟區 {#cache-volumes}

使用 <.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link> 喺 jobs 之間保留 Xcode、module 同 Gradle 快取及其他目錄。喺 checkout 之後及使用佢哋嘅指令之前加入佢哋。
