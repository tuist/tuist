---
{
  "title": "Struo 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "利用回報嘅重試嘗試同 CI 歷史，偵測同調查 Struo 不穩定測試。"
}
---
# Struo 不穩定測試 {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!IMPORTANT]
> **要求**
>
> - 使用結構化嘅個別測試結果，設定<.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link>。

<!-- @snippet: ./_intro -->

## 不穩定偵測嘅運作方式 {#how-it-works}

### 測試重試 {#test-retries}

當 runner 回報同一個測試嘅多次嘗試時，Tuist 會將佢哋保留。先失敗然後通過嘅測試會被回報為不穩定；一直失敗嘅測試則維持為失敗。請喺支援嘅底層 runner 中啟用重試。將 Struo 連接至 Tuist 唔會自動為每個測試 target 加入重試。

### 跨執行偵測 {#cross-run-detection}

共享測試歷史亦允許 Tuist 比較 CI 中同一測試同 commit 嘅通過與失敗結果。Struo 必須回報 commit 同 CI 上下文以進行此比較；本機執行仍然可見，但唔會成為自動嘅跨執行不穩定證據。

測試案例由原生 target、suite 同案例名稱識別。保持呢啲身份穩定以保留佢哋嘅歷史，並使用完整嘅逐案例報告，而唔係從 target 嘅整體結果推斷可靠性。

## 調查不穩定測試 {#investigate-flaky-tests}

喺 Tuist 中開啟測試案例嘅歷史，以比較佢嘅嘗試、失敗同受影響嘅 CI commit。共享測試查詢亦可透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 工具</.localized_link>使用，令 coding agent 可以調查相同嘅回報結果。

## 管理不穩定測試 {#managing-flaky-tests}

你可以喺調查失敗時，從測試嘅詳細頁面將其標記或取消標記為不穩定。預設嘅不穩定測試偵測自動化亦會喺恢復窗口（通常為 14 日內無其他觸發）後清除該標記。

開啟你組織側邊欄中的 <.localized_link href="/guides/features/automations#individual-tests">自動化</.localized_link>，並按你的 Struo 專案篩選，以編輯偵測或傳送通知。

## 隔離 {#quarantining}

Tuist 可以將回報嘅案例歸因於其儲存嘅隔離狀態，但原生 Struo 客戶端目前唔會抓取同執行 Tuist 嘅 **靜音** 或 **跳過** 政策。喺 Tuist 中更改該狀態唔會阻止 Struo 執行測試，亦唔會令其失敗停止阻擋 CI。

當你需要執行時隔離時，請使用你自己 runner 嘅過濾或失敗政策。唔好僅依賴儀表板狀態來更改指令嘅退出代碼。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
