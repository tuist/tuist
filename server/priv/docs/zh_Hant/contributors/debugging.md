---
{
  "title": "偵錯",
  "titleTemplate": ":title · 貢獻者 · Tuist",
  "description": "使用程式碼代理和本機執行來偵錯 Tuist 中的問題。"
}
---
# 偵錯 {#debugging}

開源是一項實質優勢：程式碼公開可用，你可以本機執行，並能使用程式碼代理更快解答問題及偵錯程式碼庫中的潛在錯誤。

如果在除錯時發現文件缺失或不完整，請更新位於 `server/priv/docs/en` 的英文文件，並提交 PR。

## 在 CI 上擷取執行緒傾印 {#thread-dump-ci}

當 CLI 間歇性無回應時，你可以在不停止處理程序的情況下擷取執行緒傾印。啟用信號處理常式並傳送 `SIGUSR1` 給正在執行的 `tuist` 處理程序。

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

如果 `TUIST_THREAD_DUMP_SAMPLE` 未設定，處理常式會印出目前的執行緒堆疊。輸出會寫入 stderr，因此會顯示在 CI 日誌中。

## 使用程式碼代理 {#use-coding-agents}

程式碼代理適用於以下情境：

- 掃描程式碼庫以找出特定行為的實作位置。
- 在本機重現問題並快速迭代。
- 追蹤輸入如何在 Tuist 中傳遞以找出根本原因。

盡可能分享最小的重現案例，並引導代理針對特定元件（CLI、伺服器、快取、文件或手冊）。範圍越集中，偵錯過程就越快速且準確。

### 常用提示詞 (FNP) {#frequently-needed-prompts}

#### 非預期的專案生成 {#unexpected-project-generation}

專案產生結果不如預期。請針對位於 `/path/to/project` 的專案執行 Tuist CLI，以了解發生此情況的原因。追蹤產生器管線並指出負責該輸出的程式碼路徑。

#### 生成專案中的可重現錯誤 {#reproducible-bug-in-generated-projects}

這看起來像是產生專案中的錯誤。請在 `examples/`下建立可重現的專案，以現有範例為參考。新增一個會失敗的驗收測試，並透過 `xcodebuild` 執行，僅選取該測試，修正問題，重新執行測試以確認其通過，並提交 PR。
