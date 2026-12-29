---
{
  "title": "Bazel 建構洞察",
  "titleTemplate": ":title · 建構洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist dashboard 追蹤 Bazel 指令執行時間、快取總量同關鍵路徑診斷。"
}
---
# Bazel 建構洞察 {#bazel-build-insights}

每個完成嘅 `build`, `test`，同其他 Bazel 指令都會顯示喺專案嘅 **調用** dashboard：指令類型、結束狀態、開始同結束時間、執行時間，以及 Bazel 歸因於同一調用嘅快取命中、未命中、下載同上傳。

調用數據係透過 Bazel 嘅 [Build Event Protocol](https://bazel.build/remote/bep)。當你執行 `tuist bazel setup`；唔需要額外 flag 就可以開始睇到調用記錄。

## Dashboard 顯示嘅內容 {#what-the-dashboard-shows}

每次調用都會記錄：

- Bazel 執行嘅指令、其結束代碼、開始同結束時間，以及總執行時間。
- Action、target 同 package 嘅數量。
- 有界建構時間線同關鍵路徑摘要。
- 歸因於該調用嘅快取命中、未命中、下載同上傳。
- 執行期間捕獲嘅進度日誌行，按執行順序排列。
- Bazel 版本、Bazel 報告嘅 git branch 同 commit，以及執行係咪喺 CI 上進行。

Bazel 無法歸因於已完成調用嘅快取活動（例如指令喺執行中途被中斷），仍然會顯示喺專案嘅 **概覽** 頁面，作為原始 remote-cache 觀察記錄。佢唔會被視為指令成功、執行時間或測試結果嘅證據。

## 自訂元數據 {#custom-metadata}

將 key-value 數據附加到調用，以便比較來自唔同團隊、硬件或工作流嘅執行。數值會顯示喺每次調用嘅詳細頁面，以及透過 application programming interface 同 Model Context Protocol 工具提供。

使用 Bazel 內建嘅 `--build_metadata` flag：

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

或者喺你嘅 `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

每次調用最多可以攜帶 20 個自訂條目。Key 最多可以包含 50 個字元，value 最多 500 個字元。超出呢啲限制嘅條目會喺儲存調用前被丟棄，因此無效條目唔會阻止報告嘅其餘部分被記錄。

Tuist 從建構環境推導出嘅 context key，例如 `CI`, `GIT_BRANCH`同 `GIT_COMMIT`，唔會儲存為自訂值，因為佢哋已經填充咗調用上嘅一等欄位。

自訂元數據喺 dashboard 入面以及透過 application programming interface 同 Model Context Protocol 工具對專案成員可見。請勿將其用於憑證、存取權杖或其他敏感數據。

## 退出 {#opting-out}

Build Event Protocol 串流會攜帶指令列參數、環境值同指令輸出。Tuist 只會保留上面列出嘅已完成指令欄位並丟棄其餘部分，但如果你完全唔想發送事件串流，請重新執行 setup：

```bash
tuist bazel setup --no-build-insights
```

生成嘅 `.bazelrc.tuist` 之後只會設定 remote cache。調用會停止喺 dashboard 顯示，而快取觀察記錄會保留喺 **概覽** 頁面。

## 數據保留 {#data-retention}

Tuist 會保留 Bazel 調用同其日誌 90 日。請參閱 <.localized_link href="/guides/server/data-retention">數據保留</.localized_link> 以了解完整政策。
