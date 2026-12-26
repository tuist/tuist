---
{
  "title": "Gradle 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "使用 Tuist 偵測、管理同隔離 Gradle 專案中嘅不穩定測試。"
}
---
# Gradle 不穩定測試 {#gradle-flaky-tests}

> [!IMPORTANT]
> **先決條件**
>
> - 已設定<.localized_link href="/guides/features/test-insights/gradle">Gradle 測試洞察</.localized_link>。

<!-- @snippet: ./_intro -->

![不穩定測試頁面](/images/guides/features/test-insights/flaky-tests-page.png)

## 不穩定偵測嘅運作方式 {#how-it-works}

Tuist 透過兩種方式偵測不穩定測試：

### 測試重試 {#test-retries}

當你執行帶有重試功能嘅測試時，Tuist 會分析每次嘗試嘅結果。如果某個測試喺部分嘗試中失敗，但喺其他嘗試中通過，佢就會被標記為不穩定。

你可以使用 [Test Retry 外掛程式](https://github.com/gradle/test-retry-gradle-plugin) 或類似機制嚟重新執行失敗嘅測試。Tuist 會偵測出喺部分嘗試中通過但喺其他嘗試中失敗嘅測試。

將外掛程式加入你嘅 `build.gradle.kts`:

```kotlin
plugins {
    id("org.gradle.test-retry") version "1.6.2"
}

tasks.test {
    retry {
        maxRetries = 3
        maxFailures = 5
        failOnPassedAfterRetry = false
    }
}
```

![不穩定測試案例詳情](/images/guides/features/test-insights/flaky-test-case-detail.png)

### 跨執行偵測 {#cross-run-detection}

即使冇測試重試，Tuist 都可以透過比較同一個 commit 同同一個 Gradle 專案喺唔同 CI 執行中嘅結果嚟偵測不穩定測試。如果某個測試喺一次 CI 執行中通過，但喺同一個 commit 同專案嘅另一次執行中失敗，該失敗嘅執行就會被標記為不穩定。

Gradle 專案係比較金鑰嘅一部分，因為同一個測試喺唔同專案中嘅確定性行為可能唔同——例如，一個共用測試類別使用唔同嘅依賴項編譯，或者喺唔同嘅模組 fixture 上執行。同一個 commit 喺唔同 Gradle 專案上嘅兩次執行會被視為獨立嘅執行變體，唔會互相標記為不穩定。

呢個功能特別有用於捕捉嗰啲失敗得唔夠一致而無法被重試捕捉到，但仍然會導致間歇性 CI 失敗嘅不穩定測試。

<!-- @snippet: ./_managing -->

## 隔離不穩定測試 {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

被隔離嘅測試處於兩種模式之一：

- **靜默**: 測試仍然會執行，但外掛程式會設定 `ignoreFailures = true`，並且只喺非隔離失敗時令建構重新失敗。失敗記錄仍然會輸入不穩定測試偵測器，所以你可以繼續觀察測試而唔會中斷建構。對於你正喺積極調查嘅測試，請選擇呢個模式。
- **略過**: 外掛程式透過 Gradle 嘅 `excludeTestsMatching` 將測試過濾走，所以佢永遠唔會啟動。佢唔會產生新結果，並且會從不穩定測試儀表板中消失，直到你重新啟用佢。當測試失效、緩慢，或者不穩定到持續執行只會浪費 CI 執行時間時，請選擇呢個模式。

<!-- @snippet: ./_quarantined-passing -->

### 啟用隔離 {#enabling-quarantine}

隔離會 **喺 CI 上自動啟用** （當設定 `CI` 環境變數時），並喺本機建構時停用。外掛程式會喺每個測試任務前從 Tuist 伺服器獲取隔離測試列表；靜默測試會正常執行並遮蔽其失敗，略過測試會被過濾走。

你可以喺你嘅 `settings.gradle.kts` 中明確控制呢個設定:

```kotlin
tuist {
    testQuarantine {
        enabled = true  // or false to disable
    }
}
```

當未設定 `enabled` 時，佢會預設為自動偵測：喺 CI 上啟用，喺本機停用。

## 壓力測試新測試 {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

當測試案例喺過去 90 日內喺專案嘅預設分支或隨後合併到該分支嘅 commit 上未喺 CI 中執行過時，就會被視為新測試案例。使用合併佇列時，佇列執行嘅測試案例喺佇列嘅 commit 合併後就會被識別，如果佇列放棄咗佢，佢就會保持為新測試案例。Commit 係透過 Tuist 喺 CI 上收集嘅 <.localized_link href="/guides/features/test-insights/gradle#git-history">Git 歷史記錄</.localized_link> 嚟匹配嘅。

<!-- @snippet: ./_stress-modes -->

喺 `settings.gradle.kts` 中宣告佢，或者設定 `TUIST_TEST_STRESS_NEW_TESTS` 嚟根據每個 CI 通道改變模式：

```kotlin
tuist {
    stressNewTests {
        mode = "report" // or "enforce"
    }
}
```

同隔離唔同，呢個閘門冇感知 CI 嘅預設值。如果冇設定 `mode`，佢就唔會喺任何地方執行。

<!-- @snippet: ./_stress-reruns -->

每次重新執行都係過濾到該單一測試案例嘅巢狀 Gradle 建構，所以每次重新執行都會獲得全新嘅測試 JVM。

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
