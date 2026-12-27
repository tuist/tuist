---
{
  "title": "Xcode 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 偵測、管理同隔離 Xcode 專案中嘅不穩定測試。"
}
---
# Xcode 不穩定測試 {#xcode-flaky-tests}

> [!重要]
> **要求**
>
> - 已設定<.localized_link href="/guides/features/test-insights/xcode">Xcode 測試洞察</.localized_link>。Tuist 會根據每次測試執行上傳嘅測試洞察事件，偵測不穩定測試。

<!-- @snippet: ./_intro -->

![不穩定測試頁面](/images/guides/features/test-insights/flaky-tests-page.png)

## 不穩定偵測嘅運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

當你使用重試功能執行測試時，Tuist 會分析每次嘗試嘅結果。如果某個測試喺部分嘗試中失敗，但喺其他嘗試中通過，就會被標記為不穩定。

透過 `tuist xcodebuild test` 傳遞 `-retry-tests-on-failure` 或 `-test-iterations`:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![不穩定測試案例詳情](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

被隔離嘅測試處於以下兩種模式之一：

- **靜默**: 測試仍然會執行，但 `tuist xcodebuild test` 會隱藏失敗結果。失敗記錄仍會輸入到不穩定測試偵測器，因此你可以繼續觀察該測試而唔會中斷建構。對於你正在積極調查嘅測試，請選擇此模式。
- **略過**: xcodebuild 會收到 `-skip-testing <identifier>`，因此測試永遠唔會啟動。佢唔會產生新結果，並會從不穩定測試儀表板中消失，直到你重新啟用它。當測試損壞、緩慢，或者持續不穩定到執行佢只係浪費 CI 時間時，請選擇此模式。

<!-- @snippet: ./_quarantined-passing -->

### 執行測試 {#running-tests}

`tuist xcodebuild test` 係一個透傳包裝器，會自動遵循兩種模式。使用佢嘅方式同你呼叫 xcodebuild 一樣：

```sh
tuist xcodebuild test -scheme MyScheme
```

略過嘅測試會以 `-skip-testing <identifier>` 嘅形式附加到你嘅 xcodebuild 呼叫中，並永遠唔會啟動。靜默測試會正常執行；如果佢哋失敗，失敗結果會喺最終嘅建構狀態中被隱藏。

#### 繞過隔離 {#bypassing-quarantine}

`tuist xcodebuild test` 接受 `--skip-quarantine` 以執行所有測試，包括靜默同略過嘅測試：

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### 直接呼叫 xcodebuild {#calling-xcodebuild-directly}

如果你無法透過 `tuist xcodebuild test` 執行，請使用 `tuist test case list` 自行將隔離嘅測試展開為 `-skip-testing` 參數:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

呢個係喺 `tuist xcodebuild test` 之外嘅安全預設值：靜默測試嘅失敗隱藏只有喺你透過該命令執行時先會生效，因此略過兩種模式可以避免虛假嘅 CI 失敗。如果你需要更精細嘅控制，請改為使用 `tuist xcodebuild test`。

## 壓力測試新測試 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

當測試案例喺過去 90 日內未有喺專案嘅預設分支，或者已合併到該分支嘅 commit 上喺 CI 中執行過時，就會被視為新測試。使用合併佇列時，佇列執行過嘅測試案例喺佇列嘅 commit 合併後就會被識別，如果佇列放棄咗該 commit，佢就會保持為新測試。Commit 係透過 Tuist 喺 CI 上收集嘅 <.localized_link href="/guides/features/test-insights/xcode#git-history">Git 歷史記錄</.localized_link> 進行配對。

<!-- @snippet: ./_stress-modes -->

將其傳遞到透傳參數之前，或者設定 `TUIST_TEST_STRESS_NEW_TESTS` 以根據每個 CI 通道更改模式：

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

重新執行會重用第一次執行所建構嘅內容。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
