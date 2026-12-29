---
{
  "title": "Struo 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中檢視 Struo 測試套件、個別結果、失敗項目與執行時間。"
}
---
# Struo 測試洞察 {#struo-test-insights}

<a id="once-test-insights"></a>

Struo 會將測試結果回報至 Tuist，讓你能夠追蹤本機與 CI 執行中的測試套件、調查失敗原因，並找出執行緩慢的測試，而無需從各個工作節點收集報告。

> [!IMPORTANT]
> **需求**
>
> - 完成<.localized_link href="/guides/get-started/struo-project">Struo 入門指南</.localized_link>.
> - 使用會回報結構化結果的測試目標。可用的詳細資訊取決於目標類型與測試執行器。

## 回報你的測試執行 {#report-your-test-runs}

執行整個測試套件或選擇特定目標：

```bash
struo test
struo test MyTests
```

Struo 會串流原生測試事件，並將完成的結果發布至 Tuist 的共用測試模型中。 **測試** 與 **測試執行** 會顯示測試執行；個別案例也具有共用測試歷史紀錄。<.localized_link href="/guides/features/test-sharding/struo">託管分片執行</.localized_link>會將每個工作節點的一份報告發布至合併的執行中，而不是再次計算其診斷事件串流。

## 追蹤內容 {#what-is-tracked}

- 已回報的測試目標、測試套件與個別案例。
- 通過、失敗與跳過的結果，以及執行器提供的執行時間。
- 託管分片報告中由執行器提供的失敗訊息。
- 當測試失敗但後續通過時，會記錄排序後的重試嘗試與不穩定結果。
- 由 Struo 提供的分支、提交與 CI 上下文。

測試識別使用原生目標、套件與案例名稱。分片批次 ID 是排程單位，而非測試名稱。

一般的 `struo test` 回報會保留結果與重試嘗試，但目前不會在共用測試歷史紀錄中包含失敗訊息。託管分片報告可以包含失敗訊息，但這兩種回報途徑都不提供原始碼位置。請保留你的 CI 日誌，以便進行 Tuist 中無法提供的診斷。

並非每個測試目標都能提供相同的詳細資訊。有些執行器會回報個別案例，有些則僅回報摘要；精確的檔案或案例執行是另一項獨立功能。請參閱 [Struo 的測試生態系統涵蓋範圍](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) ，再依賴個別案例的分析或細粒度排程。

## 不穩定測試 {#flaky-tests}

Tuist 會使用回報的嘗試次數與 CI 歷史紀錄來識別不一致的結果。回報嘗試不等於啟用重試：請在支援重試的執行器中進行設定。請參閱<.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struo 不穩定測試</.localized_link>以了解偵測方式與目前的隔離邊界。

## 選擇與程式碼覆蓋率 {#selection-and-code-coverage}

Struo 會透過 `--changed-path` 從其本機圖譜中保守地選取測試。設定 `coverage_per_test = True` 的測試目標也可以使用 `struo test --all --coverage-report` 上傳其覆蓋率，並透過 `--coverage-selection` 將圖譜的選取範圍縮小至變更可能影響的測試。請參閱<.localized_link href="/guides/features/test-code-coverage/struo">Struo 程式碼覆蓋率</.localized_link>與<.localized_link href="/guides/features/selective-testing/struo">Struo 的選擇性測試</.localized_link>。一般的測試報告或分片計畫不會填入程式碼覆蓋率儀表板。

## 疑難排解 {#troubleshooting}

如果遺漏了某次執行，請確認有效的快取提供者已命名你的 Tuist 專案，並使用 `struo auth login --provider tuist` 重新驗證。即時回報是盡力而為的，當回報服務無法使用時，不會將原本成功的測試指令轉為失敗。

執行摘要與結構化測試失敗並非完整的處理程序日誌。此伺服器目前不會匯入 Struo 的原始動作日誌串流；請保留你的 CI 日誌，以取得未包含在結構化結果中的輸出。
