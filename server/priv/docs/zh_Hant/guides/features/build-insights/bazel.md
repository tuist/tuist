---
{
  "title": "Bazel 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Bazel 指令執行時間、快取總量與關鍵路徑診斷。"
}
---
# Bazel 建置洞察 {#bazel-build-insights}

每個完成的 `build`, `test`與其他 Bazel 指令都會顯示在專案的 **呼叫** 儀表板：指令類型、結束狀態、開始與完成時間、執行時間，以及 Bazel 歸因於該次呼叫的快取命中、未命中、下載與上傳。

呼叫資料是透過 Bazel 的 [建置事件協定](https://bazel.build/remote/bep)。當你執行 `tuist bazel setup`時，設定程序會為你自動接上；無需額外旗標即可開始查看呼叫。

## 儀表板顯示的內容 {#what-the-dashboard-shows}

每次呼叫會記錄：

- Bazel 執行的指令、其結束代碼、開始與完成時間，以及總執行時間。
- 動作、目標與套件數量。
- 具時間邊界的建置時間軸與關鍵路徑摘要。
- 歸因於該次呼叫的快取命中、未命中、下載與上傳。
- 執行期間擷取的進度日誌行，依執行順序排列。
- Bazel 版本、Bazel 回報時的 Git 分支與提交，以及該執行是否發生在 CI 上。

Bazel 無法歸因於已完成呼叫的快取活動（例如指令在執行中斷），仍會顯示在專案的 **概覽** 中，作為原始的遠端快取觀察。它不被視為指令成功、執行時間或測試結果的證據。

## 自訂中繼資料 {#custom-metadata}

將鍵值資料附加至呼叫，以比較來自不同團隊、硬體或工作流程的執行。值會顯示在每次呼叫的詳細資訊頁面，以及透過應用程式介面和 Model Context Protocol 工具。

使用 Bazel 內建的 `--build_metadata` 旗標：

```bash
bazel build --build_metadata=TICKET=TUIST-123 --build_metadata=RUNNER=macos-14 //...
```

或在你的 `.bazelrc`:

```text
build:ci --build_metadata=RUNNER=macos-14
```

每次呼叫最多可攜帶 20 個自訂項目。鍵最多可包含 50 個字元，值最多可包含 500 個字元。超出這些限制的項目會在儲存呼叫前被捨棄，因此無效的項目不會阻止報告的其餘部分被記錄。

Tuist 從建置環境衍生的內容鍵，例如 `CI`, `GIT_BRANCH`與 `GIT_COMMIT`，不會儲存為自訂值，因為它們已填入呼叫的主要欄位。

自訂中繼資料可透過儀表板以及應用程式介面和 Model Context Protocol 工具供專案成員查看。請勿將其用於憑證、存取權杖或其他敏感資料。

## 退出 {#opting-out}

建置事件協定串流會攜帶命令列引數、環境值與指令輸出。Tuist 僅保留上述已完成的指令欄位並捨棄其餘部分，但如果你根本不想傳送事件串流，請重新執行設定：

```bash
tuist bazel setup --no-build-insights
```

產生的 `.bazelrc.tuist` 接著只會設定遠端快取。呼叫將不再顯示在儀表板中，而快取觀察仍會保留在 **概覽** 頁面。

## 資料保留 {#data-retention}

Tuist 會保留 Bazel 呼叫及其日誌 90 天。請參閱 <.localized_link href="/guides/server/data-retention">資料保留</.localized_link> 以瞭解完整政策。
