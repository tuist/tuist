---
{
  "title": "Struo 不穩定測試",
  "titleTemplate": ":title · 不穩定測試 · 測試洞察 · 功能 · 指南 · Tuist",
  "description": "使用回報的重試嘗試與 CI 歷史記錄，偵測並調查不穩定的 Struo 測試。"
}
---
# Struo 不穩定測試 {#struo-flaky-tests}

<a id="once-flaky-tests"></a>

> [!IMPORTANT]
> **必要條件**
>
> - 使用結構化的個別測試結果來設定<.localized_link href="/guides/features/test-insights/struo">Struo 測試洞察</.localized_link>。

<!-- @snippet: ./_intro -->

## 不穩定測試偵測的運作方式 {#how-it-works}

### 測試重試 {#test-retries}

當執行器回報同一測試的多個嘗試時，Tuist 會保留這些記錄。先失敗然後通過的測試會被回報為不穩定測試；持續失敗的測試則仍視為失敗。請在支援的底層執行器中啟用重試。將 Struo 連線到 Tuist 不會自動為每個測試目標新增重試。

### 跨執行偵測 {#cross-run-detection}

共用的測試歷史記錄也讓 Tuist 能夠比較 CI 中同一測試和提交的通過與失敗結果。Struo 必須回報提交和 CI 上下文才能進行此比較；本機執行仍然可見，但不會自動成為跨執行的不穩定證據。

測試案例由原生目標、套件和案例名稱來識別。保持這些識別資訊穩定以保留其歷史記錄，並使用完整的個別案例報告，而不是從目標的整體結果推斷可靠性。

## 調查不穩定測試 {#investigate-flaky-tests}

在 Tuist 中開啟測試案例的歷史記錄，以比較其嘗試、失敗和受影響的 CI 提交。共用測試查詢也可透過<.localized_link href="/guides/features/agentic-coding/mcp">Model Context Protocol 工具</.localized_link>取得，讓程式碼代理程式能夠調查相同的回報結果。

## 管理不穩定測試 {#managing-flaky-tests}

在調查失敗時，你可以從測試的詳細資訊頁面將其標記或取消標記為不穩定測試。預設的不穩定測試偵測自動化也會在恢復視窗後清除此標記，通常為 14 天內沒有其他觸發條件。

在組織的側邊欄中開啟<.localized_link href="/guides/features/automations#individual-tests">自動化</.localized_link>，並依你的 Struo 專案進行篩選，以編輯偵測設定或傳送通知。

## 隔離 {#quarantining}

Tuist 可以將回報的案例歸因於其儲存的隔離狀態，但原生 Struo 用戶端目前不會擷取並執行 Tuist 的 **靜音** 或 **已跳過** 政策。在 Tuist 中變更該狀態不會阻止 Struo 執行測試，也不會使其失敗停止阻擋 CI。

當你需要執行階段隔離時，請使用執行器自身的過濾或失敗政策。不要僅依賴儀表板狀態來變更命令的結束代碼。

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
