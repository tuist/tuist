---
{
  "title": "除錯",
  "titleTemplate": ":title · 貢獻者 · Tuist",
  "description": "使用編碼代理同本地執行嚟排查 Tuist 嘅問題。"
}
---
# 除錯 {#debugging}

開源係一個實際優勢：源碼公開，你可以喺本地運行，仲可以用編碼代理更快咁解答問題，同埋排查代碼庫入面潛在嘅錯誤。

如果你喺除錯時發現文檔有遺漏或唔完整，請更新位於 `server/priv/docs/en` 並提交 PR。

## 喺 CI 擷取 thread dump {#thread-dump-ci}

當 CLI 間歇性卡住時，你可以喺唔停止程序嘅情況下擷取 thread dump。啟用 signal handler 並傳送 `SIGUSR1` 至運行中嘅 `tuist` 程序。

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

如果 `TUIST_THREAD_DUMP_SAMPLE` 未設定，handler 會印出當前嘅 thread stack。輸出會寫入 stderr，因此會顯示喺 CI log 入面。

## 使用編碼代理 {#use-coding-agents}

編碼代理適用於：

- 掃描代碼庫，搵出某個行為嘅實作位置。
- 喺本地重現問題並快速迭代。
- 追蹤輸入點樣流經 Tuist，以搵出根本原因。

分享你能做到最細嘅重現步驟，並引導代理針對特定組件（CLI、伺服器、快取、文檔或手冊）。範圍越集中，除錯過程就越快越準確。

### 常用提示詞 (FNP) {#frequently-needed-prompts}

#### 未預期中嘅專案生成 {#unexpected-project-generation}

項目生成產生咗我預期之外嘅結果。請對位於 `/path/to/project` 嘅項目運行 Tuist CLI，以了解點解會發生此事。追蹤 generator pipeline 並指出負責該輸出嘅 code path。

#### 生成專案中可重現嘅錯誤 {#reproducible-bug-in-generated-projects}

呢個睇落似係生成項目中嘅 bug。請喺 `examples/`下建立一個可重現嘅項目，以現有示例作參考。加入一個會失敗嘅 acceptance test，並透過 `xcodebuild` 運行，只選擇該測試，修復問題，重新運行測試以確認通過，並提交 PR。
