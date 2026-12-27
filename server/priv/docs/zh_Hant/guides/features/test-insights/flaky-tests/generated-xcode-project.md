---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "偵測、管理並隔離 Tuist 生成的 Xcode 專案中的不穩定測試。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project-flaky-tests}

> [重要]
> **必要條件**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Xcode 測試洞察</.localized_link>已設定（自動生成的配置包含 `tuist inspect test` 後置動作；自訂配置需要手動新增）。

<!-- @snippet: ./_intro -->

![不穩定測試頁面](/images/guides/features/test-insights/flaky-tests-page.png)

## 不穩定測試偵測的運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

當您執行具有重試功能的測試時，Tuist 會分析每次嘗試的結果。如果測試在某些嘗試中失敗，但在其他嘗試中通過，則會被標記為不穩定測試。

透過 `tuist test` 傳遞 `-retry-tests-on-failure` 或 `-test-iterations`:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![不穩定測試案例詳細資訊](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

隔離的測試處於以下兩種模式之一：

- **靜默**: 測試仍會執行，但 `tuist test` 會隱藏失敗訊息。失敗結果仍會提供給不穩定測試偵測器，因此您可以在不中斷建置的情況下持續觀察該測試。對於正在積極調查的測試，請選擇此模式。
- **跳過**: xcodebuild 會接收 `-skip-testing <identifier>`，因此測試永遠不會啟動。它不會產生新結果，並會從不穩定測試儀表板中移除，直到您重新啟用它。當測試損壞、執行緩慢，或極度不穩定以至於執行它只是浪費 CI 分鐘數時，請選擇此模式。

<!-- @snippet: ./_quarantined-passing -->

### 執行測試 {#running-tests}

`tuist test` 會自動遵循這兩種模式：

```sh
tuist test
```

跳過的測試會作為 `-skip-testing` 傳遞給 xcodebuild，且永遠不會啟動。靜默測試會正常執行；如果失敗，失敗訊息會在最終的建置狀態中被隱藏。

若要完全繞過隔離並執行所有項目，包括靜默和跳過的測試：

```sh
tuist test --skip-quarantine
```

## 壓力測試新測試 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

當測試案例在過去 90 天內未在專案的預設分支或隨後合併的提交中於 CI 執行時，即被視為新測試。在使用合併佇列時，佇列執行的測試案例在佇列的提交合併後即被識別，若佇列捨棄該提交，則仍視為新測試。提交是透過 Tuist 在 CI 上收集的 <.localized_link href="/guides/features/test-insights/xcode#git-history">Git 歷史記錄</.localized_link> 進行比對的。

<!-- @snippet: ./_stress-modes -->

在這兩種模式下，<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link>不會在下次執行時跳過包含不穩定新測試案例的測試目標。該目標會再次執行，且閘門會再次對該測試案例進行壓力測試，直到它通過所有重試。

將其傳遞至透傳參數之前，或設定 `TUIST_TEST_STRESS_NEW_TESTS` 以根據每個 CI 通道變更模式：

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

重試會重複使用首次執行所建置的內容。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
