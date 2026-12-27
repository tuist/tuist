---
{
  "title": "Struo 測試洞察",
  "titleTemplate": ":title · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist dashboard 入面檢視 Struo 測試套件、個別結果、失敗同埋執行時間。"
}
---
# Struo 測試洞察 {#struo-test-insights}

<a id="once-test-insights"></a>

Struo 會將測試結果回報至 Tuist，等你可以追蹤本地同 CI 執行嘅測試套件、調查失敗原因，並搵出慢測試，無需逐個 worker 收集報告。

> [!IMPORTANT]
> **要求**
>
> - 完成 <.localized_link href="/guides/get-started/struo-project">Struo 入門</.localized_link>.
> - 使用會回報結構化結果嘅測試 target。可用嘅詳細程度取決於 target 類型同測試 runner。

## 回報你嘅測試執行 {#report-your-test-runs}

執行成個套件或者選擇一個 target：

```bash
struo test
struo test MyTests
```

Struo 會串流原生測試事件，並將完成嘅結果發佈到 Tuist 嘅共享測試模型。 **測試** 同 **測試執行** 會顯示各次執行；個別案例亦有共享測試歷史。一個 <.localized_link href="/guides/features/test-sharding/struo">託管分片執行</.localized_link> 會將每個 worker 嘅一份報告發佈到合併執行中，而唔係再次計算其診斷事件串流。

## 追蹤內容 {#what-is-tracked}

- 已回報嘅測試 target、套件同個別案例。
- 通過、失敗同跳過嘅結果，以及 runner 提供嘅執行時間。
- runner 喺託管分片報告中提供嘅失敗訊息。
- 按順序排列嘅重試嘗試，以及測試失敗後又通過嘅不穩定結果。
- Struo 提供嘅 branch、commit 同 CI 上下文。

測試識別使用原生 target、套件同案例名稱。分片 batch ID 係排程單位，唔係測試名稱。

一般嘅 `struo test` 回報會保留結果同重試嘗試，但目前唔會喺共享測試歷史中包含失敗訊息。託管分片報告可以包含失敗訊息，但兩種回報途徑都唔會提供原始碼位置。請保留你嘅 CI 日誌，用嚟診斷 Tuist 入面冇嘅資訊。

唔係每個測試 target 都提供相同嘅詳細程度。有啲 runner 會回報個別案例，有啲只係回報摘要；準確嘅檔案或案例執行係獨立功能。請參閱 [Struo 嘅測試生態系統覆蓋範圍](https://struo.run/docs/guide/graph/testing?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-test-insights#understand-current-ecosystem-coverage) ，然後先至依賴個別案例分析或精細排程。

## 不穩定測試 {#flaky-tests}

Tuist 會使用已回報嘅嘗試同 CI 歷史嚟識別不一致嘅結果。回報嘗試唔等於啟用重試：請喺支援重試嘅 runner 入面設定重試。請參閱 <.localized_link href="/guides/features/test-insights/flaky-tests/struo">Struo 不穩定測試</.localized_link> 了解偵測機制同目前嘅隔離邊界。

## 選擇同程式碼覆蓋率 {#selection-and-code-coverage}

Struo 會使用 `--changed-path` 從本機圖譜中保守地篩選測試。設有 `coverage_per_test = True` 嘅測試目標，亦可以透過 `struo test --all --coverage-report` 上傳覆蓋率，並使用 `--coverage-selection` 將圖譜篩選範圍收窄至受變更影響嘅測試。請參閱 <.localized_link href="/guides/features/test-code-coverage/struo">Struo 程式碼覆蓋率</.localized_link> 及 <.localized_link href="/guides/features/selective-testing/struo">Struo 選擇性測試</.localized_link>。一般嘅測試報告或分片計劃唔會填入 Code Coverage 儀表板。

## 疑難排解 {#troubleshooting}

如果缺少咗執行記錄，請檢查有效嘅快取提供者是否命名咗你嘅 Tuist 項目，並使用 `struo auth login --provider tuist` 重新認證。即時回報係盡力而為，當回報服務無法使用時，唔會令原本成功嘅測試指令變成失敗。

執行摘要同結構化測試失敗唔係完整嘅處理程序日誌。呢個伺服器目前唔會接收 Struo 嘅原始動作日誌串流；請保留你嘅 CI 日誌，用嚟查看冇包含喺結構化結果入面嘅輸出。
