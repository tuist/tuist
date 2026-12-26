---
{
  "title": "生成的 Xcode 專案",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 生成的 Xcode 專案中偵測、管理同隔離不穩定測試。"
}
---
# 生成的 Xcode 專案 {#generated-xcode-project-flaky-tests}

> [!IMPORTANT]
> **先決條件**
>
> - 已設定<.localized_link href="/guides/features/test-insights/xcode">Xcode 測試洞察</.localized_link>（自動生成的 schemes 包含 `tuist inspect test` 後續動作；自訂 schemes 需要手動加入）。

<!-- @snippet: ./_intro -->

![不穩定測試頁面](/images/guides/features/test-insights/flaky-tests-page.png)

## 不穩定偵測運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

當你使用重試功能執行測試時，Tuist 會分析每次嘗試嘅結果。如果測試喺部分嘗試中失敗，但喺其他嘗試中通過，就會被標記為不穩定。

透過 `tuist test` 傳遞 `-retry-tests-on-failure` 或 `-test-iterations`:

```sh
tuist test MyScheme -- -retry-tests-on-failure -test-iterations 3
```

![不穩定測試案例詳情](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

被隔離嘅測試處於以下兩種模式之一：

- **靜音**: 測試仍會執行，但 `tuist test` 會隱藏失敗結果。失敗記錄仍會輸入到不穩定測試偵測器，因此你可以繼續監控該測試而唔會中斷建置。建議對正在調查嘅測試使用此模式。
- **跳過**: xcodebuild 會收到 `-skip-testing <identifier>`，因此測試永遠唔會啟動。佢唔會產生新結果，並會從不穩定測試儀表板中移除，直到你重新啟用它。當測試損壞、執行緩慢，或者極度不穩定導致執行只會浪費 CI 分鐘數時，請選擇此模式。

<!-- @snippet: ./_quarantined-passing -->

### 執行測試 {#running-tests}

`tuist test` 會自動遵循兩種模式：

```sh
tuist test
```

跳過嘅測試會以 `-skip-testing` 傳遞畀 xcodebuild 並從不啟動。靜音測試會正常執行；如果失敗，失敗結果會喺最終建置狀態中被隱藏。

要完全繞過隔離並執行所有測試，包括靜音同跳過嘅測試：

```sh
tuist test --skip-quarantine
```

## 壓力測試新測試 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

如果測試案例喺過去 90 日內未有喺專案嘅預設分支或已合併到該分支嘅 commit 上喺 CI 中執行過，就會被視為新測試。使用 merge queue 時，queue 執行過嘅測試案例會喺 queue 嘅 commit 合併後被識別，如果 queue 放棄咗該 commit，佢就會保持為新測試。Commit 會透過 Tuist 喺 CI 收集嘅<.localized_link href="/guides/features/test-insights/xcode#git-history">Git 歷史記錄</.localized_link>進行配對。

<!-- @snippet: ./_stress-modes -->

喺兩種模式下，<.localized_link href="/guides/features/selective-testing/generated-xcode-project">選擇性測試</.localized_link>都唔會喺下次執行時跳過包含不穩定新測試案例嘅 test target。該 target 會再次執行，gate 亦會再次對該測試案例進行壓力測試，直到佢通過所有重試。

將其傳遞到 passthrough arguments 之前，或者設定 `TUIST_TEST_STRESS_NEW_TESTS` 以根據每個 CI lane 更改模式：

```sh
tuist test --stress-new-tests report
```

<!-- @snippet: ./_stress-reruns -->

重試會重用首次執行所建置嘅結果。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
